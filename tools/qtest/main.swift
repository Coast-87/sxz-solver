import Foundation

// 内存 mock：统计峰值并发、可注入 429
actor Mock {
    private var inflight = 0
    private(set) var peak = 0
    private(set) var calls = 0
    private var failFirst429 = 0
    private(set) var delayNs: UInt64 = 80_000_000

    func setFailFirst(_ n: Int) { failFirst429 = n }
    func setDelay(_ ns: UInt64) { delayNs = ns }

    func call(_ user: String) async throws -> String {
        calls += 1
        inflight += 1
        peak = max(peak, inflight)
        let d = delayNs
        try? await Task.sleep(nanoseconds: d)
        inflight -= 1

        if failFirst429 > 0 {
            failFirst429 -= 1
            throw LLMError.http(429, "rate limited")
        }
        return #"{"answers":["选项甲"],"confidence":"high","reason":"mock"}"#
    }

    func stats() -> (peak: Int, calls: Int) { (peak, calls) }
}

func cfg(concurrency: Int, rps: Double = 100) -> LLMConfig {
    var c = LLMConfig()
    c.baseURL = "http://mock"
    c.path = "/x"
    c.apiKey = "k"
    c.model = "m"
    c.concurrency = concurrency
    c.rps = rps
    c.retries = 2
    c.adaptive = true
    return c
}

var pass = 0, fail = 0
func check(_ ok: Bool, _ name: String, _ detail: String = "") {
    if ok { pass += 1; print("  ✓ \(name)") } else { fail += 1; print("  ✗ \(name)  \(detail)") }
}

print("== 并发上限 ==")
do {
    let mock = Mock()
    let q = LLMQueue(config: cfg(concurrency: 2)) { _, user, _ in
        try await mock.call(user)
    }
    await withTaskGroup(of: Void.self) { g in
        for i in 0..<12 { g.addTask { _ = await q.submit(lane: .batch, system: "s", user: "u\(i)") } }
    }
    let st = await mock.stats()
    check(st.peak <= 2, "峰值并发 ≤ 2", "得到 \(st.peak)")
    check(st.calls == 12, "12 次调用完成", "得到 \(st.calls)")
    print("     peak=\(st.peak) calls=\(st.calls)")
}

print("\n== live 优先于 batch ==")
do {
    let order = OrderLog()
    let mock = Mock()
    await mock.setDelay(120_000_000)
    let q = LLMQueue(config: cfg(concurrency: 1)) { _, user, _ in
        await order.append(user)
        return try await mock.call(user)
    }
    // 先塞 batch，再塞 live（并发 1，live 应排到前面）
    let batchTasks = (0..<3).map { i in
        Task { _ = await q.submit(lane: .batch, system: "s", user: "batch\(i)") }
    }
    try? await Task.sleep(nanoseconds: 10_000_000)
    let liveTask = Task { _ = await q.submit(lane: .live, system: "s", user: "LIVE") }
    _ = await liveTask.value
    for t in batchTasks { _ = await t.value }

    let seq = await order.snapshot()
    let liveIdx = seq.firstIndex(of: "LIVE") ?? 99
    check(liveIdx <= 1, "live 在前两位执行", "顺序 \(seq)")
    print("     执行顺序: \(seq)")
}

print("\n== 429 退避 + 自适应降并发 ==")
do {
    let mock = Mock()
    await mock.setFailFirst(3)
    await mock.setDelay(20_000_000)
    var c = cfg(concurrency: 4, rps: 100)
    c.retries = 3
    let q = LLMQueue(config: c) { _, user, _ in
        try await mock.call(user)
    }
    let r = await q.submit(lane: .live, system: "s", user: "x")
    switch r {
    case .success: check(true, "429 后重试成功")
    case .failure(let e): check(false, "429 后重试成功", e.localizedDescription)
    }
    let m = await q.snapshot()
    check(m.adaptiveLimit < 4, "自适应并发已下调", "limit=\(m.adaptiveLimit)")
    print("     limit=\(m.adaptiveLimit) rateLimited=\(m.rateLimited)")
}

print("\n== 401 立即熔断 ==")
do {
    let mock = Mock()
    let q = LLMQueue(config: cfg(concurrency: 2)) { _, _, _ in
        throw LLMError.http(401, "bad key")
    }
    let r1 = await q.submit(lane: .live, system: "s", user: "x")
    if case .failure = r1 { check(true, "首次 401 失败") } else { check(false, "首次 401 失败") }
    let r2 = await q.submit(lane: .live, system: "s", user: "y")
    if case .failure(let e) = r2, let le = e as? LLMError, case .circuitOpen = le {
        check(true, "后续请求被熔断")
    } else {
        check(false, "后续请求被熔断", "\(r2)")
    }
}

print("\n== 答案解析 ==")
let good = #"{"answers":["选项甲"],"confidence":"high","reason":"ok"}"#
let p1 = AnswerParser.parse(good)
check(p1?.answers.first == "选项甲", "JSON 解析", "\(String(describing: p1))")
check(p1?.confidence == .high, "置信度解析")

let wrapped = "```json\n{\"answers\":[\"对\"],\"confidence\":\"low\"}\n```"
check(AnswerParser.parse(wrapped)?.answers.first == "对", "代码块包裹")

let fallback = "答案是：B"
check(AnswerParser.parse(fallback)?.answers.first == "B", "正则兜底")

let plain = "错"
check(AnswerParser.parse(plain)?.answers.first == "错", "纯文本判定")

let opts = [PaperOption(key: "A", text: "选项甲"), PaperOption(key: "B", text: "坐标")]
let v = AnswerParser.validate(.init(answers: ["不存在的选项"], confidence: .high, reason: ""), against: opts)
check(v.confidence == .low, "答案不落选项 → 降置信")

print("\n== 回归：本次自查修复的 bug ==")
// BUG3：正则兜底给字母，必须能还原成选项原文
let paperOpts = [PaperOption(key: "A", text: "坐标"), PaperOption(key: "B", text: "选项甲"),
                 PaperOption(key: "C", text: "列表"), PaperOption(key: "D", text: "字典")]
let letterParsed = AnswerParser.parse("答案是：B")
check(letterParsed?.letterForm == true, "字母形态被标记")
let resolved = AnswerParser.resolveLetters(letterParsed?.answers ?? [], options: paperOpts)
check(resolved == ["选项甲"], "字母 B → 原文「选项甲」", "\(resolved)")

// BUG1：预留槽生效 —— 只跑 batch 时并发应为 limit-1
do {
    let mock2 = Mock()
    await mock2.setDelay(120_000_000)
    var c = cfg(concurrency: 4, rps: 100)
    c.reserveLiveSlot = true
    let q = LLMQueue(config: c) { _, user, _ in try await mock2.call(user) }
    await withTaskGroup(of: Void.self) { g in
        for i in 0..<12 { g.addTask { _ = await q.submit(lane: .batch, system: "s", user: "b\(i)") } }
    }
    let st = await mock2.stats()
    check(st.peak <= 3, "batch 只用 limit-1=3 个槽", "峰值 \(st.peak)")
    print("     peak=\(st.peak)（concurrency=4, reserve=true）")
}

// 隐患4：PaperOption 缺 isRight 也能解码
let json = #"{"key":"A","text":"选项甲"}"#
let opt = try? JSONDecoder().decode(PaperOption.self, from: Data(json.utf8))
check(opt?.text == "选项甲" && opt?.isRight == false, "isRight 缺省可解码")

// 隐患：rps=0 会让令牌桶永不补充，作业应被钳制而不是永久挂起
do {
    let mock3 = Mock()
    await mock3.setDelay(5_000_000)
    var c = cfg(concurrency: 2, rps: 0)
    let q = LLMQueue(config: c) { _, user, _ in try await mock3.call(user) }
    let done = await withTaskGroup(of: Bool.self) { g -> Bool in
        g.addTask {
            let r = await q.submit(lane: .batch, system: "s", user: "x")
            if case .success = r { return true }
            return false
        }
        g.addTask {
            try? await Task.sleep(nanoseconds: 4_000_000_000)
            return false
        }
        for await v in g where v { return true }
        return false
    }
    check(done, "rps=0 被钳制，作业仍能执行")
}

print("\n== 修复：AIMD 每请求只降一档 ==")
do {
    // 单请求连续 3 次 429 后成功：并发只应从 4 降到 2，而不是 4→1
    let mock = Mock()
    await mock.setFailFirst(3)
    await mock.setDelay(10_000_000)
    var c = cfg(concurrency: 4, rps: 100)
    c.retries = 3
    let q = LLMQueue(config: c) { _, user, _ in try await mock.call(user) }
    _ = await q.submit(lane: .live, system: "s", user: "x")
    let m = await q.snapshot()
    check(m.adaptiveLimit == 2, "3 次 429 只降一档（4→2）", "limit=\(m.adaptiveLimit)")
    print("     limit=\(m.adaptiveLimit)（旧行为会降到 1）")
}

print("\n== 修复：停止时中断在飞请求 ==")
do {
    // 传输层模拟真实 URLSession：取消时抛错，而不是跑完再返回
    let q = LLMQueue(config: cfg(concurrency: 4)) { _, _, _ in
        try await Task.sleep(nanoseconds: 2_000_000_000)
        if Task.isCancelled { throw CancellationError() }
        return #"{"answers":["选项甲"],"confidence":"high"}"#
    }
    let tasks = (0..<3).map { i in
        Task { await q.submit(lane: .batch, system: "s", user: "c\(i)") }
    }
    try? await Task.sleep(nanoseconds: 250_000_000)   // 让它们起飞
    let t0 = Date()
    await q.cancelAll()
    var cancelled = 0
    for t in tasks {
        let r = await t.value
        if case .failure(let e) = r, let le = e as? LLMError, case .cancelled = le { cancelled += 1 }
    }
    let ms = Int(Date().timeIntervalSince(t0) * 1000)
    check(cancelled == 3, "3 个在飞请求全部返回已取消", "取消 \(cancelled)/3")
    check(ms < 800, "中断后立即返回（不等 2s 超时）", "耗时 \(ms)ms")
    print("     取消耗时 \(ms)ms")

    let after = await q.submit(lane: .live, system: "s", user: "after")
    var usable = false
    if case .failure(let e) = after, let le = e as? LLMError, case .cancelled = le { usable = false }
    else { usable = true }
    check(usable, "停止后队列仍可继续使用（熔断/自适应已复位）")
}

print("\n== 修复：调用方取消能打断排队 ==")
do {
    let q = LLMQueue(config: cfg(concurrency: 1)) { _, _, _ in
        try await Task.sleep(nanoseconds: 800_000_000)
        if Task.isCancelled { throw CancellationError() }
        return #"{"answers":["选项甲"],"confidence":"high"}"#
    }
    let first = Task { await q.submit(lane: .batch, system: "s", user: "a") }
    try? await Task.sleep(nanoseconds: 120_000_000)     // 第一个起飞占满并发
    let second = Task { await q.submit(lane: .batch, system: "s", user: "b") }
    try? await Task.sleep(nanoseconds: 120_000_000)     // 第二个在排队
    let t0 = Date()
    second.cancel()
    let r = await second.value
    let ms = Int(Date().timeIntervalSince(t0) * 1000)
    var isCancelled = false
    if case .failure(let e) = r, let le = e as? LLMError, case .cancelled = le { isCancelled = true }
    check(isCancelled && ms < 400, "排队中的作业被取消并立即返回", "\(r) \(ms)ms")
    _ = await first.value
}

print("\n结果: \(pass) 通过 / \(fail) 失败")
exit(fail == 0 ? 0 : 1)

actor OrderLog {
    private var items: [String] = []
    func append(_ s: String) { items.append(s) }
    func snapshot() -> [String] { items }
}
