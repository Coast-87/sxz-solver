import Foundation

var pass = 0, fail = 0
func check(_ ok: Bool, _ n: String, _ d: String = "") {
    if ok { pass += 1; print("  ✓ \(n)") } else { fail += 1; print("  ✗ \(n)  \(d)") }
}

func cfg() -> LLMConfig {
    var c = LLMConfig()
    c.baseURL = "http://127.0.0.1:18080/v1"
    c.path = "/chat/completions"
    c.apiKey = "test-key"
    c.model = "mock"
    c.retries = 3
    return c
}

print("== LLMClient HTTP 通路 ==")
let client = LLMClient()
do {
    let text = try await client.complete(system: "s", user: "选择题", config: cfg())
    let p = AnswerParser.parse(text)
    check(p?.answers.first == "资源不存在", "选择题返回解析", "raw=\(text.prefix(80))")
    check(p?.confidence == .high, "置信度")
} catch {
    check(false, "HTTP 调用", error.localizedDescription)
}

print("\n== 路径提取 ==")
let sample = #"{"choices":[{"message":{"content":"hello"}}]}"#
let obj = try? JSONSerialization.jsonObject(with: Data(sample.utf8))
check(LLMClient.extract(path: "choices[0].message.content", from: obj) == "hello", "choices[0].message.content")
check(LLMClient.extract(path: "choices.0.message.content", from: obj) == "hello", "点号数组形式")
let nested = #"{"data":{"result":{"text":"deep"}}}"#
let obj2 = try? JSONSerialization.jsonObject(with: Data(nested.utf8))
check(LLMClient.extract(path: "data.result.text", from: obj2) == "deep", "嵌套路径")

print("\n== Solver 走真实 HTTP（含 429 重试）==")
let paper = [
    PaperQuestion(no: "1", type: "单选题", score: "16", stem: "以下哪项是 HTTP 状态码 404 的含义？",
                  options: [PaperOption(key: "A", text: "资源永久移动"), PaperOption(key: "B", text: "资源不存在")]),
    PaperQuestion(no: "2", type: "判断题", score: "16", stem: "测试判断题", options: []),
]
let solver = Solver(config: cfg())
let (answers, failed) = await solver.solveAll(paper: paper, config: cfg(), cached: [:]) { _, _ in }
check(answers.count == 2, "两题都解出", "得到 \(answers.count)，失败 \(failed)")
check(answers["1"]?.answers.first == "资源不存在", "第1题答案", "\(String(describing: answers["1"]))")
check(answers["2"]?.answers.first == "对", "第2题判断题", "\(String(describing: answers["2"]))")
let m = await solver.metrics()
print("     指标: 完成 \(m.done) 失败 \(m.failed) 429×\(m.rateLimited) 自适应并发 \(m.adaptiveLimit)")
check(m.done >= 2, "指标有记录")

print("\n结果: \(pass) 通过 / \(fail) 失败")
exit(fail == 0 ? 0 : 1)
