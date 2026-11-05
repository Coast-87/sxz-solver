import Foundation

/// 所有设置存 UserDefaults，UI 里直接编辑
@MainActor
final class Settings: ObservableObject {
    static let shared = Settings()

    private let d = UserDefaults.standard

    @Published var cdpPort: String { didSet { d.set(cdpPort, forKey: "cdpPort") } }

    // LLM
    @Published var llmBaseURL: String { didSet { d.set(llmBaseURL, forKey: "llmBaseURL") } }
    @Published var llmAPIKey: String { didSet { d.set(llmAPIKey, forKey: "llmAPIKey") } }
    @Published var llmModel: String { didSet { d.set(llmModel, forKey: "llmModel") } }
    @Published var llmConcurrency: Int { didSet { d.set(llmConcurrency, forKey: "llmConcurrency") } }
    @Published var llmProviderId: String { didSet { d.set(llmProviderId, forKey: "llmProviderId") } }
    @Published var llmPath: String { didSet { d.set(llmPath, forKey: "llmPath") } }
    @Published var llmAuthStyle: AuthStyle { didSet { d.set(llmAuthStyle.rawValue, forKey: "llmAuthStyle") } }
    @Published var llmResponsePath: String { didSet { d.set(llmResponsePath, forKey: "llmResponsePath") } }
    @Published var llmTemperature: Double { didSet { d.set(llmTemperature, forKey: "llmTemperature") } }
    @Published var llmSamples: Int { didSet { d.set(llmSamples, forKey: "llmSamples") } }
    @Published var llmRPS: Double { didSet { d.set(llmRPS, forKey: "llmRPS") } }
    @Published var llmAdaptive: Bool { didSet { d.set(llmAdaptive, forKey: "llmAdaptive") } }
    @Published var llmHeadersText: String { didSet { d.set(llmHeadersText, forKey: "llmHeadersText") } }
    @Published var llmAutoLive: Bool { didSet { d.set(llmAutoLive, forKey: "llmAutoLive") } }
    /// 为实时题预留 1 个并发槽（默认关：设 4 就是 4 道题同时解）
    @Published var llmReserveSlot: Bool { didSet { d.set(llmReserveSlot, forKey: "llmReserveSlot") } }

    // Bark
    @Published var barkKey: String { didSet { d.set(barkKey, forKey: "barkKey") } }
    @Published var barkServer: String { didSet { d.set(barkServer, forKey: "barkServer") } }
    @Published var barkMini: Bool { didSet { d.set(barkMini, forKey: "barkMini") } }
    @Published var barkSound: Bool { didSet { d.set(barkSound, forKey: "barkSound") } }
    @Published var barkGroup: String { didSet { d.set(barkGroup, forKey: "barkGroup") } }
    @Published var barkSoundName: String { didSet { d.set(barkSoundName, forKey: "barkSoundName") } }
    @Published var barkLevel: String { didSet { d.set(barkLevel, forKey: "barkLevel") } }
    /// 系统事件（连接/抓卷/解题/风险）也推到手机：all 全部 / key 仅重要 / off 关闭
    @Published var barkSystemLevel: String { didSet { d.set(barkSystemLevel, forKey: "barkSystemLevel") } }
    @Published var barkSystemGroup: String { didSet { d.set(barkSystemGroup, forKey: "barkSystemGroup") } }

    // 行为
    @Published var useLLMFirst: Bool { didSet { d.set(useLLMFirst, forKey: "useLLMFirst") } }
    /// 抓取考试接口的真实请求（URL/头/Cookie/请求体/响应前段），写入 api-trace-*.jsonl，用于修重放通道
    @Published var apiTrace: Bool { didSet { d.set(apiTrace, forKey: "apiTrace") } }
    /// L3 重放兜底（默认关：考试中服务端拒绝 answerDetails，实测无效）
    @Published var replayFallback: Bool { didSet { d.set(replayFallback, forKey: "replayFallback") } }

    private init() {
        cdpPort = d.string(forKey: "cdpPort") ?? "9222"
        llmBaseURL = d.string(forKey: "llmBaseURL") ?? "https://api.deepseek.com/v1"
        llmAPIKey = d.string(forKey: "llmAPIKey") ?? ""
        llmModel = d.string(forKey: "llmModel") ?? "deepseek-chat"
        let c = d.integer(forKey: "llmConcurrency")
        llmConcurrency = c == 0 ? 4 : c
        llmProviderId = d.string(forKey: "llmProviderId") ?? "deepseek"
        llmPath = d.string(forKey: "llmPath") ?? "/chat/completions"
        llmAuthStyle = AuthStyle(rawValue: d.string(forKey: "llmAuthStyle") ?? "") ?? .bearer
        llmResponsePath = d.string(forKey: "llmResponsePath") ?? "choices[0].message.content"
        let t = d.object(forKey: "llmTemperature") as? Double
        llmTemperature = t ?? 0
        let sp = d.integer(forKey: "llmSamples")
        llmSamples = sp == 0 ? 1 : sp
        let rps = d.object(forKey: "llmRPS") as? Double
        llmRPS = rps ?? 3
        llmAdaptive = d.object(forKey: "llmAdaptive") as? Bool ?? true
        llmHeadersText = d.string(forKey: "llmHeadersText") ?? ""
        llmAutoLive = d.object(forKey: "llmAutoLive") as? Bool ?? true
        llmReserveSlot = d.object(forKey: "llmReserveSlot") as? Bool ?? false
        barkKey = d.string(forKey: "barkKey") ?? ""
        barkServer = d.string(forKey: "barkServer") ?? "https://api.day.app"
        barkMini = d.object(forKey: "barkMini") as? Bool ?? false
        barkSound = d.object(forKey: "barkSound") as? Bool ?? true
        barkGroup = d.string(forKey: "barkGroup") ?? "时习之考试"
        barkSoundName = d.string(forKey: "barkSoundName") ?? "minuet"
        barkLevel = d.string(forKey: "barkLevel") ?? "timeSensitive"
        barkSystemLevel = d.string(forKey: "barkSystemLevel")
            ?? ((d.object(forKey: "barkSystemNotify") as? Bool ?? true) ? "key" : "off")
        barkSystemGroup = d.string(forKey: "barkSystemGroup") ?? "SxzSolver 系统"
        useLLMFirst = d.object(forKey: "useLLMFirst") as? Bool ?? true
        apiTrace = d.object(forKey: "apiTrace") as? Bool ?? true
        replayFallback = d.object(forKey: "replayFallback") as? Bool ?? false
        // init 内赋值不会触发 didSet —— 补一次落盘，避免设置项从未写入 defaults
        d.set(barkSystemLevel, forKey: "barkSystemLevel")
    }

    var port: Int { Int(cdpPort) ?? 9222 }

    /// 供非隔离上下文（默认参数）使用
    nonisolated static var storedPort: Int {
        Int(UserDefaults.standard.string(forKey: "cdpPort") ?? "") ?? 9222
    }
    var cdpBase: String { "http://127.0.0.1:\(port)" }

    var llmReady: Bool { !llmAPIKey.isEmpty && !llmBaseURL.isEmpty }

    /// 形如 "X-Trace-Id: sxz" 每行一条
    var llmHeaders: [String: String] {
        var out: [String: String] = [:]
        for line in llmHeadersText.split(separator: "\n") {
            let parts = line.split(separator: ":", maxSplits: 1)
            guard parts.count == 2 else { continue }
            out[parts[0].trimmingCharacters(in: .whitespaces)] = parts[1].trimmingCharacters(in: .whitespaces)
        }
        return out
    }
    var barkReady: Bool { !barkKey.isEmpty }

    /// 允许推送的系统事件最大优先级（0 关键 / 1 重要 / 2 常规 / -1 全关）
    var systemNotifyMaxPriority: Int {
        switch barkSystemLevel {
        case "all": return 2
        case "key": return 1
        default: return -1
        }
    }

    var barkSystemLabel: String {
        switch barkSystemLevel {
        case "all": return "全部"
        case "key": return "仅重要"
        default: return "关闭"
        }
    }

    // 数据目录：~/Library/Application Support/SxzSolver
    static var dataDir: URL {
        let base = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first!
        let url = base.appendingPathComponent("SxzSolver", isDirectory: true)
        try? FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
        return url
    }

    static var logsDir: URL {
        let url = dataDir.appendingPathComponent("logs", isDirectory: true)
        try? FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
        return url
    }

    var captureTimeout: Int { 3600 }

    /// 立即落盘（UserDefaults 本身会自动写，这里做退出时的双保险）
    func flush() { UserDefaults.standard.synchronize() }

    var paperFile: URL { Self.dataDir.appendingPathComponent("paper.json") }
    var answersFile: URL { Self.dataDir.appendingPathComponent("answers.json") }
}
