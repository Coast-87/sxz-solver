import Foundation

// 由真实抓取的答题页文本自动生成 —— 验证 Swift 解析器与对齐层
struct Case { let no: String; let text: String; let expectOptions: Int; let answer: [String] }

/// 用页面真实版式拼一段答题页文本（进度行 → 跳过行 → 题号行 → 题干 → 选项 → 终止行）
/// 内容为合成样例，只保留结构，便于回归解析器而不夹带任何真实题目
func pageText(_ kind: String, _ no: String, _ stem: String, _ options: [String]) -> String {
    var lines: [String] = [
        "已答：0/60", "剩余时间：00:59:54", "交卷", "考号：", "",
        "单选题", "25", "题", "",
        "\(kind) 第\(no)/60题",
        "尝试键盘方向键，切换上下题吧", "",
        "\(no)、",
        stem,
    ]
    if options.count >= 2, !(options.count == 2 && kind.contains("判断")) {
        for (i, o) in options.enumerated() {
            lines.append("\(Character(UnicodeScalar(UInt8(65 + i)))).")
            lines.append(o)
        }
    } else {
        lines.append(contentsOf: options)
    }
    lines.append(contentsOf: ["上一题", "下一题", "存疑"])
    return lines.joined(separator: "\n")
}

let cases: [Case] = [
    Case(no: "2",
         text: pageText("单选题", "2", "以下关于 HTTP 状态码的说法，哪一项是正确的？",
                        ["200 表示资源已被永久移动", "404 表示请求的资源不存在",
                         "500 表示客户端参数错误", "301 表示服务端内部错误"]),
         expectOptions: 4, answer: ["404 表示请求的资源不存在"]),
    Case(no: "15",
         text: pageText("单选题", "15", "以下关于容器技术的描述中，错误的选项是哪一个？",
                        ["容器与虚拟机相比，启动更快、占用更小、隔离粒度更细",
                         "镜像与容器的关系类似类与实例，镜像是静态定义",
                         "镜像仓库用于集中存放与分发镜像",
                         "容器是对内核的完整虚拟化，需要独立的操作系统"]),
         expectOptions: 4, answer: ["容器与虚拟机相比，启动更快、占用更小、隔离粒度更细"]),
    Case(no: "50",
         text: pageText("判断题", "50", "卷积神经网络若包含全连接层，输入图像尺寸必须保持一致。这种说法是否正确？",
                        ["正确", "错误"]),
         expectOptions: 2, answer: ["对"]),
]

var passed = 0
var failed = 0

func check(_ ok: Bool, _ name: String, _ detail: String = "") {
    if ok { passed += 1; print("  ✓ \(name)") }
    else { failed += 1; print("  ✗ \(name)  \(detail)") }
}

print("== 屏幕题面解析（真实页面文本）==")
// 读屏上限回归：客户端 1.26.1110.0 起答题页逐题累积已访问文本（约 600–700 字符/题），
// 20000 会在约第 30 题后把当前题截掉 → 静默停推（2026-11-14 实证）。上限不得低于 200000。
check(Parser.extractPageTextJS.contains("slice(0, 200000)"), "读屏上限 200000", "实际：\(Parser.extractPageTextJS)")
check(!Parser.extractPageTextJS.contains("slice(0, 20000)"), "读屏上限无旧值 20000 残留")
var parsed: [ScreenQuestion] = []
for c in cases {
    guard let q = Parser.parseScreenQuestion(c.text) else {
        check(false, "第\(c.no)题 解析", "返回 nil"); continue
    }
    parsed.append(q)
    check(q.no == c.no, "第\(c.no)题 题号", "得到 \(q.no)")
    check(q.options.count == c.expectOptions, "第\(c.no)题 选项数", "得到 \(q.options.count) 期望 \(c.expectOptions)")
    check(!q.stem.isEmpty, "第\(c.no)题 题干非空", "")
    print("     类型: \(q.type)")
    print("     题干: \(q.stem.prefix(34))…")
    print("     选项: " + q.options.map { "\($0.key).\($0.text.prefix(10))" }.joined(separator: "  "))
}

print("\n== 选项乱序对齐（答案文本 → 屏幕字母）==")
for (i, c) in cases.enumerated() {
    guard i < parsed.count else { continue }
    let q = parsed[i]
    let isJudge = q.type.contains("判断")
    let rec = AnswerRecord(no: c.no, answers: c.answer, confidence: .high, reason: "")
    let adv = Parser.buildAdvice(question: q, record: rec, isJudge: isJudge)
    check(!adv.picks.isEmpty, "第\(c.no)题 有建议", "答案 \(c.answer) 未匹配")
    check(adv.missing == 0, "第\(c.no)题 无遗漏", "missing=\(adv.missing)")
    if isJudge {
        let want = (c.answer.first ?? "对").contains("对") ? "A" : "B"
        check(adv.letters == want, "第\(c.no)题 判断题字母", "得到 \(adv.letters) 期望 \(want)")
    } else {
        let target = Parser.norm(c.answer.first ?? "")
        check(adv.picks.contains { Parser.norm($0.text) == target }, "第\(c.no)题 反向复核", "选中 \(adv.picks.map(\.text))")
    }
    print("     建议 \(adv.letters)  →  \(adv.picks.map { $0.text }.joined(separator: " / "))")
}

print("\n== 判定性用例 ==")
let tfOpts = [ScreenOption(key: "A", text: "正确"), ScreenOption(key: "B", text: "错误")]
let tfQ = ScreenQuestion(no: "46", type: "判断题", stem: "测试", options: tfOpts)
check(Parser.buildAdvice(question: tfQ, record: .init(no: "46", answers: ["对"], confidence: .high, reason: ""), isJudge: true).letters == "A", "判断题 对→A")
check(Parser.buildAdvice(question: tfQ, record: .init(no: "46", answers: ["错"], confidence: .high, reason: ""), isJudge: true).letters == "B", "判断题 错→B")

let shuffled = [ScreenOption(key: "A", text: "选项乙"), ScreenOption(key: "B", text: "选项甲"),
                ScreenOption(key: "C", text: "选项丁"), ScreenOption(key: "D", text: "选项丙")]
let sq = ScreenQuestion(no: "2", type: "单选题", stem: "x", options: shuffled)
check(Parser.buildAdvice(question: sq, record: .init(no: "2", answers: ["选项甲"], confidence: .high, reason: ""), isJudge: false).letters == "B", "乱序 选项甲→B")

check(Parser.norm(" 选项甲。 ") == Parser.norm("选项甲"), "归一化去标点")

let longOpt = [ScreenOption(key: "A", text: "第一种方案需要额外的资源开销，但在隔离性与一致性方面表现更好，适合对可靠性要求较高的场景"),
               ScreenOption(key: "B", text: "第二种方案资源占用更少，启动更快")]
let lq = ScreenQuestion(no: "15", type: "单选题", stem: "x", options: longOpt)
check(Parser.buildAdvice(question: lq, record: .init(no: "15", answers: [longOpt[0].text], confidence: .high, reason: ""), isJudge: false).letters == "A", "长选项→A")

print("\n== 答案缓存键：按题干+选项，而非题号 ==")
let ck1 = PaperQuestion(no: "1", type: "单选题", score: "",
                        stem: "下列关于缓存策略的描述，哪一项更符合实际工程做法？",
                        options: [PaperOption(key: "A", text: "选项甲"),
                                  PaperOption(key: "B", text: "选项乙")])
let ck2 = PaperQuestion(no: "37", type: "单选题", score: "",
                        stem: "下列关于缓存策略的描述，哪一项更符合实际工程做法？",
                        options: [PaperOption(key: "A", text: "选项乙"),
                                  PaperOption(key: "B", text: "选项甲")])
check(ck1.contentKey == ck2.contentKey, "题号与选项顺序不同、内容相同 → 同一键", "\(ck1.contentKey) vs \(ck2.contentKey)")
let ck3 = PaperQuestion(no: "1", type: "单选题", score: "",
                        stem: "换卷后的另一道完全不同的题目。",
                        options: [PaperOption(key: "A", text: "甲"),
                                  PaperOption(key: "B", text: "乙")])
check(ck1.contentKey != ck3.contentKey, "同题号不同题目 → 不同键（不会错配）")
let ckScreen = ScreenQuestion(no: "5", type: "单选题",
                              stem: "下列关于缓存策略的描述，哪一项更符合实际工程做法？",
                              options: [ScreenOption(key: "A", text: "选项乙"),
                                        ScreenOption(key: "B", text: "选项甲")])
check(ckScreen.contentKey == ck1.contentKey, "屏幕题与卷面题同内容 → 同键")
check(ck1.contentKey.hasPrefix("q"), "键格式以 q 开头（便于与旧版题号键区分）")

// 判断题：接口不下发选项，屏幕上是「正确/错误」→ 必须算出同一个键，否则答案是两份
let judgePaper = PaperQuestion(no: "46", type: "判断题", score: "", stem: "这种说法是否正确？", options: [])
let judgeScreen = ScreenQuestion(no: "46", type: "判断题", stem: "这种说法是否正确？",
                                 options: [ScreenOption(key: "A", text: "正确"),
                                           ScreenOption(key: "B", text: "错误")])
check(judgePaper.contentKey == judgeScreen.contentKey, "判断题：卷面无选项 与 屏幕正确/错误 同键",
      "\(judgePaper.contentKey) vs \(judgeScreen.contentKey)")

let legacyAnswer = #"{"no":"2","answers":["选项甲"],"confidence":"high","reason":"旧格式"}"#
let legacyRec = try? JSONDecoder().decode(AnswerRecord.self, from: Data(legacyAnswer.utf8))
check(legacyRec?.answers.first == "选项甲" && legacyRec?.stem == "", "旧版 answers.json（无 stem 字段）可解码")

print("\n== 日志轮转（history.log 不再无限增长）==")
do {
    let dir = URL(fileURLWithPath: NSTemporaryDirectory())
        .appendingPathComponent("sxz-logtest-\(UUID().uuidString)")
    try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
    let url = dir.appendingPathComponent("history.log")
    let chunk = String(repeating: "x", count: 1_200_000) + "\n"
    for _ in 0..<3 { Logs.append(chunk, to: url, prefix: "history") }
    let items = (try? FileManager.default.contentsOfDirectory(atPath: dir.path)) ?? []
    check(items.contains { $0.hasPrefix("history-") }, "超过 2 MB 自动轮转", "目录 \(items)")
    let size = ((try? FileManager.default.attributesOfItem(atPath: url.path))?[.size] as? Int) ?? 0
    check(size < Logs.maxBytes && size > 0, "轮转后当前文件重新变小", "size=\(size)")
    try? FileManager.default.removeItem(at: dir)
}

print("\n== 选项集合校验（铁律一）==")
let pOpts = ["选项甲", "选项乙", "选项丙", "选项丁"]
let sameSet = Parser.optionSetCheck(screen: ["选项丙", "选项丁", "选项乙", "选项甲"], paper: pOpts)
check(sameSet.matched == 4 && sameSet.total == 4, "乱序同集合 → 4/4", "\(sameSet)")
let missSet = Parser.optionSetCheck(screen: ["选项甲", "选项乙"], paper: pOpts)
check(missSet.matched == 2 && missSet.total == 4, "缺两项 → 2/4", "\(missSet)")
check(Parser.optionSetCheck(screen: ["正确", "错误"], paper: []).total == 0, "判断题不参与校验")
let truncSet = Parser.optionSetCheck(screen: ["第一种方案需要额外的资源开销，但在隔离性与一致性方面表现更好…"],
                                     paper: ["第一种方案需要额外的资源开销，但在隔离性与一致性方面表现更好"])
check(truncSet.matched == 1, "长选项截断仍算命中")

print("\n== 卷面指纹 / 内容通道解析 ==")
let fp1 = [PaperQuestion(no: "1", type: "单选题", score: "", stem: "甲",
                         options: [PaperOption(key: "A", text: "一")])]
let fp2 = [PaperQuestion(no: "1", type: "单选题", score: "", stem: "甲",
                         options: [PaperOption(key: "B", text: "一")])]
let fp3 = [PaperQuestion(no: "2", type: "单选题", score: "", stem: "乙",
                         options: [PaperOption(key: "A", text: "一")])]
check(Parser.paperHash(fp1) == Parser.paperHash(fp2), "选项字母不同不影响指纹")
check(Parser.paperHash(fp1) != Parser.paperHash(fp3), "题号/题干不同 → 指纹不同")

// 内存通道给的是裸数组；重放通道给的是接口原样响应
let memJSON = #"[{"subjectTitle":"题干A","subjectType":2,"subjectOrder":7,"subjectScore":16,"subjectOptionVOList":[{"optionTitle":"甲","optionOrder":0},{"optionTitle":"乙","optionOrder":1}]}]"#
if let fromMem = Parser.paper(fromJSONString: memJSON) {
    check(fromMem.count == 1 && fromMem[0].no == "7" && fromMem[0].options.count == 2,
          "内存通道裸数组 → 整卷", "\(fromMem)")
} else {
    check(false, "内存通道裸数组 → 整卷", "解析失败")
}
let replayJSON = #"{"code":200,"data":{"subjectList":[{"subjectTitle":"题干B","subjectType":3,"subjectOrder":9,"subjectScore":18,"subjectOptionVOList":[{"optionTitle":"丙","optionOrder":1},{"optionTitle":"丁","optionOrder":0}]}]}}"#
if let fromReplay = Parser.paper(fromJSONString: replayJSON) {
    check(fromReplay.count == 1 && fromReplay[0].no == "9" && fromReplay[0].type == "多选题",
          "重放通道响应 → 整卷", "\(fromReplay)")
} else {
    check(false, "重放通道响应 → 整卷", "解析失败")
}

print("\n== 系统通知分级 ==")
check(SystemEvent.optionMismatch(no: "3", matched: 1, total: 4).priority == 0, "选项对不上 = 关键")
check(SystemEvent.paperMissing.priority == 0, "丢卷 = 关键")
check(SystemEvent.llmFatal(reason: "401").priority == 0, "鉴权失败 = 关键")
check(SystemEvent.paperCaptured(count: 60, source: "startExam").priority == 1, "抓到整卷 = 重要")
check(SystemEvent.solveStart(count: 60, model: "m").priority == 2, "开始解题 = 常规")
check(SystemEvent.paperRecovered(count: 60, source: "页面内存").body.contains("补回"), "恢复文案点明走了冗余")

print("\n结果: \(passed) 通过 / \(failed) 失败")
exit(failed == 0 ? 0 : 1)
