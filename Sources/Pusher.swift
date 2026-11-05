import Foundation

// MARK: - 配置

struct BarkConfig: Sendable {
    var key: String = ""
    var server: String = "https://api.day.app"
    var group: String = "时习之考试"
    var sound: String = "minuet"
    var level: String = "timeSensitive"   // active | timeSensitive | passive
    var mini: Bool = false
    var retries: Int = 2

    var ready: Bool { !key.isEmpty && !server.isEmpty }

    /// 系统事件专用（换分组，避免和答案混在一起）
    @MainActor static func systemFromSettings() -> BarkConfig {
        var c = fromSettings()
        c.group = Settings.shared.barkSystemGroup
        c.sound = ""                     // 系统通知不响，避免频繁打扰
        c.level = "active"
        return c
    }

    @MainActor static func fromSettings() -> BarkConfig {
        let s = Settings.shared
        return BarkConfig(
            key: s.barkKey,
            server: s.barkServer,
            group: s.barkGroup,
            sound: s.barkSound ? s.barkSoundName : "",
            level: s.barkLevel,
            mini: s.barkMini
        )
    }
}

// MARK: - 错误

enum BarkError: LocalizedError {
    case notConfigured
    case badURL
    case http(Int, String)
    case rejected(Int, String)

    var errorDescription: String? {
        switch self {
        case .notConfigured: return "Bark 未配置（缺设备 Key）"
        case .badURL: return "Bark 服务器地址无效"
        case .http(let c, let b): return "HTTP \(c)：\(b.prefix(100))"
        case .rejected(let c, let m): return "Bark 拒绝（code \(c)）：\(m.prefix(80))"
        }
    }

    var retryable: Bool {
        switch self {
        case .http(let c, _): return c == 429 || (500...599).contains(c)
        default: return false
        }
    }
}

// MARK: - 推送

final class Pusher: @unchecked Sendable {
    private let session: URLSession

    init() {
        let cfg = URLSessionConfiguration.ephemeral
        cfg.timeoutIntervalForRequest = 20
        session = URLSession(configuration: cfg)
    }

    /// POST {server}/push，失败降级 GET
    func push(config: BarkConfig, title: String, body: String) async throws {
        guard config.ready else { throw BarkError.notConfigured }

        var attempt = 0
        let maxAttempts = max(1, config.retries + 1)
        var lastError: Error?

        while attempt < maxAttempts {
            do {
                try await post(config: config, title: title, body: body)
                return
            } catch {
                lastError = error
                if let e = error as? BarkError, e.retryable {
                    attempt += 1
                    let delay = 0.4 * pow(2.0, Double(attempt - 1)) + Double.random(in: 0...0.2)
                    try? await Task.sleep(nanoseconds: UInt64(delay * 1_000_000_000))
                    continue
                }
                break
            }
        }

        // 降级走 GET
        do {
            try await get(config: config, title: title, body: body)
            return
        } catch {
            throw lastError ?? error
        }
    }

    private func post(config: BarkConfig, title: String, body: String) async throws {
        let base = config.server.hasSuffix("/") ? String(config.server.dropLast()) : config.server
        guard let url = URL(string: base + "/push") else { throw BarkError.badURL }

        var req = URLRequest(url: url)
        req.httpMethod = "POST"
        req.setValue("application/json", forHTTPHeaderField: "Content-Type")
        req.timeoutInterval = 15

        var payload: [String: Any] = [
            "device_key": config.key,
            "title": String(title.prefix(80)),
            "body": String(body.prefix(1000)),
            "group": config.group,
            "isArchive": 1,
            "level": config.level,
        ]
        if !config.sound.isEmpty { payload["sound"] = config.sound }
        req.httpBody = try JSONSerialization.data(withJSONObject: payload)

        let (data, resp) = try await session.data(for: req)
        let code = (resp as? HTTPURLResponse)?.statusCode ?? 0
        let text = String(data: data, encoding: .utf8) ?? ""
        guard (200...299).contains(code) else { throw BarkError.http(code, text) }

        if let obj = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
           let c = obj["code"] as? Int, c != 200 {
            throw BarkError.rejected(c, (obj["message"] as? String) ?? "")
        }
    }

    private func get(config: BarkConfig, title: String, body: String) async throws {
        let base = config.server.hasSuffix("/") ? String(config.server.dropLast()) : config.server
        var comps = URLComponents(string: base + "/" + config.key + "/" +
                                  (title.addingPercentEncoding(withAllowedCharacters: .urlPathAllowed) ?? "") + "/" +
                                  (body.addingPercentEncoding(withAllowedCharacters: .urlPathAllowed) ?? ""))
        var items = [URLQueryItem(name: "group", value: config.group), URLQueryItem(name: "level", value: config.level)]
        if !config.sound.isEmpty { items.append(URLQueryItem(name: "sound", value: config.sound)) }
        comps?.queryItems = items
        guard let url = comps?.url else { throw BarkError.badURL }

        let (data, resp) = try await session.data(from: url)
        let code = (resp as? HTTPURLResponse)?.statusCode ?? 0
        let text = String(data: data, encoding: .utf8) ?? ""
        guard (200...299).contains(code) else { throw BarkError.http(code, text) }
        if let obj = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
           let c = obj["code"] as? Int, c != 200 {
            throw BarkError.rejected(c, (obj["message"] as? String) ?? "")
        }
    }

    // MARK: - 文案

    /// 标准格式：字母 + 选项原文（字母可能因乱序失效，文本才是权威）
    static func compose(advice: Advice, mini: Bool) -> (title: String, body: String) {
        let letters = advice.letters.isEmpty ? "?" : advice.letters
        let title = "第\(advice.question.no)题 → \(letters)"

        if mini {
            return (title, advice.picks.map { $0.text }.joined(separator: " / "))
        }

        var lines: [String] = []
        if advice.picks.isEmpty {
            lines.append("未能匹配到选项，请人工核对")
        } else {
            for p in advice.picks {
                lines.append("\(p.key). \(String(p.text.prefix(60)))")
            }
        }
        lines.append("置信 \(advice.confidence.label)" + (advice.confidence == .low ? "（建议核对）" : ""))
        if advice.missing > 0 { lines.append("⚠ \(advice.missing) 个答案未匹配") }
        if !advice.reason.isEmpty { lines.append("—" + String(advice.reason.prefix(50))) }
        lines.append("—" + String(advice.question.stem.prefix(46)))
        return (title, lines.joined(separator: "\n"))
    }
}
