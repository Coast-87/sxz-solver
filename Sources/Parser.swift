import Foundation

/// 题面解析 / 整卷规范化 / 选项对齐
/// 核心事实：服务端下发的选项顺序与屏幕上显示的顺序逐题随机不同，答案必须按文本匹配回推字母。
enum Parser {

    // MARK: - 屏幕当前题

    /// 从答题页取整页文本（innerText 是唯一能稳定看到题目的通道）
    /// 上限 200000：客户端 1.26.1110.0 起答题页会保留已访问题目的文字（逐题累积约 600–700 字符），
    /// 20000 会在约第 30 题后被截断，当前题落在截断线之外 → 解析到的「最后一个进度行」停在旧题 → 静默停推。
    /// 60 题累计约 5 万字符，200000 留足余量，仅防失控页面。取「最后一个进度行」的解析逻辑保持不变
    /// （不能改成最大题号：答题卡往回跳题时会误判，见 2026-11-14 复盘）。
    static let extractPageTextJS = """
    (() => { try { return (document.body && document.body.innerText || '').slice(0, 200000); } catch (e) { return ''; } })()
    """

    private static let pageEnd = try! NSRegularExpression(pattern: "^(上一题|下一题|存疑|标记|交卷|收起|展开)$")
    private static let pageSkip = try! NSRegularExpression(pattern: "^(尝试键盘方向键|是否自动跳到下一题|已答|未答|存疑\\s*\\d)")
    private static let progressLine = try! NSRegularExpression(pattern: "第\\s*\\d+\\s*/\\s*\\d+\\s*题")
    private static let markerOnly = try! NSRegularExpression(pattern: "^([A-H])[.、．)）:：]$")
    private static let optionLine = try! NSRegularExpression(pattern: "^([A-H])[.、．)）:：]\\s*(.*)$")
    private static let noLine = try! NSRegularExpression(pattern: "^\\s*(?:第\\s*)?(\\d{1,3})\\s*[.、．)）:：]?\\s*$")

    /// 解析答题页文本中的当前题
    static func parseScreenQuestion(_ text: String) -> ScreenQuestion? {
        let raw = text.components(separatedBy: "\n").map { $0.trimmingCharacters(in: .whitespaces) }

        // 1. 最后一个「第N/M题」进度行定位题目区
        var start = -1
        for (i, line) in raw.enumerated() where matches(progressLine, line) { start = i }
        guard start >= 0 else { return nil }

        // 2. 取到尾部按钮为止，跳过提示/统计行
        var seg: [String] = []
        for i in (start + 1)..<raw.count {
            let line = raw[i]
            if matches(pageEnd, line) { break }
            if matches(pageSkip, line) { continue }
            seg.append(line)
        }

        // 3. 合并「A.」独占行 + 下一行正文
        var lines: [String] = []
        var i = 0
        while i < seg.count {
            let line = seg[i]
            if line.isEmpty { i += 1; continue }
            if let g = firstGroup(markerOnly, line) {
                var j = i + 1
                while j < seg.count && seg[j].isEmpty { j += 1 }
                let body = j < seg.count ? seg[j] : ""
                lines.append("\(g). \(body)")
                i = j + 1
                continue
            }
            lines.append(line)
            i += 1
        }
        guard !lines.isEmpty else { return nil }

        // 4. 题号 / 题干 / 选项
        var no = ""
        var k = 0
        if let g = firstGroup(noLine, lines[0]) { no = g; k = 1 }

        var stemParts: [String] = []
        var options: [ScreenOption] = []
        for idx in k..<lines.count {
            let line = lines[idx]
            if let m = groups(optionLine, line), m.count == 2 {
                options.append(ScreenOption(key: m[0], text: m[1].trimmingCharacters(in: .whitespaces)))
            } else if options.isEmpty {
                stemParts.append(line)
            }
        }
        // 判断题：屏幕上没有「A.」标记，只有「正确 / 错误」两行纯文本
        let judgeSet: Set<String> = ["正确", "错误", "对", "错", "是", "否", "√", "×", "TRUE", "FALSE"]
        var judgeDetected = false
        if options.isEmpty {
            let judgeLines = lines.filter { judgeSet.contains($0.trimmingCharacters(in: .whitespaces).uppercased()) }
            if judgeLines.count >= 2 {
                let a = judgeLines[judgeLines.count - 2]
                let b = judgeLines[judgeLines.count - 1]
                options = [ScreenOption(key: "A", text: a), ScreenOption(key: "B", text: b)]
                stemParts = stemParts.filter { !judgeSet.contains($0.trimmingCharacters(in: .whitespaces).uppercased()) }
                judgeDetected = true
            }
        }

        var stem = stemParts.joined(separator: " ").trimmingCharacters(in: .whitespaces)
        guard !stem.isEmpty else { return nil }

        let judgeStem = stem.contains("是否正确") || stem.contains("判断") || stem.contains("说法正确") || stem.contains("是否正确")
        let type: String
        if judgeDetected || judgeStem {
            type = "判断题"
        } else if options.count >= 4 {
            type = "单选题"
        } else if options.count >= 2 {
            type = "多选题"
        } else {
            type = "问答题"
        }
        return ScreenQuestion(no: no, type: type, stem: stem, options: options)
    }

    // MARK: - 整卷（startExam 响应）

    static func findSubjectList(_ json: Any) -> [[String: Any]]? {
        guard let dict = json as? [String: Any] else { return nil }
        if let list = dict["subjectList"] as? [[String: Any]], !list.isEmpty { return list }
        if let data = dict["data"] { return findSubjectList(data) }
        return nil
    }

    static func normalizePaper(_ list: [[String: Any]]) -> [PaperQuestion] {
        var out: [PaperQuestion] = []
        for (i, s) in list.enumerated() {
            let stem = (s["subjectTitle"] as? String) ?? ""
            guard !stem.trimmingCharacters(in: .whitespaces).isEmpty else { continue }
            let typeCode = (s["subjectType"] as? Int) ?? 0
            let type: String
            switch typeCode {
            case 1: type = "判断题"
            case 2: type = "单选题"
            case 3: type = "多选题"
            case 4: type = "填空题"
            case 5: type = "问答题"
            case 6: type = "编程题"
            default: type = "未知"
            }
            var opts: [PaperOption] = []
            if let raw = s["subjectOptionVOList"] as? [[String: Any]] {
                let sorted = raw.sorted { (a, b) in
                    ((a["optionOrder"] as? Int) ?? 0) < ((b["optionOrder"] as? Int) ?? 0)
                }
                for (k, o) in sorted.enumerated() {
                    let text = (o["optionTitle"] as? String) ?? ""
                    guard !text.isEmpty else { continue }
                    let order = (o["optionOrder"] as? Int) ?? k
                    let letter = String(UnicodeScalar(UInt8(65 + max(0, min(25, order)))))
                    let isRight = (o["isRightFlag"] as? Int) == 1
                    opts.append(PaperOption(key: letter, text: text, isRight: isRight))
                }
            }
            let score: String
            if let d = s["subjectScore"] as? Double { score = d == d.rounded() ? String(Int(d)) : String(d) }
            else if let n = s["subjectScore"] as? Int { score = String(n) }
            else { score = "" }

            out.append(PaperQuestion(
                no: String((s["subjectOrder"] as? Int) ?? (i + 1)),
                type: type,
                score: score,
                stem: stem,
                options: opts,
                answer: (s["rightAnswers"] as? String) ?? "",
                analysis: (s["answerAnalysis"] as? String) ?? ""
            ))
        }
        return out
    }

    // MARK: - 文本归一化与对齐

    static func norm(_ s: String) -> String {
        let junk = CharacterSet(charactersIn: " \u{3000}，。、；：？！“”‘’（）()【】[]<>《》·—\\-.,;:?!\"'")
        return String(s.unicodeScalars.filter { !junk.contains($0) }).lowercased()
    }

    /// 题目内容键：归一化后的题干 + 选项集合（排序后拼接，与选项顺序无关）
    /// 用途：答案缓存索引。按题号缓存会在换卷时错配（题号复用、题目不同）。
    /// 判断题在屏幕上是「正确/错误」两个选项，接口里却一个选项都没有。
    /// 记键时剔除这类判断词，保证「屏幕题」与「卷面题」算出同一个键。
    private static let judgeTokens: Set<String> = [
        "正确", "错误", "对", "错", "是", "否", "√", "×", "true", "false", "yes", "no",
    ]

    static func contentKey(stem: String, options: [String]) -> String {
        let opts = Set(options.map(norm).filter { !judgeTokens.contains($0) })
            .sorted().joined(separator: "\u{001E}")
        let body = norm(stem) + "\u{001F}" + opts
        var h: UInt64 = 5381
        for b in body.utf8 { h = (h &* 33) ^ UInt64(b) }
        return "q" + String(h, radix: 16)
    }

    /// 整卷指纹：题号 + 归一化题干 + 选项集合。用于判断「是不是同一份卷」
    static func paperHash(_ paper: [PaperQuestion]) -> Int {
        var h = 5381
        for q in paper {
            let line = q.no + "|" + norm(q.stem) + "|" + q.options.map { norm($0.text) }.sorted().joined(separator: "\u{001E}")
            for b in line.utf8 { h = (h &* 33) ^ Int(b) }
        }
        return h
    }

    /// 从 JSON 文本（内存/重放通道拿到的 subjectList）解析整卷。
    /// 支持三种形态：{data:{subjectList:[…]}}、{subjectList:[…]}、直接是数组。
    static func paper(fromJSONString raw: String) -> [PaperQuestion]? {
        guard !raw.isEmpty,
              let data = raw.data(using: .utf8),
              let json = try? JSONSerialization.jsonObject(with: data) else { return nil }
        if let arr = json as? [[String: Any]] {
            let paper = normalizePaper(arr)
            return paper.isEmpty ? nil : paper
        }
        guard let list = findSubjectList(json) else { return nil }
        let paper = normalizePaper(list)
        return paper.isEmpty ? nil : paper
    }

    /// 选项集合校验：屏幕选项与卷面选项的重合度。
    /// total = 0 表示该题没有可比选项（判断题），不参与校验。
    /// 长短项一律要求「完全相同」，只有长度 ≥8 时才允许包含关系（容纳屏幕截断）。
    static func optionSetCheck(screen: [String], paper: [String]) -> (matched: Int, total: Int) {
        let s = screen.map(norm).filter { !$0.isEmpty }
        let p = paper.map(norm).filter { !$0.isEmpty }
        guard !p.isEmpty else { return (0, 0) }
        var matched = 0
        for target in p {
            let hit = s.contains { cand in
                if cand == target { return true }
                guard cand.count >= 8, target.count >= 8 else { return false }
                return cand.contains(target) || target.contains(cand)
            }
            if hit { matched += 1 }
        }
        return (matched, p.count)
    }

    /// 把答案文本映射到屏幕上对应的选项
    static func matchOption(_ answer: String, in options: [ScreenOption]) -> ScreenOption? {
        let a = norm(answer)
        guard !a.isEmpty else { return nil }

        // 1. 精确
        if let hit = options.first(where: { norm($0.text) == a }) { return hit }

        // 2. 双向包含（取匹配长度最长的）
        var best: ScreenOption?
        var bestLen = 0
        for o in options {
            let b = norm(o.text)
            guard !b.isEmpty else { continue }
            if a.contains(b) && b.count > bestLen { best = o; bestLen = b.count }
            else if b.contains(a) && a.count > bestLen { best = o; bestLen = a.count }
        }
        if let best, bestLen >= 2 { return best }

        // 3. 字符重叠率
        var bestRate = 0.0
        var fallback: ScreenOption?
        for o in options {
            let set = Set(norm(o.text))
            guard !set.isEmpty else { continue }
            let hit = a.filter { set.contains($0) }.count
            let rate = Double(hit) / Double(max(a.count, 1))
            if rate > bestRate { bestRate = rate; fallback = o }
        }
        return bestRate > 0.75 ? fallback : nil
    }

    /// 判断题：对/错 → 屏幕上的 正确/错误
    static func matchTrueFalse(_ isTrue: Bool, in options: [ScreenOption]) -> ScreenOption? {
        let pos = try! NSRegularExpression(pattern: "正确|对|是|√|true|yes", options: .caseInsensitive)
        let neg = try! NSRegularExpression(pattern: "错误|错|否|×|false|no", options: .caseInsensitive)
        let re = isTrue ? pos : neg
        if let hit = options.first(where: { matches(re, $0.text) }) { return hit }
        return options.count >= 2 ? options[isTrue ? 0 : 1] : nil
    }

    /// 组合成最终建议
    static func buildAdvice(question: ScreenQuestion, record: AnswerRecord, isJudge: Bool) -> Advice {
        var picks: [ScreenOption] = []
        var missing = 0

        if isJudge {
            let first = record.answers.first ?? "对"
            let isTrue = first.contains("对") || first.contains("正确") || first.uppercased() == "TRUE"
            if let o = matchTrueFalse(isTrue, in: question.options) { picks.append(o) }
            else { picks.append(ScreenOption(key: isTrue ? "A" : "B", text: isTrue ? "正确" : "错误")) }
        } else {
            for a in record.answers {
                if let o = matchOption(a, in: question.options) { picks.append(o) } else { missing += 1 }
            }
        }

        return Advice(question: question, picks: picks, confidence: record.confidence,
                      missing: missing, reason: record.reason)
    }

    // MARK: - 正则工具

    private static func matches(_ re: NSRegularExpression, _ s: String) -> Bool {
        re.firstMatch(in: s, range: NSRange(s.startIndex..., in: s)) != nil
    }

    private static func groups(_ re: NSRegularExpression, _ s: String) -> [String]? {
        guard let m = re.firstMatch(in: s, range: NSRange(s.startIndex..., in: s)) else { return nil }
        var out: [String] = []
        for i in 1..<m.numberOfRanges {
            if let r = Range(m.range(at: i), in: s) { out.append(String(s[r])) }
        }
        return out
    }

    private static func firstGroup(_ re: NSRegularExpression, _ s: String) -> String? {
        groups(re, s)?.first
    }
}
