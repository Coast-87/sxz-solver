import SwiftUI
import AppKit

struct SettingsView: View {
    @ObservedObject private var s = Settings.shared
    @ObservedObject private var engine = Engine.shared

    @State private var showAdvanced = ProcessInfo.processInfo.environment["SXZ_SHOW_ADVANCED"] == "1"
    @State private var llmTestResult = ""
    @State private var llmTesting = false
    @State private var fetchedModels: [String] = []
    @State private var barkTestResult = ""
    @State private var barkTesting = false

    private var provider: LLMProvider? { LLMProvider.find(s.llmProviderId) }

    var body: some View {
        ScrollView {
            VStack(spacing: Theme.Space.x4) {
                clientSection
                llmSection
                barkSection
            }
            .padding(Theme.Space.x4)
        }
        .frame(width: 560, height: 720)
        .tint(Theme.Palette.primaryDeep)
        .background(AppBackground())
        .preferredColorScheme(.light)
        .onAppear {
            if LLMProvider.find(s.llmProviderId) == nil,
               let g = LLMProvider.guess(from: s.llmBaseURL) {
                s.llmProviderId = g.id
            }
        }
    }

    // MARK: - 客户端

    private var clientSection: some View {
        section("客户端") {
            row("调试端口") {
                TextField("9222", text: $s.cdpPort)
                    .textFieldStyle(.roundedBorder)
                    .frame(width: 90)
                    .monospacedDigit()
                Button("应用") {
                    if let p = Int(s.cdpPort) { engine.reconfigure(port: p) }
                }
                .buttonStyle(.bordered)
            }
            hint("客户端需以 --remote-debugging-port 启动；改端口后点「应用」")
            row("排障") {
                Toggle("记录考试接口请求", isOn: $s.apiTrace)
                    .toggleStyle(.switch).controlSize(.mini)
                Toggle("重放兜底", isOn: $s.replayFallback)
                    .toggleStyle(.switch).controlSize(.mini)
            }
            hint("记录：把 /api/iexam 的 URL/头/Cookie/请求体/响应前段写进 logs/api-trace-*.jsonl（含登录 Cookie，仅本机）；重放兜底：考试中实测会被服务端拒绝，默认关")
        }
    }

    // MARK: - 大模型（三步走，其余折叠）

    private var llmSection: some View {
        section("大模型") {
            if !s.llmReady {
                HStack(spacing: Theme.Space.x2) {
                    Image(systemName: "info.circle").font(.system(size: 11))
                    Text("填完这三项即可用：选服务商 → 粘贴 Key → 点测试")
                        .font(Theme.Font.caption)
                }
                .foregroundStyle(.secondary)
            }

            row("服务商") {
                Picker("", selection: Binding(
                    get: { s.llmProviderId },
                    set: { applyProvider($0) }
                )) {
                    ForEach(LLMProvider.all) { p in
                        Text(p.name).tag(p.id)
                    }
                }
                .labelsHidden()
                .frame(width: 260)
            }

            row("API Key") {
                SecureField(provider?.keyHint ?? "你的 Key", text: $s.llmAPIKey)
                    .textFieldStyle(.roundedBorder)
                    .disabled(provider?.needsKey == false)
                if provider?.supportsModelList == true {
                    Button(fetchedModels.isEmpty ? "拉取模型" : "重新拉取") {
                        Task { await fetchModels() }
                    }
                    .buttonStyle(.bordered)
                    .controlSize(.small)
                }
            }

            row("模型") {
                TextField("模型名", text: $s.llmModel)
                    .textFieldStyle(.roundedBorder)
                    .frame(width: 200)
                Menu {
                    let list = fetchedModels.isEmpty ? (provider?.models ?? []) : fetchedModels
                    if list.isEmpty {
                        Text("暂无候选，可手动填写")
                    } else {
                        ForEach(list, id: \.self) { m in
                            Button(m) { s.llmModel = m }
                        }
                    }
                } label: {
                    Image(systemName: "chevron.down.circle")
                }
                .menuStyle(.borderlessButton)
                .frame(width: 24)
                .help("从候选里选")
            }

            // 同时解题数（唯一主旋钮）
            row("同时解题") {
                Picker("", selection: $s.llmConcurrency) {
                    ForEach([1, 2, 3, 4, 6, 8], id: \.self) { n in
                        Text("\(n)").tag(n)
                    }
                }
                .pickerStyle(.segmented)
                .labelsHidden()
                .frame(width: 210)
                Text("道")
                    .font(Theme.Font.caption)
                    .foregroundStyle(.secondary)
                Text("同时交给模型解的题数")
                    .font(Theme.Font.caption)
                    .foregroundStyle(.tertiary)
            }

            HStack(spacing: Theme.Space.x3) {
                Button(llmTesting ? "测试中…" : "测试连接") {
                    Task { await testLLM() }
                }
                .buttonStyle(.borderedProminent)
                .disabled(llmTesting || !s.llmReady)

                Text("改动即保存")
                    .font(Theme.Font.caption)
                    .foregroundStyle(.tertiary)
                if !llmTestResult.isEmpty {
                    Text(llmTestResult)
                        .font(Theme.Font.caption)
                        .foregroundStyle(llmTestResult.hasPrefix("✓") ? Theme.Palette.high : Theme.Palette.low)
                        .lineLimit(2)
                }
            }

            advancedToggle

            if showAdvanced {
                VStack(alignment: .leading, spacing: Theme.Space.x2) {
                    row("Base URL") {
                        TextField("https://...", text: $s.llmBaseURL)
                            .textFieldStyle(.roundedBorder)
                    }
                    row("请求路径") {
                        TextField("/chat/completions", text: $s.llmPath)
                            .textFieldStyle(.roundedBorder)
                    }
                    row("鉴权方式") {
                        Picker("", selection: $s.llmAuthStyle) {
                            ForEach(AuthStyle.allCases, id: \.self) { Text($0.label).tag($0) }
                        }
                        .pickerStyle(.segmented)
                        .frame(width: 260)
                    }
                    row("响应路径") {
                        TextField("choices[0].message.content", text: $s.llmResponsePath)
                            .textFieldStyle(.roundedBorder)
                    }
                    row("温度") {
                        Slider(value: $s.llmTemperature, in: 0...1, step: 0.1).frame(width: 150)
                        Text(String(format: "%.1f", s.llmTemperature))
                            .monospacedDigit().foregroundStyle(.secondary)
                    }
                    row("重复采样") {
                        Stepper("\(s.llmSamples)", value: $s.llmSamples, in: 1...5)
                            .frame(width: 90)
                        Text(">1 时多次作答取多数（更准更贵）")
                            .font(Theme.Font.caption).foregroundStyle(.tertiary)
                    }
                    row("速率") {
                        TextField("req/s", value: $s.llmRPS, format: .number)
                            .textFieldStyle(.roundedBorder).frame(width: 60)
                        Toggle("自适应", isOn: $s.llmAdaptive)
                            .toggleStyle(.switch).controlSize(.mini)
                        if s.llmAdaptive, let m = engine.metrics, m.adaptiveLimit < s.llmConcurrency {
                            Text("实际 \(m.adaptiveLimit)")
                                .font(Theme.Font.caption)
                                .foregroundStyle(Theme.Palette.medium)
                        }
                        Toggle("新题自动解", isOn: $s.llmAutoLive)
                            .toggleStyle(.switch).controlSize(.mini)
                    }
                    row("额外头") {
                        TextField("X-Trace-Id: sxz", text: $s.llmHeadersText, axis: .vertical)
                            .textFieldStyle(.roundedBorder)
                            .lineLimit(1...3)
                    }
                }
                .padding(.top, Theme.Space.x2)
            }
        }
    }

    /// 自定义折叠头：整行可点，命中区域明确
    private var advancedToggle: some View {
        Button {
            withAnimation(Theme.Motion.quick) { showAdvanced.toggle() }
        } label: {
            HStack(spacing: Theme.Space.x1 + 2) {
                Image(systemName: "chevron.right")
                    .font(.system(size: 10, weight: .semibold))
                    .rotationEffect(.degrees(showAdvanced ? 90 : 0))
                Text(showAdvanced ? "收起高级设置" : "高级设置（请求路径 / 鉴权 / 响应路径 / 温度 / 并发…）")
                    .font(Theme.Font.caption)
                Spacer(minLength: 0)
            }
            .foregroundStyle(.secondary)
            .padding(.vertical, Theme.Space.x2)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
    }

    // MARK: - 推送

    private var barkSection: some View {
        section("推送到手机（Bark）") {
            row("设备 Key") {
                SecureField("从 Bark App 获取", text: $s.barkKey)
                    .textFieldStyle(.roundedBorder)
            }
            row("服务器") {
                TextField("https://api.day.app", text: $s.barkServer)
                    .textFieldStyle(.roundedBorder)
                Picker("", selection: $s.barkLevel) {
                    Text("即时").tag("active")
                    Text("时效").tag("timeSensitive")
                    Text("静默").tag("passive")
                }
                .pickerStyle(.segmented)
                .frame(width: 150)
            }
            row("选项") {
                Toggle("声音", isOn: $s.barkSound).toggleStyle(.switch).controlSize(.mini)
                Toggle("极简（只发字母）", isOn: $s.barkMini).toggleStyle(.switch).controlSize(.mini)
            }
            row("系统通知") {
                Picker("", selection: $s.barkSystemLevel) {
                    Text("全部").tag("all")
                    Text("仅重要").tag("key")
                    Text("关闭").tag("off")
                }
                .pickerStyle(.segmented)
                .frame(width: 190)
                TextField("分组", text: $s.barkSystemGroup)
                    .textFieldStyle(.roundedBorder)
                    .frame(width: 130)
                    .disabled(s.barkSystemLevel == "off")
            }
            hint("仅重要＝端口断 / 整卷没拿到 / 选项对不上 / LLM 鉴权失败 / 离开答题页；全部＝再加连接、开始解题、单题失败等")
            HStack(spacing: Theme.Space.x3) {
                Button(barkTesting ? "推送中…" : "测试推送") {
                    Task { await testBark() }
                }
                .buttonStyle(.borderedProminent)
                .disabled(barkTesting || !s.barkReady)
                if !barkTestResult.isEmpty {
                    Text(barkTestResult)
                        .font(Theme.Font.caption)
                        .foregroundStyle(barkTestResult.hasPrefix("✓") ? Theme.Palette.high : Theme.Palette.low)
                }
            }
            hint("答案与整卷保存在 ~/Library/Application Support/SxzSolver/")
        }
    }

    // MARK: - 动作

    private func applyProvider(_ id: String) {
        guard let p = LLMProvider.find(id) else { return }
        s.llmProviderId = id
        if !p.baseURL.isEmpty { s.llmBaseURL = p.baseURL }
        s.llmPath = p.path
        s.llmAuthStyle = p.authStyle
        if let first = p.models.first { s.llmModel = first }
        fetchedModels = []
        llmTestResult = ""
    }

    private func fetchModels() async {
        let cfg = LLMConfig.fromSettings()
        guard !cfg.baseURL.isEmpty else {
            llmTestResult = "✗ 先填 Base URL"
            return
        }
        do {
            let models = try await LLMClient().listModels(config: cfg)
            fetchedModels = models
            llmTestResult = models.isEmpty ? "✗ 未返回模型" : "✓ 拉到 \(models.count) 个模型，点右侧箭头选"
        } catch {
            llmTestResult = "✗ 拉取失败：\(friendly(error))"
        }
    }

    private func testLLM() async {
        llmTesting = true
        llmTestResult = ""
        let cfg = LLMConfig.fromSettings()
        let q = PaperQuestion(no: "T", type: "单选题", score: "1",
                              stem: "TCP 三次握手第一次由哪一方发起？",
                              options: [PaperOption(key: "A", text: "客户端"),
                                        PaperOption(key: "B", text: "服务端"),
                                        PaperOption(key: "C", text: "网关"),
                                        PaperOption(key: "D", text: "DNS")])
        let started = Date()
        do {
            let text = try await LLMClient().complete(system: Prompt.systemTemplate,
                                                      user: Prompt.user(for: q), config: cfg)
            let ms = Int(Date().timeIntervalSince(started) * 1000)
            let parsed = AnswerParser.parse(text)
            llmTestResult = "✓ \(ms)ms · \(parsed?.answers.joined(separator: ",") ?? "解析失败") · \(parsed?.confidence.label ?? "-")"
        } catch {
            llmTestResult = "✗ " + friendly(error)
        }
        llmTesting = false
    }

    private func testBark() async {
        barkTesting = true
        barkTestResult = ""
        let cfg = BarkConfig.fromSettings()
        do {
            try await Pusher().push(config: cfg,
                                    title: "SxzSolver 推送测试",
                                    body: "看到这条说明通道正常。\n作答时会推「第N题 → 字母（选项原文）」。")
            barkTestResult = "✓ 已发送，检查手机"
        } catch {
            barkTestResult = "✗ \(error.localizedDescription)"
        }
        barkTesting = false
    }

    /// 把技术错误翻译成人话
    private func friendly(_ error: Error) -> String {
        let msg = error.localizedDescription
        if msg.contains("401") || msg.contains("403") { return "Key 无效或无权限（401/403）" }
        if msg.contains("404") { return "地址或路径不对（404），检查 Base URL" }
        if msg.contains("400") { return "模型名或参数不被接受（400）" }
        if msg.contains("429") { return "触发限流（429），稍后再试" }
        if msg.lowercased().contains("timed out") || msg.contains("超时") { return "网络超时，检查网络或代理" }
        return msg
    }

    // MARK: - 组件

    private func section<Content: View>(_ title: String, @ViewBuilder content: () -> Content) -> some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(spacing: 7) {
                Circle().fill(Theme.Palette.primary).frame(width: 7, height: 7)
                Text(title).font(Theme.Font.title).foregroundStyle(Theme.Palette.ink)
            }
            .padding(.leading, 4)

            VStack(alignment: .leading, spacing: Theme.Space.x3) { content() }
                .frame(maxWidth: .infinity, alignment: .leading)
                .clayCard(padding: Theme.Space.x4, lift: 10)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    private func row<Content: View>(_ label: String, @ViewBuilder content: () -> Content) -> some View {
        HStack(spacing: Theme.Space.x3) {
            Text(label).font(.system(size: 12, weight: .semibold, design: .rounded))
                .foregroundStyle(Theme.Palette.inkSoft)
                .frame(width: 76, alignment: .leading)
            content()
            Spacer(minLength: 0)
        }
    }

    private func hint(_ text: String) -> some View {
        Text(text)
            .font(Theme.Font.caption)
            .foregroundStyle(Theme.Palette.inkFaint)
            .lineSpacing(2)
            .fixedSize(horizontal: false, vertical: true)
    }
}
