import Foundation
import SwiftUI

/// 编排层：连接 → 读题 → （M3 起）解题 → （M4 起）推送
@MainActor
final class Engine: ObservableObject {
    @Published private(set) var state: EngineState = .idle
    @Published private(set) var logs: [LogLine] = []
    @Published private(set) var current: ScreenQuestion?
    @Published private(set) var paper: [PaperQuestion] = []
    @Published private(set) var lastUpdate: Date?
    @Published private(set) var answers: [String: AnswerRecord] = [:]
    @Published private(set) var advice: Advice?
    @Published private(set) var solving = false
    @Published private(set) var solved = 0
    @Published private(set) var solveTotal = 0
    @Published private(set) var metrics: LLMQueue.Metrics?

    private var capture: Capture
    private var client: CDPClient?
    private var loopTask: Task<Void, Never>?
    private var grabTask: Task<Void, Never>?
    private var solveTask: Task<Void, Never>?
    private var liveTask: Task<Void, Never>?
    private var lastDiagnoseAt = Date.distantPast
    /// L1 冗余：常驻卷源嗅探器（挂所有 page target）
    private var sniffer: PaperSniffer?
    private var lastMemoryTry = Date.distantPast
    private var pageMissingSince: Date?
    private var fillingPaper = false
    /// 整卷来自哪条通道（startExam / 内存 / 重放 …），只用于显示与推送
    private(set) var paperSource = ""
    private var lastSignature = ""
    private var nilStreak = 0
    private var solver: Solver?
    private var lastLiveKey = ""
    private let pusher = Pusher()
    private var lastPushedKey = ""
    private var lastSysKey = ""
    /// 冗余卷源：读屏累积到的题目（抓卷失败时的兜底）
    private(set) var screenAccum: [String: ScreenQuestion] = [:]
    private var lastSysTime = Date.distantPast

    static let shared = Engine()

    init(port: Int = Settings.storedPort) {
        capture = Capture(port: port)
    }

    func reconfigure(port: Int) {
        stop()
        capture = Capture(port: port)
    }

    // MARK: - 日志

    /// 每次写入按"当下"的日期算文件名：跨天运行会自动写进新一天的文件
    private static var logFileURL: URL {
        let f = DateFormatter(); f.dateFormat = "yyyy-MM-dd"
        return Settings.logsDir.appendingPathComponent("engine-\(f.string(from: Date())).log")
    }

    private func writeToFile(_ text: String, _ level: LogLine.Level) {
        let f = DateFormatter(); f.dateFormat = "HH:mm:ss"
        let tag = switch level {
        case .ok: "OK  "
        case .warn: "WARN"
        case .error: "ERR "
        case .info: "INFO"
        }
        Logs.append("[\(f.string(from: Date()))] \(tag) \(text)\n", to: Self.logFileURL, prefix: "engine")
    }

    func append(_ text: String, _ level: LogLine.Level = .info) {
        writeToFile(text, level)
        let f = DateFormatter()
        f.dateFormat = "HH:mm:ss"
        logs.append(LogLine(time: Date(), level: level, text: text))
        if logs.count > 300 { logs.removeFirst(logs.count - 300) }
    }

    // MARK: - 生命周期

    func toggle() {
        if loopTask == nil { start() } else { stop() }
    }

    func start() {
        guard loopTask == nil else { return }
        state = .waitingPage
        append("开始监听（端口 \(Settings.storedPort)）", .info)
        notify(.listening(port: Settings.storedPort))
        ensureSniffer()
        loopTask = Task { [weak self] in await self?.runLoop() }
    }

    /// 卷源嗅探器常驻：挂上所有 page target，任何时刻收到整卷都回调。
    /// 与「先点抓卷还是先进考场」无关。
    private func ensureSniffer() {
        if sniffer == nil {
            let s = PaperSniffer(port: Settings.storedPort)
            s.traceEnabled = Settings.shared.apiTrace
            s.onPaper = { [weak self] paper, source in
                Task { @MainActor in self?.absorbPaper(paper, source: source) }
            }
            s.onLog = { [weak self] msg, lvl in
                Task { @MainActor in self?.append(msg, lvl) }
            }
            sniffer = s
        }
        sniffer?.start()
    }

    func stop() {
        let hadInflight = solveTask != nil || liveTask != nil
        loopTask?.cancel(); loopTask = nil
        grabTask?.cancel(); grabTask = nil
        solveTask?.cancel(); solveTask = nil
        liveTask?.cancel(); liveTask = nil
        // 中断在飞的 LLM 请求：否则"点了停止"仍会跑完并推送
        if let s = solver { Task { await s.cancel() } }
        sniffer?.stop(); sniffer = nil
        solving = false
        client?.close(); client = nil
        state = .stopped
        append(hadInflight ? "已停止（在飞的解题请求已中断）" : "已停止", .warn)
    }

    // MARK: - 主循环

    private func runLoop() async {
        var reconnectFailures = 0

        while !Task.isCancelled {
            // 1) 端口
            guard await capture.isPortOpen() else {
                if state != .waitingPage {
                    state = .waitingPage
                    append("调试端口 \(Settings.storedPort) 未开启，等待中…", .warn)
                    notify(.portDown(port: Settings.storedPort))
                }
                try? await Task.sleep(for: .seconds(3))
                continue
            }

            // 2) 答题页
            guard let target = await capture.findExamTarget() else {
                if pageMissingSince == nil { pageMissingSince = Date() }
                if let since = pageMissingSince, Date().timeIntervalSince(since) > 30, state == .running {
                    state = .waitingPage
                    current = nil
                    advice = nil
                    lastSignature = ""
                    append("答题页已消失（交卷或退出考试）", .warn)
                    notify(.leftExam)
                }
                if state != .waitingPage { state = .waitingPage }
                try? await Task.sleep(for: .seconds(2))
                continue
            }
            pageMissingSince = nil

            // 3) 连接
            if client == nil || client?.isClosed == true {
                do {
                    let c = try await capture.connect(to: target)
                    client = c
                    // 冗余：万一将来改成 WS/SSE 下发，这里能发现
                    _ = try? await c.send("Network.enable", [:])
                    c.onEvent = { [weak self] method, params in
                        guard let self else { return }
                        switch method {
                        case "Network.webSocketCreated":
                            let url = (params["url"] as? String) ?? ""
                            Task { @MainActor in
                                self.append("检测到 WebSocket：\(url.prefix(80))", .warn)
                                self.sysNotify("检测到 WebSocket", url.prefix(80).description, urgent: true)
                            }
                        case "Network.eventSourceMessageReceived":
                            Task { @MainActor in
                                self.append("检测到 SSE 事件流", .warn)
                            }
                        default: break
                        }
                    }
                    reconnectFailures = 0
                    state = .running
                    append("已接入答题页", .ok)
                    notify(.pageConnected)
                } catch {
                    reconnectFailures += 1
                    append("接入失败(\(reconnectFailures)/3)：\(error.localizedDescription)", .error)
                    if reconnectFailures >= 3 {
                        state = .failed("连接失败")
                    }
                    try? await Task.sleep(for: .seconds(2))
                    continue
                }
            }

            // 4) 读当前题
            if let c = client {
                do {
                    let q = try await capture.readCurrentQuestion(c)
                    if let q {
                        nilStreak = 0
                        let sig = "\(q.no)|\(q.stem.prefix(40))"
                        if sig != lastSignature {
                            lastSignature = sig
                            // 屏幕题型只能按选项数猜（多选也常常 4 项）；有整卷时以卷面题型为准
                            var shown = q
                            if let pq = paperQuestion(for: q), !pq.type.isEmpty, pq.type != "未知" {
                                shown.type = pq.type
                            }
                            current = shown
                            lastUpdate = Date()
                            if screenAccum.count < 300 { screenAccum[q.no] = shown }
                            append("第 \(shown.no) 题 · \(shown.type) · \(shown.options.count) 个选项", .ok)
                            refreshAdvice()
                            autoSolveIfNeeded(shown)
                            // L2：整卷还没到手时顺手试一次页面内存（最多 15 秒一次）
                            if paper.isEmpty, Date().timeIntervalSince(lastMemoryTry) > 15 {
                                lastMemoryTry = Date()
                                Task { [weak self] in
                                    guard let self else { return }
                                    let probe = await self.capture.readPaperFromMemory(c)
                                    guard probe.ok else {
                                        self.append("内存探测未命中 · \(probe.detail)", .info)
                                        return
                                    }
                                    self.absorbPaper(probe.paper, source: "页面内存", announce: false)
                                    self.append("冗余补卷成功 · \(probe.detail)", .ok)
                                    self.notify(.paperRecovered(count: probe.paper.count, source: "页面内存"))
                                }
                            }
                        }
                    } else {
                        // 连续读不到题目 = 已离开答题页（交卷/退出），清空展示避免误导
                        nilStreak += 1
                        if nilStreak >= 3, current != nil {
                            current = nil
                            advice = nil
                            lastSignature = ""
                            append("已离开答题页，清空当前题", .info)
                            notify(.leftExam)
                        }
                    }
                } catch {
                    append("读题失败：\(error.localizedDescription)", .warn)
                    client?.close()
                    client = nil
                }
            }

            try? await Task.sleep(for: .seconds(1))
        }
    }

    // MARK: - 诊断

    /// 自检：端口 → 目标列表 → evaluate 通路
    func diagnose() {
        lastDiagnoseAt = Date()
        Task { [weak self] in
            guard let self else { return }
            self.append("— 诊断 —", .info)

            let open = await self.capture.isPortOpen()
            self.append(open ? "端口 \(Settings.storedPort) 可访问" : "端口 \(Settings.storedPort) 不可访问", open ? .ok : .error)
            guard open else { return }

            guard let list = try? await CDPClient.listTargets(port: Settings.storedPort) else {
                self.append("无法读取 /json（客户端是否以 --remote-debugging-port 启动？）", .error)
                return
            }
            self.append("发现 \(list.count) 个 page target", .info)
            for t in list.prefix(6) {
                let short = t.url.count > 64 ? String(t.url.prefix(64)) + "…" : t.url
                self.append("· \(short)", .info)
            }

            if await self.capture.findExamTarget() != nil {
                self.append("已发现答题页（examContent）", .ok)
            } else {
                self.append("未发现答题页，进入考试后会自动接入", .warn)
            }

            if let first = list.first, let c = try? await self.capture.connect(to: first) {
                if let title = try? await c.evaluate("document.title") {
                    self.append("evaluate 通路正常 · title=\(title.prefix(24))", .ok)
                } else {
                    self.append("evaluate 失败", .error)
                }
                c.close()
            }
        }
    }

    /// 窗口出现时用：监听中不再诊断，30 秒内不重复诊断（以前每次 onAppear 都刷一屏）
    func diagnoseIfNeeded(minInterval: TimeInterval = 30) {
        guard state == .idle || state == .stopped || isFailed else { return }
        guard Date().timeIntervalSince(lastDiagnoseAt) >= minInterval else { return }
        diagnose()
    }

    private var isFailed: Bool {
        if case .failed = state { return true }
        return false
    }

    // MARK: - 抓卷（L1 嗅探 + L2 内存 + L3 重放）

    func grabPaper() {
        guard grabTask == nil else { return }
        ensureSniffer()
        grabTask = Task { [weak self] in
            guard let self else { return }
            defer { self.grabTask = nil }

            if !self.paper.isEmpty {
                self.append("已有整卷 · \(self.paper.count) 题（来源 \(self.paperSource.isEmpty ? "本地缓存" : self.paperSource)），点「解题」即可", .ok)
                return
            }

            var waited = 0
            while !(await self.capture.isPortOpen()) {
                if Task.isCancelled { return }
                if waited >= 600 {
                    self.append("抓卷取消：调试端口一直未开启", .error)
                    self.notify(.portDown(port: Settings.storedPort))
                    return
                }
                if waited == 0 { self.append("等待调试端口…", .warn) }
                try? await Task.sleep(for: .seconds(2)); waited += 2
            }

            let n = self.sniffer?.attachedCount ?? 0
            self.append("全量卷源监听已就绪（\(n) 个页面），请在客户端点「开始答题」", .info)

            // 由嗅探器回调 absorbPaper；这里只负责等待与兜底
            while self.paper.isEmpty {
                if Task.isCancelled { return }
                if waited >= 1800 {
                    self.append("等待 30 分钟仍未捕获整卷，转兜底通道…", .warn)
                    break
                }
                try? await Task.sleep(for: .seconds(2)); waited += 2
            }
            if self.paper.isEmpty {
                await self.recoverPaper(reason: "抓卷超时")
            }
        }
    }

    /// 任一卷源通道送来整卷
    func absorbPaper(_ incoming: [PaperQuestion], source: String, announce: Bool = true) {
        guard !incoming.isEmpty else { return }
        if paper.isEmpty {
            paper = incoming
            paperSource = source
            savePaper()
            append("整卷已就位 · \(incoming.count) 题 · 来源 \(source)", .ok)
            if announce { notify(.paperCaptured(count: incoming.count, source: source)) }
            loadAnswers()      // 整卷到手：把答案键归一到卷面（判断题去重）
            return
        }
        guard Parser.paperHash(incoming) != Parser.paperHash(paper) else {
            // 同一份卷（例如重考同一套题）：不重复写入，但要留痕 + 通知，确认捕获真的命中了
            append("卷源命中 · \(incoming.count) 题 · 与本地卷一致（来源 \(source)）", .info)
            notify(.paperCaptured(count: incoming.count, source: "\(source)·与本地一致"))
            return
        }
        paperSource = source
        mergePaper(incoming)
    }

    /// L2 → L3 兜底补卷。返回是否拿到整卷。
    @discardableResult
    func recoverPaper(reason: String) async -> Bool {
        if !paper.isEmpty { return true }
        append("开始兜底补卷（\(reason)）：内存 → 重放", .info)

        guard await capture.isPortOpen() else {
            append("兜底失败：调试端口未开", .warn)
            notify(.paperMissing)
            return false
        }
        var c = client
        if c == nil, let t = await capture.findExamTarget() {
            c = try? await capture.connect(to: t)
        }
        guard let c else {
            append("兜底失败：找不到答题页 target", .warn)
            notify(.paperMissing)
            return false
        }

        // ① 页面内存（examininfo.subjectList）
        let mem = await capture.readPaperFromMemory(c)
        if mem.ok {
            absorbPaper(mem.paper, source: "页面内存", announce: false)
            append("冗余恢复成功 · \(mem.detail)", .ok)
            notify(.paperRecovered(count: mem.paper.count, source: "页面内存"))
            return true
        }
        append("内存探测未命中 · \(mem.detail)", .info)

        // ② 页面内重放 answerDetails —— 2026-11-05 实测：考试进行中服务端一律回
        //    「参数无效异常」（headers/query/请求体 4 种组合全试过），故默认不走。
        //    代码与 tools/papercheck --replay 保留，待交卷态抓到可用请求后再启用。
        if Settings.shared.replayFallback {
            let rep = await capture.readPaperByReplay(c)
            if rep.ok {
                absorbPaper(rep.paper, source: "重放answerDetails", announce: false)
                append("冗余恢复成功 · \(rep.detail)", .ok)
                notify(.paperRecovered(count: rep.paper.count, source: "重放 answerDetails"))
                return true
            }
            append("重放未命中 · \(rep.detail)", .warn)
        }

        notify(.paperMissing)
        return false
    }

    /// 最后一层：把读屏累积的题当成卷
    private func useFallbackPaper() {
        guard !screenAccum.isEmpty else { return }
        paper = fallbackPaper
        paperSource = "读屏累积"
        savePaper()
        append("改用读屏累积的 \(paper.count) 道题", .warn)
        notify(.paperSuspicious(detail: "整卷没抓到，改用读屏累积的 \(paper.count) 题（可能不全，翻页越多越全）"))
    }

    // MARK: - 解题

    func solvePaper() {
        guard !solving else { return }
        // 整卷为空：先走冗余补卷（内存 → 重放），最后才用读屏累积
        if paper.isEmpty {
            guard !fillingPaper else { return }
            fillingPaper = true
            append("整卷为空，先走冗余补卷（页面内存 → 重放 → 读屏累积）…", .warn)
            Task { [weak self] in
                guard let self else { return }
                _ = await self.recoverPaper(reason: "解题前补卷")
                if self.paper.isEmpty { self.useFallbackPaper() }
                self.fillingPaper = false
                if self.paper.isEmpty {
                    self.append("补卷失败：内存/重放/读屏都没拿到题，无法解题", .error)
                    self.notify(.paperMissing)
                    return
                }
                self.solvePaper()
            }
            return
        }

        let config = LLMConfig.fromSettings()
        guard config.ready else {
            append("LLM 未配置：请到设置填写 Base URL 与 API Key", .error)
            return
        }

        solving = true
        solved = 0
        solveTotal = paper.count
        append("开始批量解题 · \(paper.count) 题 · 并发 \(config.concurrency) · 模型 \(config.model)", .info)
        notify(.solveStart(count: paper.count, model: config.model))

        let s = Solver(config: config)
        solver = s

        // 快照，避免后台任务跨线程读 @Published
        let paperSnapshot = paper
        let cachedSnapshot = answers          // 键 = 内容哈希（题干+选项）

        solveTask = Task { [weak self] in
            guard let self else { return }
            let (result, failed) = await s.solveAll(
                paper: paperSnapshot,
                config: config,
                cached: cachedSnapshot
            ) { _, key, rec in
                Task { @MainActor in
                    if let rec {
                        self.answers[key] = rec
                        self.solved += 1
                    }
                    self.refreshAdvice()
                }
            }

            let cancelled = Task.isCancelled
            await MainActor.run {
                self.solving = false
                self.answers = result
                self.saveAnswers()
                self.refreshAdvice()
                guard !cancelled else {
                    self.append("批量解题已取消 · 已保留 \(result.count) 题", .warn)
                    self.notify(.solveCancelled(count: result.count))
                    return
                }
                let high = result.values.filter { $0.confidence == .high }.count
                self.append("批量解题完成 · \(result.count)/\(self.paper.count) · 高置信 \(high)" +
                            (failed.isEmpty ? "" : " · 失败 \(failed.joined(separator: ","))"),
                            failed.isEmpty ? .ok : .warn)
                self.notify(.solveDone(count: result.count, high: high, failed: failed))
                Task { self.metrics = await s.metrics() }
            }
        }
    }

    /// 实时解当前这一题（live 通道）
    func solveCurrent() {
        guard let q = current else {
            append("当前没有题目", .warn)
            return
        }
        let config = LLMConfig.fromSettings()
        guard config.ready else {
            append("LLM 未配置：请到设置填写 Base URL 与 API Key", .error)
            return
        }
        let key = q.contentKey
        guard key != lastLiveKey else { return }
        lastLiveKey = key

        let s = solver ?? Solver(config: config)
        solver = s
        append("实时解题 第 \(q.no) 题…", .info)

        liveTask = Task { [weak self] in
            guard let self else { return }
            let r = await s.solveLive(question: q, config: config)
            await MainActor.run {
                switch r {
                case .success(let rec):
                    self.answers[q.contentKey] = rec
                    self.refreshAdvice()
                    self.saveAnswers()
                    self.append("第 \(q.no) 题 → \(self.advice?.letters ?? "?")（\(rec.confidence.label)置信）", .ok)
                case .failure(let e):
                    self.append("第 \(q.no) 题 解题失败：\(e.localizedDescription)", .error)
                    self.lastLiveKey = ""
                    if (e as? LLMError)?.fatal == true {
                        self.notify(.llmFatal(reason: e.localizedDescription))
                    } else {
                        self.notify(.solveFailed(no: q.no, reason: e.localizedDescription))
                    }
                }
                Task { self.metrics = await s.metrics() }
            }
        }
    }

    private func autoSolveIfNeeded(_ q: ScreenQuestion) {
        guard Settings.shared.llmAutoLive else { return }
        guard answers[q.contentKey] == nil else { return }
        guard LLMConfig.fromSettings().ready else { return }
        solveCurrent()
    }

    /// answers 的键是「题干+选项」内容哈希，不是题号 —— 换卷复用题号也不会错配
    func answer(for q: ScreenQuestion) -> AnswerRecord? { answers[q.contentKey] }
    func answer(for q: PaperQuestion) -> AnswerRecord? { answers[q.contentKey] }

    private func refreshAdvice() {
        guard let q = current, let rec = answers[q.contentKey] else {
            advice = nil
            return
        }
        // 铁律一：屏幕选项集合必须与卷面一致，否则拒答
        if let pq = paperQuestion(for: q) {
            let chk = Parser.optionSetCheck(screen: q.options.map(\.text), paper: pq.options.map(\.text))
            if chk.total > 0, Double(chk.matched) / Double(chk.total) < 0.8 {
                advice = nil
                append("第 \(q.no) 题 屏幕选项与卷面只对上 \(chk.matched)/\(chk.total)，按铁律拒答", .error)
                notify(.optionMismatch(no: q.no, matched: chk.matched, total: chk.total))
                return
            }
        }
        advice = Parser.buildAdvice(question: q, record: rec, isJudge: q.type.contains("判断"))
        pushIfNeeded()
    }

    /// 卷面里与屏幕题对应的那道：先按题号，再按题干归一化
    private func paperQuestion(for q: ScreenQuestion) -> PaperQuestion? {
        if let hit = paper.first(where: { $0.no == q.no }) { return hit }
        let n = Parser.norm(q.stem)
        guard !n.isEmpty else { return nil }
        return paper.first { Parser.norm($0.stem) == n }
    }

    // MARK: - 系统事件推送

    /// 分级推送：critical 必发（timeSensitive）、important 去重 90s、routine 只在「全部」级别发送。
    func notify(_ event: SystemEvent) {
        let maxP = Settings.shared.systemNotifyMaxPriority
        guard event.priority <= maxP else {
            // 只对「本该发却被设置挡住」的情况留痕，常规噪音不刷屏
            if event.priority <= 1 {
                append("系统通知被级别拦截：\(event.title)（当前 \(Settings.shared.barkSystemLabel)）", .info)
            }
            return
        }
        pushSystem(event.title, event.body,
                   urgent: event.priority == 0,
                   priority: event.priority,
                   dedupKey: event.dedupKey)
    }

    /// 兼容入口：自定义文案
    func sysNotify(_ title: String, _ detail: String = "", urgent: Bool = false) {
        pushSystem(title, detail, urgent: urgent, priority: urgent ? 0 : 1, dedupKey: title + "|" + detail)
    }

    private func pushSystem(_ title: String, _ body: String, urgent: Bool, priority: Int, dedupKey key: String) {
        guard Settings.shared.barkSystemLevel != "off" else { return }
        var cfg = BarkConfig.systemFromSettings()
        guard cfg.ready else { return }
        if urgent {
            cfg.level = "timeSensitive"
            cfg.sound = Settings.shared.barkSoundName     // 关键事件响铃
        }

        let now = Date()
        // critical 不去重（但 5 秒内同一条只发一次，避免风暴）；其余 90 秒去重
        let window: TimeInterval = priority == 0 ? 5 : 90
        if key == lastSysKey, now.timeIntervalSince(lastSysTime) < window { return }
        lastSysKey = key
        lastSysTime = now

        Task { [weak self] in
            guard let self else { return }
            do {
                try await self.pusher.push(config: cfg, title: title, body: body.isEmpty ? " " : body)
                await MainActor.run { self.append("系统通知已推送 · \(title)", .ok) }
            } catch {
                await MainActor.run { self.append("系统通知推送失败：\(error.localizedDescription)", .warn) }
            }
        }
    }

    // MARK: - 推送

    private func pushIfNeeded() {
        guard let a = advice, !a.picks.isEmpty else { return }
        let cfg = BarkConfig.fromSettings()
        guard cfg.ready else { return }

        let key = "\(a.question.no)|\(a.letters)"
        guard key != lastPushedKey else { return }
        lastPushedKey = key

        let (title, body) = Pusher.compose(advice: a, mini: cfg.mini)
        Task { [weak self] in
            guard let self else { return }
            do {
                try await self.pusher.push(config: cfg, title: title, body: body)
                await MainActor.run {
                    self.append("已推送 第\(a.question.no)题 → \(a.letters)", .ok)
                    self.auditPush(a)
                }
            } catch {
                await MainActor.run {
                    self.append("推送失败：\(error.localizedDescription)", .error)
                    self.lastPushedKey = ""
                }
            }
        }
    }

    /// 手动补推当前题
    func repush() {
        guard advice != nil else {
            append("当前没有可推送的建议", .warn)
            return
        }
        lastPushedKey = ""
        pushIfNeeded()
    }

    private func auditPush(_ a: Advice) {
        let url = Settings.logsDir.appendingPathComponent("history.log")
        let ts = ISO8601DateFormatter().string(from: Date())
        let line = "\(ts)\t第\(a.question.no)题\t\(a.letters)\t\(a.confidence.label)\t\(a.picks.map(\.text).joined(separator: " / "))\n"
        Logs.append(line, to: url, prefix: "history")   // 超过 2 MB 自动轮转，30 天后清理
    }

    // MARK: - 卷面合并 / 兜底卷

    /// 新卷合并：题号集合相同视为"同一份卷子的新版本"→ 整体替换；否则按题干去重追加
    private func mergePaper(_ incoming: [PaperQuestion]) {
        guard !incoming.isEmpty else { return }
        let inNos = Set(incoming.map(\.no))
        let curNos = Set(paper.map(\.no))
        if inNos == curNos {
            if incoming != paper {
                paper = incoming
                savePaper()
                append("卷子已更新（同题号，内容有变）· \(incoming.count) 题", .ok)
                notify(.paperMerged(count: incoming.count, isNewVersion: true))
            }
            return
        }
        var seen = Set(paper.map { Parser.norm($0.stem) })
        var appended = 0
        for q in incoming where !seen.contains(Parser.norm(q.stem)) {
            seen.insert(Parser.norm(q.stem))
            paper.append(q)
            appended += 1
        }
        if appended > 0 {
            paper.sort { (Int($0.no) ?? 0) < (Int($1.no) ?? 0) }
            savePaper()
            append("卷入新题 \(appended) 道（累计 \(paper.count)）", .ok)
            notify(.paperMerged(count: paper.count, isNewVersion: false))
        }
    }

    /// 兜底卷：把读屏累积到的题转成卷（抓卷失败时用）
    private var fallbackPaper: [PaperQuestion] {
        screenAccum.values
            .sorted { (Int($0.no) ?? 0) < (Int($1.no) ?? 0) }
            .map { q in
                PaperQuestion(no: q.no, type: q.type, score: "",
                              stem: q.stem,
                              options: q.options.map { PaperOption(key: $0.key, text: $0.text) })
            }
    }

    // MARK: - 持久化

    private func savePaper() {
        do {
            let data = try JSONEncoder.pretty.encode(paper)
            try data.write(to: Settings.dataDir.appendingPathComponent("paper.json"))
            append("整卷已保存 paper.json", .ok)
        } catch {
            append("保存整卷失败：\(error.localizedDescription)", .warn)
        }
    }

    private func saveAnswers() {
        do {
            let data = try JSONEncoder.pretty.encode(answers)
            try data.write(to: Settings.dataDir.appendingPathComponent("answers.json"))
        } catch {
            append("保存答案失败：\(error.localizedDescription)", .warn)
        }
    }

    /// 卷子刚到、本地答案还是空的时候补读一次（含旧格式迁移）
    private func loadAnswersIfNeeded() {
        guard answers.isEmpty else { return }
        loadAnswers()
    }

    private func loadAnswers() {
        let url = Settings.dataDir.appendingPathComponent("answers.json")
        guard let data = try? Data(contentsOf: url),
              let dict = try? JSONDecoder().decode([String: AnswerRecord].self, from: data) else { return }

        // 没有卷子就无从归位：原样保留，一条都不许丢（等整卷到手再迁）
        if paper.isEmpty {
            answers = dict
            append("已加载本地答案 · \(dict.count) 题（等待整卷到手后再归位）", .info)
            refreshAdvice()
            return
        }

        var byNo: [String: PaperQuestion] = [:]
        for q in paper { byNo[q.no] = q }
        var byStem: [String: PaperQuestion] = [:]
        for q in paper where !Parser.norm(q.stem).isEmpty {
            let n = Parser.norm(q.stem)
            if byStem[n] == nil { byStem[n] = q }
        }
        let paperKeys = Set(paper.map(\.contentKey))

        var merged: [String: AnswerRecord] = [:]
        var dropped = 0
        var changed = false

        // 同题两条（判断题旧键 / 屏幕键与卷面键）只留置信度更高的那条
        func put(_ key: String, _ rec: AnswerRecord) {
            if let old = merged[key] {
                changed = true
                if old.confidence == .high && rec.confidence != .high { return }
            }
            merged[key] = rec
        }

        for (k, rec) in dict.sorted(by: { $0.key < $1.key }) {
            var r = rec
            if k.hasPrefix("q") && paperKeys.contains(k) {
                merged[k] = merged[k].map { old in
                    if old.confidence == .high && r.confidence != .high { return old }
                    changed = true
                    return r
                } ?? r
                continue
            }
            if let q = byNo[k] {                    // 旧格式：题号键
                r.no = q.no
                if r.stem.isEmpty { r.stem = String(q.stem.prefix(80)) }
                put(q.contentKey, r)
                changed = true
                continue
            }
            if !r.stem.isEmpty, let q = byStem[Parser.norm(r.stem)] {   // 历史残留键：按题干归位
                r.no = q.no
                put(q.contentKey, r)
                changed = true
                continue
            }
            dropped += 1
        }

        answers = merged
        append("已加载本地答案 · \(merged.count) 题" +
               (dropped > 0 ? "（丢弃 \(dropped) 条对应不上现卷的旧答案）" : ""), .info)
        if changed || dropped > 0 {
            saveAnswers()
            append("答案索引已归一到「题干+选项」（判断题按结论记同一键，不再重复）", .ok)
        }
        refreshAdvice()
    }

    func loadPaper() {
        let url = Settings.dataDir.appendingPathComponent("paper.json")
        if let data = try? Data(contentsOf: url) {
            if let paper = try? JSONDecoder().decode([PaperQuestion].self, from: data) {
                self.paper = paper
                append("已加载本地整卷 · \(paper.count) 题", .info)
            } else {
                append("本地整卷解析失败（字段不匹配），已忽略", .warn)
            }
        }
        // 整卷缺失也要把答案读进来：键是内容哈希，等卷子到手自然对上
        loadAnswersIfNeeded()
    }
}

extension JSONEncoder {
    static var pretty: JSONEncoder {
        let e = JSONEncoder()
        e.outputFormatting = [.prettyPrinted, .withoutEscapingSlashes, .sortedKeys]
        return e
    }
}
