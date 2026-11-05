import Foundation

/// L1 冗余：常驻卷源嗅探器。
///
/// 与「点了抓卷才开始监听」不同，它挂在**所有 page target** 上常驻运行，
/// 只要任何一个 webContents 收到携带 subjectList 的响应（startExam / switchPaper /
/// answerDetails / examPreview，或将来新增的同构接口）就回调。
/// 因此不受「先抓卷还是先进考场」的顺序影响，也不依赖某个固定 URL。
final class PaperSniffer: @unchecked Sendable {
    private let port: Int
    private let lock = NSLock()
    private var watchers: [String: Watcher] = [:]     // targetId → watcher
    private var task: Task<Void, Never>?
    private var seenHashes = Set<Int>()

    /// 接口抓取（排障用）：把考试接口的真实请求/响应对写进 api-trace-*.jsonl
    var traceEnabled = true
    /// 单条响应体只留前 N 字符（startExam 全文 175 KB，没必要留）
    private let traceBodyLimit = 120_000
    /// 心跳类接口不记，否则一场考试几百条噪音
    private let traceExclude = [
        "doExam", "updateSwitchScreenTimes", "switchScreenTimesCommit",
        "foundation/front/open/log", "uploadops", "cheatdetect", "message/v1/event",
    ]

    private struct Trace {
        var url: String
        var method: String
        var headers: [String: String] = [:]
        var postData = ""
        var status = 0
        var mime = ""
    }
    private var traces: [String: Trace] = [:]

    /// 命中整卷（已规范化）
    var onPaper: ((_ paper: [PaperQuestion], _ source: String) -> Void)?
    var onLog: ((String, LogLine.Level) -> Void)?

    /// 单条 target 连接的监听状态
    private final class Watcher: @unchecked Sendable {
        let client: CDPClient
        let targetId: String
        var url = ""
        var pending: [String: String] = [:]           // requestId → url
        var mime: [String: String] = [:]              // requestId → mimeType
        init(client: CDPClient, targetId: String) {
            self.client = client
            self.targetId = targetId
        }
    }

    init(port: Int) { self.port = port }

    deinit { task?.cancel() }

    func start() {
        guard task == nil else { return }
        task = Task { [weak self] in
            guard let self else { return }
            while !Task.isCancelled {
                await self.scan()
                try? await Task.sleep(for: .seconds(2))
            }
        }
    }

    func stop() {
        task?.cancel(); task = nil
        lock.lock()
        let all = watchers
        watchers.removeAll()
        lock.unlock()
        for (_, w) in all { w.client.close() }
    }

    var attachedCount: Int {
        lock.lock(); defer { lock.unlock() }
        return watchers.count
    }

    // MARK: - 发现与挂载

    private func scan() async {
        guard let targets = try? await CDPClient.listTargets(port: port) else { return }

        lock.lock()
        let known = Set(watchers.keys)
        lock.unlock()

        for t in targets where shouldWatch(t) && !known.contains(t.id) {
            await attach(t)
        }

        // 清理已失效的 target
        let alive = Set(targets.map(\.id))
        lock.lock()
        var dead: [String: Watcher] = [:]
        for (id, w) in watchers where !alive.contains(id) || w.client.isClosed {
            dead[id] = w
            watchers[id] = nil
        }
        lock.unlock()
        for (_, w) in dead { w.client.close() }
    }

    /// 任何 http(s) 页面都看：考试接口可能从 examContent / examInfo / 试答页发出
    private func shouldWatch(_ t: CDPClient.Target) -> Bool {
        let u = t.url.lowercased()
        guard u.hasPrefix("http") else { return false }     // 跳过 file:// / devtools / 覆盖层
        guard !u.contains("devtools"), !u.contains("screenshotprotect") else { return false }
        return true
    }

    private func attach(_ t: CDPClient.Target) async {
        guard let ws = t.webSocketDebuggerUrl else { return }
        let client = CDPClient()
        let w = Watcher(client: client, targetId: t.id)
        w.url = t.url

        client.onEvent = { [weak self, weak w] method, params in
            guard let self, let w else { return }
            self.handle(method, params, w)
        }

        do {
            try await client.connect(wsURL: ws)
            _ = try? await client.send("Network.enable", [
                "maxTotalBufferSize": 400 * 1024 * 1024,
                "maxResourceBufferSize": 200 * 1024 * 1024,
                "maxPostDataSize": 5 * 1024 * 1024,
            ])
        } catch {
            client.close()
            return
        }

        lock.lock(); watchers[t.id] = w; lock.unlock()
        onLog?("卷源监听已挂上 · \(short(t.url))", .info)
    }

    /// 是否属于要记录的考试接口
    private func interested(_ url: String) -> Bool {
        let u = url.lowercased()
        guard u.contains("/api/") else { return false }
        guard u.contains("/iexam/") || u.contains("/exam/api/") else { return false }
        return !traceExclude.contains { u.contains($0.lowercased()) }
    }

    private static var traceFileURL: URL {
        // 不能用 Settings.logsDir（@MainActor），这里自己拼一次
        let base = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first!
        let dir = base.appendingPathComponent("SxzSolver/logs", isDirectory: true)
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        let f = DateFormatter(); f.dateFormat = "yyyy-MM-dd"
        return dir.appendingPathComponent("api-trace-\(f.string(from: Date())).jsonl")
    }

    private func finishTrace(reqId: String, client: CDPClient) async {
        var body = ""
        if let r = try? await client.send("Network.getResponseBody", ["requestId": reqId], timeout: 10) {
            body = (r["body"] as? String) ?? ""
            if (r["base64Encoded"] as? Bool) == true, let d = Data(base64Encoded: body),
               let text = String(data: d, encoding: .utf8) {
                body = text
            }
            if body.count > traceBodyLimit { body = String(body.prefix(traceBodyLimit)) + "…[truncated]" }
        }
        lock.lock()
        let t = traces.removeValue(forKey: reqId)
        lock.unlock()
        guard var t = t else { return }
        t.postData = t.postData.isEmpty ? "" : t.postData
        writeTrace(t, reqId: reqId, note: "", body: body)
    }

    private func writeTrace(_ t: Trace, reqId: String, note: String, body: String = "") {
        var obj: [String: Any] = [
            "t": ISO8601DateFormatter().string(from: Date()),
            "id": reqId,
            "method": t.method,
            "url": t.url,
            "status": t.status,
            "mime": t.mime,
            "headers": t.headers,
            "postData": t.postData,
            "body": body,
        ]
        if !note.isEmpty { obj["note"] = note }
        guard let data = try? JSONSerialization.data(withJSONObject: obj, options: [.sortedKeys]),
              let line = String(data: data, encoding: .utf8) else { return }
        Logs.append(line + "\n", to: Self.traceFileURL, prefix: "api-trace")
        onLog?("接口已记录 · \(t.method) \(short(t.url)) → \(t.status)", .info)
    }

    // MARK: - 响应体抽取

    private func handle(_ method: String, _ params: [String: Any], _ w: Watcher) {
        let reqId = params["requestId"] as? String

        switch method {
        case "Network.requestWillBeSent":
            guard traceEnabled, let reqId,
                  let req = params["request"] as? [String: Any],
                  let url = req["url"] as? String, interested(url) else { return }
            var t = Trace(url: url, method: (req["method"] as? String) ?? "GET")
            t.postData = (req["postData"] as? String) ?? ""
            if let h = req["headers"] as? [String: Any] {
                for (k, v) in h { t.headers[k] = "\(v)" }
            }
            lock.lock(); traces[reqId] = t; lock.unlock()

        case "Network.requestWillBeSentExtraInfo":
            // Cookie 只在这个事件里，合并到同一 requestId
            guard traceEnabled, let reqId,
                  let h = params["headers"] as? [String: Any] else { return }
            lock.lock()
            if var t = traces[reqId] {
                for (k, v) in h { t.headers[k] = "\(v)" }
                traces[reqId] = t
            }
            lock.unlock()

        case "Network.responseReceived":
            guard let resp = params["response"] as? [String: Any],
                  let url = resp["url"] as? String,
                  let reqId else { return }
            let mime = (resp["mimeType"] as? String) ?? ""

            if traceEnabled {
                lock.lock()
                if var t = traces[reqId] {
                    t.status = (resp["status"] as? Int) ?? 0
                    t.mime = mime
                    traces[reqId] = t
                }
                lock.unlock()
            }

            // 静态资源不进卷面待检队列（JS 源码里也会出现 "subjectList" 字样）
            let u = url.lowercased()
            guard !u.hasSuffix(".js"), !u.hasSuffix(".css"), !u.hasSuffix(".png"),
                  !u.hasSuffix(".svg"), !u.hasSuffix(".woff2") else { return }
            guard !mime.contains("javascript"), !mime.contains("css"), !mime.contains("image") else { return }
            lock.lock()
            w.pending[reqId] = url
            w.mime[reqId] = mime
            lock.unlock()

        case "Network.loadingFinished":
            guard let reqId else { return }
            lock.lock()
            let url = w.pending.removeValue(forKey: reqId)
            let mime = w.mime.removeValue(forKey: reqId) ?? ""
            let tracing = traces[reqId] != nil
            lock.unlock()

            if tracing { Task { await self.finishTrace(reqId: reqId, client: w.client) } }
            guard let url else { return }
            Task { await self.fetchBody(reqId: reqId, url: url, mime: mime, w: w) }

        case "Network.loadingFailed":
            guard let reqId else { return }
            lock.lock()
            w.pending.removeValue(forKey: reqId)
            w.mime.removeValue(forKey: reqId)
            let t = traces.removeValue(forKey: reqId)
            lock.unlock()
            if let t { writeTrace(t, reqId: reqId, note: "loadFailed") }

        default:
            break
        }
    }

    /// 只在响应体确实携带 subjectList 时才解析；CDP 可能返回 base64 编码体
    private func fetchBody(reqId: String, url: String, mime: String, w: Watcher) async {
        guard let r = try? await w.client.send("Network.getResponseBody", ["requestId": reqId], timeout: 15) else { return }
        guard var body = r["body"] as? String, !body.isEmpty else { return }

        if (r["base64Encoded"] as? Bool) == true {
            guard let data = Data(base64Encoded: body),
                  let text = String(data: data, encoding: .utf8) else { return }
            body = text
        }
        // subjectList 一定在 JSON 里；不是 JSON 的（HTML/JS/日志）直接跳过
        guard body.contains("subjectList"), body.contains("{") else { return }
        guard let json = try? JSONSerialization.jsonObject(with: Data(body.utf8)) else { return }
        guard let list = Parser.findSubjectList(json), list.count >= 5 else { return }

        let paper = Parser.normalizePaper(list)
        guard !paper.isEmpty else { return }

        // 同一份卷可能被多个 target 同时看到，按内容哈希去重
        let h = Parser.paperHash(paper)
        lock.lock()
        let fresh = seenHashes.insert(h).inserted
        lock.unlock()
        guard fresh else { return }

        let src = sourceLabel(url, mime)
        onLog?("卷源命中 · \(src) · \(paper.count) 题", .ok)
        onPaper?(paper, src)
    }

    /// 从 URL 末段认出是哪个接口
    private func sourceLabel(_ url: String, _ mime: String) -> String {
        let tail = url.split(separator: "/").suffix(2).joined(separator: "/")
        for key in ["startExam", "switchPaper", "answerDetails", "examPreview", "result"] {
            if url.contains(key) { return key }
        }
        return tail.isEmpty ? "响应(\(mime))" : tail
    }

    private func short(_ s: String) -> String {
        s.count > 56 ? String(s.prefix(56)) + "…" : s
    }
}
