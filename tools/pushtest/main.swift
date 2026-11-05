import Foundation

// 从应用真实的 UserDefaults plist 读取配置（不改动、不打印密钥）
func readPrefs() -> [String: Any] {
    let path = NSHomeDirectory() + "/Library/Preferences/com.sxz.solver.plist"
    guard let data = try? Data(contentsOf: URL(fileURLWithPath: path)),
          let plist = try? PropertyListSerialization.propertyList(from: data, format: nil) as? [String: Any] else {
        return [:]
    }
    return plist
}

let p = readPrefs()
var cfg = BarkConfig()
cfg.key = (p["barkKey"] as? String) ?? ""
cfg.server = (p["barkServer"] as? String) ?? "https://api.day.app"
cfg.group = (p["barkGroup"] as? String) ?? "时习之考试"
cfg.level = (p["barkLevel"] as? String) ?? "timeSensitive"
cfg.mini = (p["barkMini"] as? Bool) ?? false
let soundOn = (p["barkSound"] as? Bool) ?? true
cfg.sound = soundOn ? ((p["barkSoundName"] as? String) ?? "minuet") : ""

print("配置读取：")
print("  设备 Key   \(cfg.key.isEmpty ? "缺失" : "已读到（\(cfg.key.count) 位）")")
print("  服务器     \(cfg.server)")
print("  分组       \(cfg.group)")
print("  推送级别   \(cfg.level)")
print("  声音       \(cfg.sound.isEmpty ? "关" : cfg.sound)")
print("  极简模式   \(cfg.mini ? "是" : "否")")
print("")

guard cfg.ready else {
    print("✗ 配置不完整，无法推送")
    exit(2)
}

// 用真实的 Advice 组装，验证的正是正式作答时的文案
let q = ScreenQuestion(no: "17", type: "单选题",
                       stem: "淘宝店家有一堆客户数据，根据样本内在规律将客户进行分类。这一场景最符合以下哪一种学习类型？",
                       options: [ScreenOption(key: "A", text: "强化学习"),
                                 ScreenOption(key: "B", text: "监督学习"),
                                 ScreenOption(key: "C", text: "资源不存在"),
                                 ScreenOption(key: "D", text: "半监督学习")])
let rec = AnswerRecord(no: "17", answers: ["资源不存在"], confidence: .high, reason: "语义匹配")
let adv = Parser.buildAdvice(question: q, record: rec, isJudge: false)
let (title, body) = Pusher.compose(advice: adv, mini: cfg.mini)

print("将推送：")
print("  标题  \(title)")
print("  正文  " + body.replacingOccurrences(of: "\n", with: "\n        "))
print("")

let started = Date()
do {
    try await Pusher().push(config: cfg, title: title, body: body)
    let ms = Int(Date().timeIntervalSince(started) * 1000)
    print("✓ 推送成功（\(ms)ms）—— 检查手机")
    exit(0)
} catch {
    print("✗ 推送失败：\(error.localizedDescription)")
    exit(1)
}
