import Foundation

// MARK: - 卷面（来自 startExam 接口）

struct PaperOption: Codable, Hashable {
    var key: String        // 接口顺序的字母，屏幕上会被打乱
    var text: String
    var isRight: Bool = false

    enum CodingKeys: String, CodingKey { case key, text, isRight }

    init(key: String, text: String, isRight: Bool = false) {
        self.key = key; self.text = text; self.isRight = isRight
    }

    /// isRight 可缺省：外部导入的卷子常常没有这个字段
    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        key = try c.decodeIfPresent(String.self, forKey: .key) ?? ""
        text = try c.decodeIfPresent(String.self, forKey: .text) ?? ""
        isRight = try c.decodeIfPresent(Bool.self, forKey: .isRight) ?? false
    }
}

struct PaperQuestion: Codable, Identifiable, Hashable {
    var id: String { no }
    var no: String
    var type: String
    var score: String
    var stem: String
    var options: [PaperOption]
    var answer: String = ""
    var analysis: String = ""

    enum CodingKeys: String, CodingKey { case no, type, score, stem, options, answer, analysis }

    init(no: String, type: String, score: String, stem: String,
         options: [PaperOption], answer: String = "", analysis: String = "") {
        self.no = no; self.type = type; self.score = score; self.stem = stem
        self.options = options; self.answer = answer; self.analysis = analysis
    }

    /// 兼容 score 为数字（外部导入的卷子）与字符串（内部归一化）两种形态
    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        no = try c.decode(String.self, forKey: .no)
        type = try c.decodeIfPresent(String.self, forKey: .type) ?? ""
        stem = try c.decode(String.self, forKey: .stem)
        options = try c.decodeIfPresent([PaperOption].self, forKey: .options) ?? []
        answer = try c.decodeIfPresent(String.self, forKey: .answer) ?? ""
        analysis = try c.decodeIfPresent(String.self, forKey: .analysis) ?? ""
        if let s = try? c.decode(String.self, forKey: .score) {
            score = s
        } else if let i = try? c.decode(Int.self, forKey: .score) {
            score = String(i)
        } else if let d = try? c.decode(Double.self, forKey: .score) {
            score = d == d.rounded() ? String(Int(d)) : String(d)
        } else {
            score = ""
        }
    }
}

// MARK: - 屏幕上的题（选项按真实显示顺序）

struct ScreenOption: Codable, Hashable {
    var key: String
    var text: String
}

struct ScreenQuestion: Codable, Hashable {
    var no: String
    var type: String
    var stem: String
    var options: [ScreenOption]
}

// MARK: - 答案（按选项文本，与字母无关）

enum Confidence: String, Codable {
    case high, medium, low
    var label: String {
        switch self {
        case .high: return "高"
        case .medium: return "中"
        case .low: return "低"
        }
    }
}

struct AnswerRecord: Codable, Hashable {
    var no: String
    var answers: [String]   // 选项文本；判断题用 "对"/"错"
    var confidence: Confidence
    var reason: String = ""
    /// 题干摘要 —— 只为人工打开 answers.json 时能对上题，不参与对齐
    var stem: String = ""

    enum CodingKeys: String, CodingKey { case no, answers, confidence, reason, stem }

    init(no: String, answers: [String], confidence: Confidence, reason: String = "", stem: String = "") {
        self.no = no; self.answers = answers; self.confidence = confidence
        self.reason = reason; self.stem = stem
    }

    /// 老版本的 answers.json 没有 stem 字段，不能让整份加载失败
    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        no = (try? c.decode(String.self, forKey: .no)) ?? ""
        answers = (try? c.decode([String].self, forKey: .answers)) ?? []
        confidence = (try? c.decode(Confidence.self, forKey: .confidence)) ?? .low
        reason = (try? c.decode(String.self, forKey: .reason)) ?? ""
        stem = (try? c.decode(String.self, forKey: .stem)) ?? ""
    }
}

// MARK: - 答案缓存键（内容而非题号）

extension PaperQuestion {
    /// 题干 + 选项集合的内容哈希：与题号、选项顺序无关。
    /// 换卷后题号会被复用，按题号缓存会把旧答案错配到新题上。
    var contentKey: String { Parser.contentKey(stem: stem, options: options.map(\.text)) }
}

extension ScreenQuestion {
    var contentKey: String { Parser.contentKey(stem: stem, options: options.map(\.text)) }
}

// MARK: - 推送建议

struct Advice {
    var question: ScreenQuestion
    var picks: [ScreenOption]
    var confidence: Confidence
    var missing: Int
    var reason: String
    var letters: String { picks.map(\.key).joined() }
    var isJudge: Bool { question.type.contains("判断") }
}

// MARK: - 运行日志

struct LogLine: Identifiable {
    enum Level { case info, warn, error, ok }
    let id = UUID()
    let time: Date
    let level: Level
    let text: String
}

// MARK: - 引擎状态

enum EngineState: Equatable {
    case idle
    case waitingPage
    case running
    case stopped
    case failed(String)
    var label: String {
        switch self {
        case .idle: return "未启动"
        case .waitingPage: return "等待答题页…"
        case .running: return "监听中"
        case .stopped: return "已停止"
        case .failed(let m): return "错误：\(m)"
        }
    }
}
