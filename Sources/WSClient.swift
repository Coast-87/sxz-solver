import Foundation
import Network
import Security

/// 最小 WebSocket 客户端（RFC 6455 子集）
/// 起因：URLSessionWebSocketTask 对本机 Chrome CDP 端点 receive 恒失败（ENOTCONN），
/// 这里用 NWConnection 自己握手 + 解帧，只支持 CDP 需要的部分。
final class WSClient: @unchecked Sendable {
    private let host: String
    private let port: UInt16
    private let path: String

    private var conn: NWConnection?
    private let queue = DispatchQueue(label: "sxz.ws")
    private let lock = NSLock()

    private var buffer = Data()
    private var handshakeDone = false
    private var handshakeCont: CheckedContinuation<Void, Error>?

    var onText: ((String) -> Void)?
    var onClose: ((String) -> Void)?

    init(host: String, port: UInt16, path: String) {
        self.host = host
        self.port = port
        self.path = path
    }

    // MARK: - 连接

    func connect(timeout: TimeInterval = 8) async throws {
        try await withCheckedThrowingContinuation { (cont: CheckedContinuation<Void, Error>) in
            lock.lock()
            handshakeCont = cont
            lock.unlock()

            let params = NWParameters.tcp
            params.allowLocalEndpointReuse = true
            guard let portObj = NWEndpoint.Port(rawValue: port) else {
                self.resumeHandshake(.failure(WSError.badPort))
                return
            }
            let c = NWConnection(host: NWEndpoint.Host(host), port: portObj, using: params)
            conn = c

            c.stateUpdateHandler = { [weak self] state in
                guard let self else { return }
                switch state {
                case .ready:
                    self.sendHandshake()
                case .failed(let e):
                    self.resumeHandshake(.failure(WSError.transport(e.localizedDescription)))
                    self.onClose?(e.localizedDescription)
                case .cancelled:
                    self.onClose?("已取消")
                default:
                    break
                }
            }
            c.start(queue: queue)
            self.readLoop()

            queue.asyncAfter(deadline: .now() + timeout) { [weak self] in
                guard let self else { return }
                self.lock.lock()
                let pending = self.handshakeCont
                self.handshakeCont = nil
                self.lock.unlock()
                if pending != nil {
                    pending?.resume(throwing: WSError.handshakeTimeout)
                    self.close()
                }
            }
        }
    }

    private func resumeHandshake(_ result: Result<Void, Error>) {
        lock.lock()
        let c = handshakeCont
        handshakeCont = nil
        lock.unlock()
        switch result {
        case .success: c?.resume()
        case .failure(let e): c?.resume(throwing: e)
        }
    }

    // MARK: - 握手

    private func sendHandshake() {
        var keyBytes = [UInt8](repeating: 0, count: 16)
        _ = SecRandomCopyBytes(kSecRandomDefault, 16, &keyBytes)
        let key = Data(keyBytes).base64EncodedString()

        let req = """
        GET \(path) HTTP/1.1\r
        Host: \(host):\(port)\r
        Upgrade: websocket\r
        Connection: Upgrade\r
        Sec-WebSocket-Key: \(key)\r
        Sec-WebSocket-Version: 13\r
        \r

        """
        conn?.send(content: Data(req.utf8), completion: .contentProcessed { _ in })
    }

    // MARK: - 收包

    private func readLoop() {
        conn?.receive(minimumIncompleteLength: 1, maximumLength: 1 << 20) { [weak self] data, _, isComplete, error in
            guard let self else { return }
            if let error {
                self.fail("\(error.localizedDescription)")
                return
            }
            if let data, !data.isEmpty {
                self.buffer.append(data)
                self.processBuffer()
            }
            if isComplete {
                self.fail("对端关闭")
                return
            }
            self.readLoop()
        }
    }

    private func processBuffer() {
        if !handshakeDone {
            guard let headEnd = buffer.range(of: Data("\r\n\r\n".utf8)) else { return }
            let head = String(decoding: buffer[..<headEnd.lowerBound], as: UTF8.self)
            buffer.removeSubrange(..<headEnd.upperBound)

            guard head.hasPrefix("HTTP/1.1 101") else {
                resumeHandshake(.failure(WSError.handshakeRejected(String(head.prefix(80)))))
                close()
                return
            }
            handshakeDone = true
            resumeHandshake(.success(()))
        }

        // 解帧
        while true {
            guard buffer.count >= 2 else { return }
            let b0 = buffer[buffer.startIndex]
            let b1 = buffer[buffer.index(after: buffer.startIndex)]
            let opcode = b0 & 0x0F
            let masked = (b1 & 0x80) != 0
            var len = UInt64(b1 & 0x7F)
            var offset = 2

            if len == 126 {
                guard buffer.count >= offset + 2 else { return }
                len = UInt64(buffer[offset]) << 8 | UInt64(buffer[offset + 1])
                offset += 2
            } else if len == 127 {
                guard buffer.count >= offset + 8 else { return }
                var v: UInt64 = 0
                for i in 0..<8 { v = (v << 8) | UInt64(buffer[offset + i]) }
                len = v
                offset += 8
            }

            var maskKey: [UInt8] = []
            if masked {
                guard buffer.count >= offset + 4 else { return }
                maskKey = (0..<4).map { buffer[offset + $0] }
                offset += 4
            }

            guard buffer.count >= offset + Int(len) else { return }
            var payload = Array(buffer[offset..<(offset + Int(len))])
            buffer.removeSubrange(..<(offset + Int(len)))

            if masked {
                for i in 0..<payload.count { payload[i] ^= maskKey[i % 4] }
            }

            switch opcode {
            case 0x1:               // text
                if let s = String(bytes: payload, encoding: .utf8) { onText?(s) }
            case 0x2:               // binary
                if let s = String(bytes: payload, encoding: .utf8) { onText?(s) }
            case 0x8:               // close
                fail("对端发送关闭帧")
                return
            case 0x9:               // ping → pong
                sendFrame(opcode: 0xA, payload: payload)
            case 0xA:               // pong
                break
            default:
                break
            }
        }
    }

    private func fail(_ reason: String) {
        resumeHandshake(.failure(WSError.transport(reason)))
        onClose?(reason)
    }

    // MARK: - 发包

    func send(text: String) {
        sendFrame(opcode: 0x1, payload: Array(text.utf8))
    }

    private func sendFrame(opcode: UInt8, payload: [UInt8]) {
        var frame = Data()
        frame.append(0x80 | opcode)          // FIN + opcode

        let count = payload.count
        if count < 126 {
            frame.append(0x80 | UInt8(count)) // mask bit + len
        } else if count <= 0xFFFF {
            frame.append(0x80 | 126)
            frame.append(UInt8((count >> 8) & 0xFF))
            frame.append(UInt8(count & 0xFF))
        } else {
            frame.append(0x80 | 127)
            for i in (0..<8).reversed() { frame.append(UInt8((UInt64(count) >> (8 * UInt64(i))) & 0xFF)) }
        }

        var key = [UInt8](repeating: 0, count: 4)
        _ = SecRandomCopyBytes(kSecRandomDefault, 4, &key)
        frame.append(contentsOf: key)
        for (i, b) in payload.enumerated() { frame.append(b ^ key[i % 4]) }

        conn?.send(content: frame, completion: .contentProcessed { _ in })
    }

    func close() {
        conn?.cancel()
        conn = nil
    }
}

enum WSError: LocalizedError {
    case badPort
    case handshakeTimeout
    case handshakeRejected(String)
    case transport(String)

    var errorDescription: String? {
        switch self {
        case .badPort: return "端口无效"
        case .handshakeTimeout: return "WebSocket 握手超时"
        case .handshakeRejected(let h): return "WebSocket 握手被拒绝：\(h)"
        case .transport(let m): return "WebSocket 传输错误：\(m)"
        }
    }
}
