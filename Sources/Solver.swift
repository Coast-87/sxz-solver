import Foundation

/// 解题：把题目交给队列，产出 AnswerRecord（答案按选项原文）
final class Solver: @unchecked Sendable {
    private let queue: LLMQueue

    init(config: LLMConfig) {
        queue = LLMQueue(config: config)
    }

    func update(config: LLMConfig) async {
        await queue.update(config: config)
    }

    /// 停止：清空队列并中断所有在飞请求
    func cancel() async {
        await queue.cancelAll()
    }

    func metrics() async -> LLMQueue.Metrics {
        await queue.snapshot()
    }

    // MARK: - 单题

    func solve(question: PaperQuestion, config: LLMConfig) async -> Result<AnswerRecord, Error> {
        let samples = max(1, config.samples)
        var ballots: [[String]] = []
        var lastError: Error?

        for _ in 0..<samples {
            if Task.isCancelled { lastError = LLMError.cancelled; break }
            let r = await queue.submit(
                lane: .batch,
                system: Prompt.systemTemplate,
                user: Prompt.user(for: question),
                id: question.no
            )
            switch r {
            case .success(let text):
                if let parsed = AnswerParser.parse(text) {
                    // 字母形态 → 还原成选项原文（否则后续对齐必错）
                    let resolved = parsed.letterForm
                        ? AnswerParser.resolveLetters(parsed.answers, options: question.options)
                        : parsed.answers
                    guard !resolved.isEmpty else {
                        lastError = LLMError.parse("字母无法映射到选项")
                        continue
                    }
                    ballots.append(resolved)
                    if samples == 1 {
                        let fixed = AnswerParser.validate(
                            .init(answers: resolved, confidence: parsed.confidence, reason: parsed.reason),
                            against: question.options
                        )
                        return .success(AnswerRecord(no: question.no, answers: fixed.answers,
                                                     confidence: fixed.confidence, reason: fixed.reason,
                                                     stem: String(question.stem.prefix(80))))
                    }
                } else {
                    lastError = LLMError.parse(String(text.prefix(80)))
                }
            case .failure(let e):
                lastError = e
                if (e as? LLMError)?.fatal == true { return .failure(e) }
            }
        }

        guard !ballots.isEmpty else {
            return .failure(lastError ?? LLMError.parse("无有效样本"))
        }
        // 多数投票
        let winner = majority(ballots)
        let conf: Confidence = ballots.count > 1 && ballots.allSatisfy { Set($0) == Set(winner) } ? .high : .medium
        let fixed = AnswerParser.validate(.init(answers: winner, confidence: conf, reason: "多采样多数票"),
                                          against: question.options)
        return .success(AnswerRecord(no: question.no, answers: fixed.answers,
                                     confidence: fixed.confidence, reason: fixed.reason,
                                     stem: String(question.stem.prefix(80))))
    }

    // MARK: - 实时单题（live 通道）

    func solveLive(question: ScreenQuestion, config: LLMConfig) async -> Result<AnswerRecord, Error> {
        let r = await queue.submit(
            lane: .live,
            system: Prompt.systemTemplate,
            user: Prompt.user(for: question),
            id: "live-\(question.no)"
        )
        switch r {
        case .success(let text):
            guard let parsed = AnswerParser.parse(text) else {
                return .failure(LLMError.parse(String(text.prefix(80))))
            }
            let resolved = parsed.letterForm
                ? AnswerParser.resolveLetters(parsed.answers, options: question.options)
                : parsed.answers
            guard !resolved.isEmpty else {
                return .failure(LLMError.parse("字母无法映射到选项"))
            }
            return .success(AnswerRecord(no: question.no, answers: resolved,
                                         confidence: parsed.confidence, reason: parsed.reason,
                                         stem: String(question.stem.prefix(80))))
        case .failure(let e):
            return .failure(e)
        }
    }

    // MARK: - 整卷

    /// 逐题并发解题；每题完成即回调，便于界面实时更新。
    /// `cached` 与返回值的键都是 `PaperQuestion.contentKey`（题干+选项），不是题号。
    func solveAll(
        paper: [PaperQuestion],
        config: LLMConfig,
        cached: [String: AnswerRecord],
        onEach: @escaping @Sendable (PaperQuestion, String, AnswerRecord?) -> Void
    ) async -> (answers: [String: AnswerRecord], failed: [String]) {
        await queue.update(config: config)

        var result = cached
        var failed: [String] = []
        let todo = paper.filter { cached[$0.contentKey] == nil }

        // 已缓存的先回调一次，界面立刻有内容
        for q in paper where cached[q.contentKey] != nil {
            onEach(q, q.contentKey, cached[q.contentKey])
        }

        await withTaskGroup(of: (PaperQuestion, String, AnswerRecord?).self) { group in
            for q in todo {
                let key = q.contentKey
                group.addTask { [weak self] in
                    guard let self else { return (q, key, nil) }
                    if Task.isCancelled { return (q, key, nil) }
                    let r = await self.solve(question: q, config: config)
                    switch r {
                    case .success(let rec): return (q, key, rec)
                    case .failure: return (q, key, nil)
                    }
                }
            }
            for await (q, key, rec) in group {
                if let rec {
                    result[key] = rec
                } else {
                    failed.append(q.no)
                }
                onEach(q, key, rec)
            }
        }

        return (result, failed.sorted())
    }

    private func majority(_ ballots: [[String]]) -> [String] {
        // 用不可见分隔符，避免选项文本自带逗号时被错误拆分
        let sep = "\u{001F}"
        var counter: [String: (ballot: [String], count: Int)] = [:]
        for b in ballots {
            let canon = Set(b).sorted()
            let key = canon.joined(separator: sep)
            if var e = counter[key] { e.count += 1; counter[key] = e }
            else { counter[key] = (canon, 1) }
        }
        return counter.max { $0.value.count < $1.value.count }?.value.ballot ?? []
    }
}
