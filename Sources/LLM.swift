import Foundation

// MARK: - 鉴权方式

enum AuthStyle: String, Codable, CaseIterable {
    case bearer, header, query, none
    var label: String {
        switch self {
        case .bearer: return "Bearer"
        case .header: return "自定义头"
        case .query: return "URL 参数"
        case .none: return "无需鉴权"  // AuthStyle.none
        }
    }
}

// MARK: - 配置（全部可改）

struct LLMConfig: Sendable {
    var baseURL: String = "https://api.deepseek.com/v1"
    var path: String = "/chat/completions"
    var apiKey: String = ""
    var authStyle: AuthStyle = .bearer
    var authHeaderName: String = "x-api-key"
    var extraHeaders: [String: String] = [:]
    var model: String = "deepseek-chat"
    var temperature: Double = 0
    var maxTokens: Int = 2048
    var responseFormatJSON: Bool = true
    var responsePath: String = "choices[0].message.content"
    var timeoutMs: Int = 60000
    var retries: Int = 2

    // 并发控制
    var concurrency: Int = 4
    var rps: Double = 3
    var tpm: Int = 120_000
    var adaptive: Bool = true
    var reserveLiveSlot: Bool = true
    var batchSize: Int = 20
    var samples: Int = 1

    var ready: Bool {
        guard !baseURL.isEmpty, !model.isEmpty else { return false }
        return authStyle == .none || !apiKey.isEmpty
    }

    @MainActor static func fromSettings() -> LLMConfig {
        let s = Settings.shared
        var c = LLMConfig()
        c.baseURL = s.llmBaseURL
        c.apiKey = s.llmAPIKey
        c.model = s.llmModel
        c.concurrency = max(1, s.llmConcurrency)
        c.temperature = s.llmTemperature
        c.samples = max(1, s.llmSamples)
        c.rps = s.llmRPS
        c.adaptive = s.llmAdaptive
        c.reserveLiveSlot = s.llmReserveSlot
        c.path = s.llmPath.isEmpty ? "/chat/completions" : s.llmPath
        c.authStyle = s.llmAuthStyle
        c.responsePath = s.llmResponsePath.isEmpty ? "choices[0].message.content" : s.llmResponsePath
        c.extraHeaders = s.llmHeaders
        return c
    }

    var url: URL? {
        var s = baseURL
        if s.hasSuffix("/") { s.removeLast() }
        var p = path
        if !p.hasPrefix("/") { p = "/" + p }
        return URL(string: s + p)
    }
}

// MARK: - 错误

enum LLMError: LocalizedError {
    case notConfigured
    case badURL
    case http(Int, String)
    case emptyResponse
    case parse(String)
    case circuitOpen
    case queueTimeout
    case cancelled

    var errorDescription: String? {
        switch self {
        case .notConfigured: return "LLM 未配置（缺 API Key / Base URL）"
        case .badURL: return "LLM 地址无效"
        case .http(let code, let body): return "HTTP \(code)：\(body.prefix(120))"
        case .emptyResponse: return "模型返回为空"
        case .parse(let m): return "解析失败：\(m)"
        case .circuitOpen: return "熔断中（连续失败过多）"
        case .queueTimeout: return "排队超时（120s 未能执行）"
        case .cancelled: return "已取消"
        }
    }

    var retryable: Bool {
        switch self {
        case .http(let code, _): return code == 429 || (500...599).contains(code)
        case .emptyResponse: return true
        default: return false
        }
    }

    var fatal: Bool {
        switch self {
        case .http(let code, _): return code == 401 || code == 403 || code == 400 || code == 404
        case .notConfigured, .badURL: return true
        default: return false
        }
    }
}

// MARK: - 客户端

final class LLMClient: @unchecked Sendable {
    private let session: URLSession

    init() {
        let cfg = URLSessionConfiguration.ephemeral
        cfg.timeoutIntervalForRequest = 90
        cfg.waitsForConnectivity = false
        session = URLSession(configuration: cfg)
    }

    private func applyAuth(_ req: inout URLRequest, config: LLMConfig) {
        switch config.authStyle {
        case .bearer:
            req.setValue("Bearer \(config.apiKey)", forHTTPHeaderField: "Authorization")
        case .header:
            req.setValue(config.apiKey, forHTTPHeaderField: config.authHeaderName)
        case .query:
            if let u = req.url, var comps = URLComponents(url: u, resolvingAgainstBaseURL: false) {
                comps.queryItems = (comps.queryItems ?? []) + [URLQueryItem(name: "key", value: config.apiKey)]
                if let nu = comps.url { req.url = nu }
            }
        case .none:
            break
        }
        for (k, v) in config.extraHeaders {
            req.setValue(v, forHTTPHeaderField: k)
        }
    }

    /// GET {base}/models —— 用于「拉取模型列表」，失败不致命
    func listModels(config: LLMConfig) async throws -> [String] {
        let base = config.baseURL.hasSuffix("/") ? String(config.baseURL.dropLast()) : config.baseURL
        guard let url = URL(string: base + "/models") else { throw LLMError.badURL }
        var req = URLRequest(url: url)
        req.timeoutInterval = 12
        applyAuth(&req, config: config)

        let (data, resp) = try await session.data(for: req)
        let code = (resp as? HTTPURLResponse)?.statusCode ?? 0
        guard (200...299).contains(code) else {
            throw LLMError.http(code, String(data: data, encoding: .utf8) ?? "")
        }
        guard let obj = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let arr = obj["data"] as? [[String: Any]] else {
            throw LLMError.parse("返回里没有 data 数组")
        }
        return arr.compactMap { $0["id"] as? String }.sorted()
    }

    func complete(system: String, user: String, config: LLMConfig) async throws -> String {
        guard config.ready else { throw LLMError.notConfigured }
        guard let url = config.url else { throw LLMError.badURL }

        var req = URLRequest(url: url)
        req.httpMethod = "POST"
        req.timeoutInterval = Double(config.timeoutMs) / 1000
        req.setValue("application/json", forHTTPHeaderField: "Content-Type")

        applyAuth(&req, config: config)

        var body: [String: Any] = [
            "model": config.model,
            "messages": [
                ["role": "system", "content": system],
                ["role": "user", "content": user],
            ],
            "temperature": config.temperature,
            "max_tokens": config.maxTokens,
            "stream": false,
        ]
        if config.responseFormatJSON {
            body["response_format"] = ["type": "json_object"]
        }
        req.httpBody = try JSONSerialization.data(withJSONObject: body)

        let (data, resp) = try await session.data(for: req)
        let code = (resp as? HTTPURLResponse)?.statusCode ?? 0
        let text = String(data: data, encoding: .utf8) ?? ""

        guard (200...299).contains(code) else {
            throw LLMError.http(code, text)
        }

        let json = try? JSONSerialization.jsonObject(with: data)
        let content = Self.extract(path: config.responsePath, from: json) ?? text
        guard !content.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
            throw LLMError.emptyResponse
        }
        return content
    }

    /// 支持 "choices[0].message.content" / "data.result.text" 这类路径
    static func extract(path: String, from json: Any?) -> String? {
        guard let json else { return nil }
        var cur: Any? = json
        for rawPart in path.split(separator: ".") {
            var part = String(rawPart)
            var indices: [Int] = []
            while let lb = part.firstIndex(of: "["), let rb = part.firstIndex(of: "]") {
                if let i = Int(part[part.index(after: lb)..<rb]) { indices.append(i) }
                part = String(part[part.startIndex..<lb])
            }
            if !part.isEmpty {
                if let idx = Int(part), let arr = cur as? [Any] {
                    // 支持 "choices.0.message.content" 这种点号下标
                    guard idx < arr.count else { return nil }
                    cur = arr[idx]
                } else if let dict = cur as? [String: Any], let next = dict[part] {
                    cur = next
                } else {
                    return nil
                }
            }
            for i in indices {
                guard let arr = cur as? [Any], i < arr.count else { return nil }
                cur = arr[i]
            }
        }
        if let s = cur as? String { return s }
        if let v = cur { return "\(v)" }
        return nil
    }
}

// MARK: - 提示词

enum Prompt {
    static let systemTemplate = """
    你是考试作答助手。只输出一个 JSON 对象，不要解释，不要 markdown 代码块。
    格式：{"answers":["选项原文或判断结论"],"confidence":"high|medium|low","reason":"一句话"}
    规则：
    1. answers 必须逐字取自给定选项，不得改写、不得自创
    2. 多选题输出多个；单选题输出一个；判断题输出 "对" 或 "错"
    3. 无法确定时 confidence 填 low
    """

    static func user(for q: PaperQuestion) -> String {
        let opts = q.options.map { "\($0.key). \($0.text)" }.joined(separator: "\n")
        if q.type.contains("判断") {
            return "题型：判断题\n题干：\(q.stem)\n请判断该说法是否正确，答案写 \"对\" 或 \"错\"。"
        }
        return "题型：\(q.type)\n题干：\(q.stem)\n选项（屏幕上显示的顺序，仅作参考，answers 请填选项原文）：\n\(opts)"
    }

    static func user(for q: ScreenQuestion) -> String {
        let opts = q.options.map { "\($0.key). \($0.text)" }.joined(separator: "\n")
        if q.type.contains("判断") {
            return "题型：判断题\n题干：\(q.stem)\n请判断该说法是否正确，答案写 \"对\" 或 \"错\"。"
        }
        return "题型：\(q.type)\n题干：\(q.stem)\n选项：\n\(opts)"
    }
}

// MARK: - 结果解析（四道关）

enum AnswerParser {
    struct Parsed {
        var answers: [String]
        var confidence: Confidence
        var reason: String
        /// true 表示 answers 里是 A/B/C 字母，需要按题目的选项表还原成原文
        var letterForm: Bool = false
    }

    static func parse(_ raw: String) -> Parsed? {
        // 1) JSON
        if let data = extractJSON(raw)?.data(using: .utf8),
           let obj = try? JSONSerialization.jsonObject(with: data) as? [String: Any] {
            var answers: [String] = []
            if let arr = obj["answers"] as? [String] { answers = arr }
            else if let arr = obj["answers"] as? [Any] { answers = arr.compactMap { $0 as? String } }
            else if let s = obj["answer"] as? String { answers = [s] }
            let conf = parseConfidence(obj["confidence"] as? String)
            let reason = (obj["reason"] as? String) ?? ""
            if !answers.isEmpty {
                return Parsed(answers: answers.map { $0.trimmingCharacters(in: .whitespaces) },
                              confidence: conf, reason: reason)
            }
        }
        // 2) 正则兜底：答案：C / answer: B
        if let m = raw.firstMatch(pattern: "(?:答案|answer)[\\s:：是为]*([A-H](?:[、,，\\s]*[A-H])*)") {
            let letters = m.uppercased().filter { $0.isLetter }
            if !letters.isEmpty {
                return Parsed(answers: letters.map(String.init), confidence: .low,
                              reason: "正则回退", letterForm: true)
            }
        }
        // 3) 直接判断题
        let t = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        if t == "对" || t == "错" || t == "正确" || t == "错误" {
            return Parsed(answers: [t], confidence: .medium, reason: "纯文本判定")
        }
        return nil
    }

    static func extractJSON(_ s: String) -> String? {
        guard let start = s.firstIndex(of: "{") else { return nil }
        var depth = 0
        var idx = start
        while idx < s.endIndex {
            let ch = s[idx]
            if ch == "{" { depth += 1 }
            if ch == "}" {
                depth -= 1
                if depth == 0 { return String(s[start...idx]) }
            }
            idx = s.index(after: idx)
        }
        return nil
    }

    static func parseConfidence(_ s: String?) -> Confidence {
        switch (s ?? "").lowercased() {
        case "high", "高": return .high
        case "medium", "中": return .medium
        case "low", "低": return .low
        default: return .medium
        }
    }

    /// 字母 → 选项原文（按服务端下发的选项顺序，正是喂给模型的那份顺序）
    static func resolveLetters(_ letters: [String], options: [PaperOption]) -> [String] {
        letters.compactMap { L in
            options.first { $0.key.caseInsensitiveCompare(L) == .orderedSame }?.text
        }
    }

    /// 屏幕题的字母还原（live 通道用）
    static func resolveLetters(_ letters: [String], options: [ScreenOption]) -> [String] {
        letters.compactMap { L in
            options.first { $0.key.caseInsensitiveCompare(L) == .orderedSame }?.text
        }
    }

    /// 第四关：答案文本必须能落到选项上，否则降置信
    static func validate(_ p: Parsed, against options: [PaperOption]) -> Parsed {
        guard !options.isEmpty else { return p }
        var fixed = p
        var matched = 0
        for a in p.answers {
            let norm = Parser.norm(a)
            if options.contains(where: { Parser.norm($0.text) == norm }) { matched += 1; continue }
            if options.contains(where: { Parser.norm($0.text).contains(norm) || norm.contains(Parser.norm($0.text)) }) {
                matched += 1; continue
            }
        }
        if matched < p.answers.count {
            fixed.confidence = .low
            fixed.reason = (p.reason.isEmpty ? "" : p.reason + "；") + "答案与选项不完全一致"
        }
        return fixed
    }
}

// MARK: - 小工具

extension String {
    func firstMatch(pattern: String) -> String? {
        guard let re = try? NSRegularExpression(pattern: pattern) else { return nil }
        guard let m = re.firstMatch(in: self, range: NSRange(startIndex..., in: self)) else { return nil }
        guard let r = Range(m.range(at: 1), in: self) else { return nil }
        return String(self[r])
    }
}
