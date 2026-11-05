import Foundation

/// Chromium DevTools Protocol 客户端
/// 传输层使用自实现的 WSClient（URLSessionWebSocketTask 在本机 Chrome CDP 端点上 receive 恒失败）
final class CDPClient: @unchecked Sendable {
    struct Target: Decodable {
        let id: String
        let type: String
        let url: String
        let webSocketDebuggerUrl: String?
    }

    private var ws: WSClient?
    private var seq = 0
    private let lock = NSLock()
    private var pending: [Int: CheckedContinuation<[String: Any], Error>] = [:]
    private var closed = false
    private var closeReason = ""

    /// 事件回调（Network.* 等）
    var onEvent: ((String, [String: Any]) -> Void)?

    // MARK: - 目标发现

    static func listTargets(port: Int) async throws -> [Target] {
        guard let url = URL(string: "http://127.0.0.1:\(port)/json") else { throw CDPError.badURL }
        var req = URLRequest(url: url)
        req.timeoutInterval = 4
        let (data, _) = try await URLSession.shared.data(for: req)
        let list = try JSONDecoder().decode([Target].self, from: data)
        return list.filter { $0.type == "page" && $0.webSocketDebuggerUrl != nil }
    }

    static func isPortOpen(port: Int) async -> Bool {
        guard let url = URL(string: "http://127.0.0.1:\(port)/json/version") else { return false }
        var req = URLRequest(url: url)
        req.timeoutInterval = 2
        do { _ = try await URLSession.shared.data(for: req); return true } catch { return false }
    }

    // MARK: - 连接

    func connect(wsURL: String) async throws {
        guard let comps = URLComponents(string: wsURL),
              let host = comps.host else { throw CDPError.badURL }
        let port = UInt16(comps.port ?? 9222)
        let path = comps.path.isEmpty ? "/" : comps.path

        let client = WSClient(host: host, port: port, path: path)
        client.onText = { [weak self] text in self?.handle(text) }
        client.onClose = { [weak self] reason in self?.failAll(CDPError.transport(reason)) }

        try await client.connect()
        ws = client
    }

    private func handle(_ text: String) {
        guard let data = text.data(using: .utf8),
              let obj = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else { return }

        if let id = obj["id"] as? Int {
            lock.lock()
            let cont = pending.removeValue(forKey: id)
            lock.unlock()
            if let cont {
                if let err = obj["error"] as? [String: Any] {
                    cont.resume(throwing: CDPError.protocolError(err["message"] as? String ?? "unknown"))
                } else {
                    cont.resume(returning: obj["result"] as? [String: Any] ?? [:])
                }
            }
            return
        }
        if let method = obj["method"] as? String {
            onEvent?(method, obj["params"] as? [String: Any] ?? [:])
        }
    }

    private func failAll(_ e: Error) {
        lock.lock()
        closed = true
        if closeReason.isEmpty { closeReason = e.localizedDescription }
        let all = pending
        pending.removeAll()
        lock.unlock()
        for (_, c) in all { c.resume(throwing: e) }
    }

    var isClosed: Bool {
        lock.lock(); defer { lock.unlock() }
        return closed
    }

    // MARK: - 调用

    func send(_ method: String, _ params: [String: Any] = [:], timeout: TimeInterval = 20) async throws -> [String: Any] {
        guard let ws, !isClosed else {
            throw CDPError.transport(closeReason.isEmpty ? "连接未建立" : closeReason)
        }
        let id: Int = {
            lock.lock(); defer { lock.unlock() }
            seq += 1; return seq
        }()
        let payload: [String: Any] = ["id": id, "method": method, "params": params]
        let data = try JSONSerialization.data(withJSONObject: payload)
        guard let text = String(data: data, encoding: .utf8) else { throw CDPError.badURL }

        return try await withCheckedThrowingContinuation { cont in
            lock.lock()
            pending[id] = cont
            lock.unlock()

            ws.send(text: text)

            DispatchQueue.global().asyncAfter(deadline: .now() + timeout) { [weak self] in
                guard let self else { return }
                self.lock.lock()
                let c = self.pending.removeValue(forKey: id)
                self.lock.unlock()
                c?.resume(throwing: CDPError.timeout(method))
            }
        }
    }

    /// 在页面里执行表达式，返回字符串结果
    func evaluate(_ expr: String) async throws -> String {
        let r = try await send("Runtime.evaluate", [
            "expression": expr,
            "returnByValue": true,
            "awaitPromise": false,
        ])
        if let details = r["exceptionDetails"] as? [String: Any] {
            throw CDPError.jsError(details["text"] as? String ?? "js exception")
        }
        guard let result = r["result"] as? [String: Any] else { return "" }
        if let v = result["value"] as? String { return v }
        if let v = result["value"] { return "\(v)" }
        return ""
    }

    /// 执行返回 Promise 的表达式（awaitPromise），用于页面内重放接口
    func evaluateAwaiting(_ expr: String, timeout: TimeInterval = 25) async throws -> String {
        let r = try await send("Runtime.evaluate", [
            "expression": expr,
            "returnByValue": true,
            "awaitPromise": true,
            "timeout": Int(timeout * 1000),
            "userGesture": true,
        ], timeout: timeout + 8)
        if let details = r["exceptionDetails"] as? [String: Any] {
            throw CDPError.jsError(details["text"] as? String ?? "js exception")
        }
        guard let result = r["result"] as? [String: Any] else { return "" }
        if let v = result["value"] as? String { return v }
        if let v = result["value"] { return "\(v)" }
        return ""
    }

    func close() {
        ws?.close()
        ws = nil
        failAll(CDPError.transport("主动关闭"))
    }
}

enum CDPError: LocalizedError {
    case badURL
    case transport(String)
    case timeout(String)
    case protocolError(String)
    case jsError(String)

    var errorDescription: String? {
        switch self {
        case .badURL: return "调试端口地址无效"
        case .transport(let m): return "调试连接异常：\(m)"
        case .timeout(let m): return "CDP 超时：\(m)"
        case .protocolError(let m): return "CDP 协议错误：\(m)"
        case .jsError(let m): return "页面脚本异常：\(m)"
        }
    }
}
