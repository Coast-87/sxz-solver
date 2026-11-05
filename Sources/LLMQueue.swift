import Foundation

/// 并发控制：四级限流（并发 / RPS / 预算）+ 双通道优先级 + AIMD + 熔断 + 可取消
actor LLMQueue {
    enum Lane: Int, Sendable { case live = 0, batch = 1 }

    private struct Job: Sendable {
        let id: String
        let lane: Lane
        let system: String
        let user: String
    }

    typealias Transport = @Sendable (_ system: String, _ user: String, _ config: LLMConfig) async throws -> String

    private let transport: Transport
    private var config: LLMConfig

    private var pending: [(job: Job, cont: CheckedContinuation<Result<String, Error>, Never>)] = []
    private var active = 0
    /// 在飞请求的任务句柄：停止时逐个 cancel，网络请求立即中断
    private var activeTasks: [String: Task<Void, Never>] = [:]
    /// 取消信号早于入队到达时先记下，注册时立刻失败（避免悬挂）
    private var cancelledIds: Set<String> = []
    private var adaptiveLimit: Int

    // 令牌桶（RPS）
    private var tokens: Double
    private var lastRefill = Date()
    private var refillScheduled = false

    // 熔断
    private var consecutiveFailures = 0
    private var circuitUntil: Date?
    private var successStreak = 0

    // 指标
    private(set) var metrics = Metrics()

    struct Metrics: Sendable {
        var active = 0
        var queued = 0
        var done = 0
        var failed = 0
        var rateLimited = 0
        var avgLatencyMs = 0
        var adaptiveLimit = 0
    }

    init(config: LLMConfig, transport: Transport? = nil) {
        var c = config
        c.rps = max(0.2, c.rps)          // 0 会让令牌桶永不补充，作业永久排队
        c.concurrency = max(1, c.concurrency)
        self.config = c
        self.transport = transport ?? { system, user, cfg in
            try await LLMClient().complete(system: system, user: user, config: cfg)
        }
        self.adaptiveLimit = max(1, c.concurrency)
        self.tokens = max(1, c.rps * 2)
        self.metrics.adaptiveLimit = adaptiveLimit
    }

    func update(config: LLMConfig) {
        var c = config
        c.rps = max(0.2, c.rps)
        c.concurrency = max(1, c.concurrency)
        self.config = c
        adaptiveLimit = max(1, min(adaptiveLimit, config.concurrency))
        metrics.adaptiveLimit = adaptiveLimit
    }

    // MARK: - 提交

    func submit(lane: Lane, system: String, user: String, id: String = UUID().uuidString) async -> Result<String, Error> {
        if Task.isCancelled { return .failure(LLMError.cancelled) }
        if let until = circuitUntil, Date() < until {
            return .failure(LLMError.circuitOpen)
        }
        let jobId = UUID().uuidString
        return await withTaskCancellationHandler {
            await withCheckedContinuation { (cont: CheckedContinuation<Result<String, Error>, Never>) in
                // 取消可能先于注册到达（onCancel 与 begin 谁先跑不确定）
                if cancelledIds.remove(jobId) != nil {
                    cont.resume(returning: .failure(LLMError.cancelled))
                    return
                }
                pending.append((Job(id: jobId, lane: lane, system: system, user: user), cont))
                metrics.queued = pending.count
                pump()
                // 看门狗：排队超时则失败，避免调用方永久等待
                Task { [weak self] in
                    try? await Task.sleep(nanoseconds: 120_000_000_000)
                    await self?.watchdog(jobId)
                }
            }
        } onCancel: {
            Task { await self.cancelJob(jobId) }
        }
    }

    private func watchdog(_ jobId: String) {
        guard let i = pending.firstIndex(where: { $0.job.id == jobId }) else { return }
        let item = pending.remove(at: i)
        metrics.queued = pending.count
        metrics.failed += 1
        item.cont.resume(returning: .failure(LLMError.queueTimeout))
    }

    /// 取消单个作业：排队中直接失败；在飞则中断请求（结果由 finish 统一收尾）
    private func cancelJob(_ jobId: String) {
        if let i = pending.firstIndex(where: { $0.job.id == jobId }) {
            let item = pending.remove(at: i)
            metrics.queued = pending.count
            item.cont.resume(returning: .failure(LLMError.cancelled))
            return
        }
        if let t = activeTasks.removeValue(forKey: jobId) {
            t.cancel()
            return
        }
        cancelledIds.insert(jobId)
    }

    /// 停止：清空排队 + 中断所有在飞请求，并把自适应/熔断状态复位
    func cancelAll() {
        let waiting = pending
        pending.removeAll()
        metrics.queued = 0
        for item in waiting {
            item.cont.resume(returning: .failure(LLMError.cancelled))
        }

        let running = activeTasks
        activeTasks.removeAll()
        for (_, t) in running { t.cancel() }
        cancelledIds.removeAll()

        consecutiveFailures = 0
        successStreak = 0
        circuitUntil = nil
        refillScheduled = false
        tokens = max(1, config.rps * 2)
        lastRefill = Date()
        metrics.active = active
        metrics.adaptiveLimit = adaptiveLimit
    }

    func snapshot() -> Metrics {
        var m = metrics
        m.active = active
        m.queued = pending.count
        m.adaptiveLimit = adaptiveLimit
        return m
    }

    // MARK: - 调度

    /// batch 通道最多用 limit-1 个槽，给 live 留一个位
    private func effectiveLimit(for lane: Lane) -> Int {
        guard config.reserveLiveSlot, adaptiveLimit > 1 else { return adaptiveLimit }
        return lane == .batch ? adaptiveLimit - 1 : adaptiveLimit
    }

    private func pickNext() -> Int? {
        guard !pending.isEmpty else { return nil }
        var bestIdx = 0
        var bestPriority = Int.max
        for (i, p) in pending.enumerated() where p.job.lane.rawValue < bestPriority {
            bestPriority = p.job.lane.rawValue
            bestIdx = i
        }
        return bestIdx
    }

    private func pump() {
        while let idx = pickNext() {
            let lane = pending[idx].job.lane
            guard active < effectiveLimit(for: lane) else { break }
            guard takeToken() else { scheduleRefill(); break }
            let item = pending.remove(at: idx)
            active += 1
            metrics.active = active
            metrics.queued = pending.count

            let cfg = config
            let jobId = item.job.id
            let task = Task { [weak self] in
                guard let self else { return }
                let started = Date()
                let result = await self.execute(item.job, config: cfg)
                let ms = Int(Date().timeIntervalSince(started) * 1000)
                await self.finish(item, result: result, latencyMs: ms)
            }
            activeTasks[jobId] = task
        }
    }

    private func finish(_ item: (job: Job, cont: CheckedContinuation<Result<String, Error>, Never>),
                        result: Result<String, Error>, latencyMs: Int) {
        active = max(0, active - 1)
        activeTasks[item.job.id] = nil

        var wasCancelled = false
        if case .failure(let e) = result, let le = e as? LLMError, case .cancelled = le {
            wasCancelled = true
        }

        switch result {
        case .success:
            successStreak += 1
            consecutiveFailures = 0
            metrics.done += 1
            if config.adaptive, successStreak >= 10 {
                successStreak = 0
                adaptiveLimit = min(config.concurrency, adaptiveLimit + 1)
                metrics.adaptiveLimit = adaptiveLimit
            }
        case .failure(let e):
            // 主动取消不算失败：不计指标、不降并发、不触发熔断
            guard !wasCancelled else { break }
            metrics.failed += 1
            // 并发降档与连续失败计数已在 execute 里按「每请求一次」记过，这里不重复
            if (e as? LLMError)?.fatal == true {
                circuitUntil = Date().addingTimeInterval(60)
            }
        }

        // 平均延迟（滑动）
        metrics.avgLatencyMs = metrics.avgLatencyMs == 0
            ? latencyMs
            : (metrics.avgLatencyMs * 4 + latencyMs) / 5
        metrics.active = active
        metrics.queued = pending.count

        item.cont.resume(returning: result)
        pump()
    }

    // MARK: - 执行（含重试与退避）

    private func execute(_ job: Job, config: LLMConfig) async -> Result<String, Error> {
        var attempt = 0
        let maxAttempts = max(1, config.retries + 1)
        var accounted = false          // 本请求是否已降过并发

        while true {
            if Task.isCancelled { return .failure(LLMError.cancelled) }
            do {
                let text = try await transport(job.system, job.user, config)
                // 请求途中被取消：结果直接作废，不能算"成功"（否则停止后仍会推送）
                if Task.isCancelled { return .failure(LLMError.cancelled) }
                return .success(text)
            } catch {
                if Task.isCancelled { return .failure(LLMError.cancelled) }
                let llmErr = error as? LLMError
                if llmErr?.fatal == true { return .failure(error) }
                if llmErr?.retryable != true { return .failure(error) }

                // AIMD 每请求只降一档：重试 3 次也只会把并发 4→2，不会 4→1
                if !accounted {
                    accounted = true
                    noteJobFailure(error)
                } else if case .http(429, _)? = llmErr {
                    metrics.rateLimited += 1
                }

                attempt += 1
                if attempt >= maxAttempts { return .failure(error) }

                // 指数退避 + 抖动
                let base = 0.5 * pow(2.0, Double(attempt - 1))
                let jitter = Double.random(in: 0...0.25)
                let delayMs = Int((base + jitter) * 1000)
                try? await Task.sleep(nanoseconds: UInt64(delayMs) * 1_000_000)
            }
        }
    }

    /// 单个请求的首次失败：记一次失败 + 降一档并发（后续重试不再叠加）
    private func noteJobFailure(_ error: Error) {
        if case .http(429, _)? = error as? LLMError { metrics.rateLimited += 1 }
        consecutiveFailures += 1
        if config.adaptive {
            adaptiveLimit = max(1, Int(Double(adaptiveLimit) * 0.7))
            metrics.adaptiveLimit = adaptiveLimit
        }
        if consecutiveFailures >= 5 {
            circuitUntil = Date().addingTimeInterval(30)
            consecutiveFailures = 0
        }
    }

    // MARK: - 令牌桶

    private func takeToken() -> Bool {
        refill()
        guard tokens >= 1 else { return false }
        tokens -= 1
        return true
    }

    private func refill() {
        let now = Date()
        let elapsed = now.timeIntervalSince(lastRefill)
        if elapsed > 0 {
            tokens = min(max(1, config.rps * 2), tokens + elapsed * config.rps)
            lastRefill = now
        }
    }

    private func scheduleRefill() {
        guard !refillScheduled else { return }
        refillScheduled = true
        Task {
            try? await Task.sleep(nanoseconds: 120_000_000)
            await self.onRefill()
        }
    }

    private func onRefill() {
        refillScheduled = false
        pump()
    }
}
