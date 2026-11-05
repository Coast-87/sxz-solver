import Foundation

var pass = 0, fail = 0
func check(_ ok: Bool, _ n: String, _ d: String = "") {
    if ok { pass += 1; print("  ✓ \(n)") } else { fail += 1; print("  ✗ \(n)  \(d)") }
}

var cfg = BarkConfig()
cfg.key = "testkey"
cfg.server = "http://127.0.0.1:18081"
cfg.group = "时习之考试"
cfg.level = "timeSensitive"
cfg.sound = "minuet"
cfg.retries = 2

let pusher = Pusher()

print("== 推送成功 ==")
do {
    try await pusher.push(config: cfg, title: "第17题 → B", body: "B. 资源不存在\n置信 高")
    check(true, "POST 成功")
} catch { check(false, "POST 成功", error.localizedDescription) }

print("\n== 500 重试后成功 ==")
do {
    try await pusher.push(config: cfg, title: "FAIL500 第1题", body: "x")
    check(false, "应失败（只返回 500 且无 GET 降级成功）")
} catch {
    check(true, "持续 500 → 报错（retries 用尽）")
}

print("\n== code!=200 拒绝 ==")
do {
    try await pusher.push(config: cfg, title: "REJECT 第2题", body: "x")
    check(false, "应抛错")
} catch let e as BarkError {
    check(true, "Bark 拒绝被识别（\(e.localizedDescription.prefix(24))）")
} catch { check(false, "应抛 BarkError", error.localizedDescription) }

print("\n== 文案组装 ==")
let q = ScreenQuestion(no: "17", type: "单选题", stem: "淘宝店家有一堆客户数据，根据样本内在规律将客户进行分类。",
                       options: [ScreenOption(key: "A", text: "强化学习"),
                                 ScreenOption(key: "B", text: "监督学习"),
                                 ScreenOption(key: "C", text: "资源不存在"),
                                 ScreenOption(key: "D", text: "半监督学习")])
let rec = AnswerRecord(no: "17", answers: ["资源不存在"], confidence: .high, reason: "语义匹配")
let adv = Parser.buildAdvice(question: q, record: rec, isJudge: false)
let full = Pusher.compose(advice: adv, mini: false)
check(full.title == "第17题 → C", "标题", full.title)
check(full.body.contains("C. 资源不存在"), "正文含选项原文", full.body)
check(full.body.contains("置信 高"), "正文含置信度")
print("     --- 标准推送 ---")
for l in full.body.split(separator: "\n") { print("     \(l)") }

let mini = Pusher.compose(advice: adv, mini: true)
check(mini.body == "资源不存在", "极简模式只发文本", mini.body)

print("\n== 未配置 ==")
var empty = cfg; empty.key = ""
do { try await pusher.push(config: empty, title: "x", body: "y"); check(false, "应报未配置") }
catch { check(true, "未配置时拒绝推送") }

// 校验服务端实际收到的载荷
await Task.yield()
try? await Task.sleep(nanoseconds: 300_000_000)
print("\n== 服务端收到的载荷 ==")
if let txt = try? String(contentsOfFile: "/tmp/bark-req.jsonl", encoding: .utf8) {
    let lines = txt.split(separator: "\n")
    check(!lines.isEmpty, "至少一条请求")
    if let first = lines.first, let d = try? JSONSerialization.jsonObject(with: Data(first.utf8)) as? [String: Any],
       let b = d["body"] as? [String: Any] {
        check(d["path"] as? String == "/push", "路径 /push")
        check(b["device_key"] as? String == "testkey", "device_key")
        check(b["group"] as? String == "时习之考试", "group")
        check(b["level"] as? String == "timeSensitive", "level")
        check(b["sound"] as? String == "minuet", "sound")
        check((b["title"] as? String)?.contains("第17题") == true, "title")
    }
    print("     共 \(lines.count) 条请求")
}

print("\n结果: \(pass) 通过 / \(fail) 失败")
exit(fail == 0 ? 0 : 1)
