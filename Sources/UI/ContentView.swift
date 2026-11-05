import SwiftUI
import AppKit

struct ContentView: View {
    @ObservedObject private var engine = Engine.shared

    private var timeFmt: DateFormatter {
        let f = DateFormatter(); f.dateFormat = "HH:mm:ss"; return f
    }

    private var logRows: [LogRow] {
        engine.logs.suffix(40).map { l in
            LogRow(time: timeFmt.string(from: l.time), text: l.text, level: l.level)
        }
    }

    private var gridItems: [AnswerGrid.GridItemModel] {
        if engine.paper.isEmpty {
            return (1...60).map { .init(no: "\($0)", confidence: nil) }
        }
        return engine.paper.map { q in
            .init(no: q.no, confidence: engine.answer(for: q)?.confidence)
        }
    }

    /// 设计预览：SXZ_DEMO=1 时用假题渲染完整界面（不接考试也能看效果）
    private var demoQuestion: ScreenQuestion? {
        guard ProcessInfo.processInfo.environment["SXZ_DEMO"] == "1" else { return nil }
        return ScreenQuestion(
            no: "17", type: "单选题",
            stem: "以下关于 HTTP 状态码的说法，哪一项是正确的？",
            options: [
                ScreenOption(key: "A", text: "200 表示资源已被永久移动"),
                ScreenOption(key: "B", text: "404 表示请求的资源不存在"),
                ScreenOption(key: "C", text: "500 表示客户端参数错误"),
                ScreenOption(key: "D", text: "301 表示服务端内部错误"),
            ]
        )
    }

    private var shownQuestion: ScreenQuestion? { demoQuestion ?? engine.current }

    private var demoAdviceLetters: String? { demoQuestion == nil ? nil : "B" }

    private var progressText: String {
        let solved = engine.answers.count
        guard !engine.paper.isEmpty else { return "整卷未就绪" }
        return "已解 \(solved)/\(engine.paper.count)"
    }

    var body: some View {
        ZStack {
            AppBackground()

            VStack(spacing: 14) {
                topBar
                questionArea
                controls
                gridArea
                logArea
            }
            .padding(18)
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
        }
        .frame(minWidth: 660, minHeight: 760)
        .tint(Theme.Palette.primaryDeep)
        .onAppear {
            engine.loadPaper()
            engine.diagnoseIfNeeded()
            if ProcessInfo.processInfo.environment["SXZ_AUTOSTART"] == "1" {
                engine.start()
            }
            // 设计自检：SXZ_SNAPSHOT=/tmp/x.png 把本窗口渲染成 PNG（不依赖录屏权限）
            if ProcessInfo.processInfo.environment["SXZ_OPEN_SETTINGS"] == "1" {
                DispatchQueue.main.asyncAfter(deadline: .now() + 0.5) { openSettingsWindow() }
            }
            if let path = ProcessInfo.processInfo.environment["SXZ_SNAPSHOT"] {
                DispatchQueue.main.asyncAfter(deadline: .now() + 1.2) {
                    snapshotWindow(to: path)
                    if ProcessInfo.processInfo.environment["SXZ_SNAPSHOT_EXIT"] == "1" {
                        DispatchQueue.main.asyncAfter(deadline: .now() + 0.4) { NSApp.terminate(nil) }
                    }
                }
            }
        }
    }

    // MARK: - 顶栏（品牌 + 状态 + 快捷操作）

    private var topBar: some View {
        HStack(spacing: 12) {
            brandMark

            VStack(alignment: .leading, spacing: 1) {
                Text("SxzSolver")
                    .font(Theme.Font.brand)
                    .foregroundStyle(Theme.Palette.ink)
                Text(isActive ? "正在陪考 · 翻题即推" : "待命中")
                    .font(Theme.Font.caption)
                    .foregroundStyle(Theme.Palette.inkFaint)
            }

            Spacer(minLength: 8)

            StatusPill(state: engine.state)

            Chip(text: "端口 \(Settings.shared.port)", tint: Theme.Palette.inkSoft)

            HStack(spacing: 8) {
                IconButton(systemImage: isActive ? "stop.fill" : "play.fill",
                           help: isActive ? "停止监听" : "开始监听",
                           prominent: !isActive,
                           action: { engine.toggle() })
                IconButton(systemImage: "slider.horizontal.3", help: "设置 ⌘,",
                           action: { openSettingsWindow() })
                IconButton(systemImage: "stethoscope", help: "诊断",
                           action: { engine.diagnose() })
                IconButton(systemImage: "power", help: "退出",
                           action: { NSApp.terminate(nil) })
            }
        }
        .clayCard(padding: 14, lift: 8)
    }

    private var brandMark: some View {
        ZStack {
            RoundedRectangle(cornerRadius: 14, style: .continuous)
                .fill(
                    LinearGradient(colors: [Theme.Palette.primary, Theme.Palette.peach],
                                   startPoint: .topLeading, endPoint: .bottomTrailing)
                )
            Image(systemName: "sparkles")
                .font(.system(size: 16, weight: .bold))
                .foregroundStyle(.white)
        }
        .frame(width: 40, height: 40)
        .overlay(
            RoundedRectangle(cornerRadius: 14, style: .continuous)
                .strokeBorder(Color.white.opacity(0.55), lineWidth: 2)
        )
        .shadow(color: Theme.Palette.primary.opacity(0.35), radius: 8, x: 0, y: 4)
    }

    private var isActive: Bool {
        engine.state == .running || engine.state == .waitingPage
    }

    // MARK: - 题卡

    private var questionArea: some View {
        Group {
            if let q = shownQuestion {
                ScrollView(.vertical, showsIndicators: false) {
                    QuestionCard(
                        no: q.no,
                        type: q.type,
                        score: "",
                        stem: q.stem,
                        options: q.options,
                        suggested: demoQuestion != nil ? ["B"] : Set(engine.advice?.picks.map(\.key) ?? []),
                        confidence: demoQuestion != nil ? .high : engine.advice?.confidence
                    )
                }
            } else {
                emptyState
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .frame(minHeight: 300)
        .clayCard(padding: 0)
    }

    private var emptyState: some View {
        VStack(spacing: 10) {
            ZStack {
                Circle()
                    .fill(Theme.Palette.lilacSoft)
                    .frame(width: 76, height: 76)
                Image(systemName: isActive ? "antenna.radiowaves.left.and.right" : "book.closed")
                    .font(.system(size: 30, weight: .semibold))
                    .foregroundStyle(Theme.Palette.primary)
            }
            Text(isActive ? "等待答题页出现…" : "还没连上考试客户端")
                .font(Theme.Font.title)
                .foregroundStyle(Theme.Palette.ink)
            Text(isActive
                 ? "进考场点「开始答题」，这里会自动出现题目"
                 : "以调试端口启动客户端，然后点右上角 ▶")
                .font(Theme.Font.caption)
                .foregroundStyle(Theme.Palette.inkFaint)
                .multilineTextAlignment(.center)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .padding(Theme.Space.x6)
    }

    // MARK: - 操作区

    private var controls: some View {
        HStack(spacing: 10) {
            ClayButton(title: "抓卷", systemImage: "square.and.arrow.down", kind: .primary,
                       action: { engine.grabPaper() })
            ClayButton(title: engine.solving ? "解题中 \(engine.solved)/\(engine.solveTotal)" : "解题",
                       systemImage: "wand.and.stars", kind: .mint,
                       action: { engine.solvePaper() })
                .disabled(engine.paper.isEmpty || engine.solving)
                .opacity(engine.paper.isEmpty ? 0.5 : 1)
            ClayButton(title: "补推", systemImage: "paperplane.fill", kind: .peach,
                       action: { engine.repush() })
                .disabled(engine.advice == nil)
                .opacity(engine.advice == nil ? 0.5 : 1)

            Spacer(minLength: 8)

            VStack(alignment: .trailing, spacing: 5) {
                HStack(spacing: 6) {
                    if let letters = demoAdviceLetters {
                        Chip(text: "建议 \(letters)", tint: Theme.Palette.high, filled: true)
                    } else if let a = engine.advice {
                        Chip(text: "建议 \(a.letters)", tint: Theme.confidenceColor(a.confidence), filled: true)
                    } else {
                        Chip(text: progressText, tint: Theme.Palette.inkSoft)
                    }
                    if let d = engine.lastUpdate {
                        Chip(text: timeFmt.string(from: d), tint: Theme.Palette.inkFaint)
                    }
                }
                if let m = engine.metrics {
                    Chip(text: "并发 \(m.active)/\(m.adaptiveLimit) · 队列 \(m.queued) · 429×\(m.rateLimited)",
                         tint: Theme.Palette.inkFaint)
                }
            }
        }
        .clayCard(padding: 12, lift: 8)
    }

    // MARK: - 答题卡

    private var gridArea: some View {
        VStack(alignment: .leading, spacing: Theme.Space.x3) {
            HStack(spacing: Theme.Space.x2) {
                Image(systemName: "square.grid.3x3.fill")
                    .font(.system(size: 11, weight: .bold))
                    .foregroundStyle(Theme.Palette.primary)
                Text("答题卡").font(Theme.Font.section).foregroundStyle(Theme.Palette.ink)
                Text(engine.paper.isEmpty ? "整卷未抓取" : "1–25 单选 · 26–45 多选 · 46–60 判断")
                    .font(Theme.Font.caption)
                    .foregroundStyle(Theme.Palette.inkFaint)
                Spacer()
                Text(progressText)
                    .font(Theme.Font.chip)
                    .foregroundStyle(Theme.Palette.inkSoft)
                    .monospacedDigit()
            }
            AnswerGrid(items: gridItems)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .clayCard(padding: Theme.Space.x4, lift: 8)
        .frame(height: 194)
    }

    // MARK: - 日志

    private var logArea: some View {
        VStack(alignment: .leading, spacing: Theme.Space.x2) {
            HStack(spacing: 6) {
                Image(systemName: "text.alignleft")
                    .font(.system(size: 10, weight: .bold))
                    .foregroundStyle(Theme.Palette.inkFaint)
                Text("运行日志").font(Theme.Font.section).foregroundStyle(Theme.Palette.ink)
                Spacer()
            }
            LogPanel(rows: logRows)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .clayCard(padding: Theme.Space.x4, lift: 6)
        .frame(height: 140)
    }
}

// MARK: - 窗口：透明标题栏、可拖动

struct WindowAccessor: NSViewRepresentable {
    func makeNSView(context: Context) -> NSView {
        let v = NSView()
        DispatchQueue.main.async {
            guard let w = v.window else { return }
            w.isOpaque = false
            w.backgroundColor = .clear
            w.titlebarAppearsTransparent = true
            w.titleVisibility = .hidden
            w.styleMask.insert(.fullSizeContentView)
            w.isMovableByWindowBackground = true
            w.setContentSize(NSSize(width: 760, height: 920))
            w.minSize = NSSize(width: 660, height: 780)
            w.center()
        }
        return v
    }
    func updateNSView(_ nsView: NSView, context: Context) {}
}


// MARK: - 设计自检：把窗口画成 PNG

@MainActor
func snapshotWindow(to path: String) {
    let useKey = ProcessInfo.processInfo.environment["SXZ_SNAPSHOT_KEY"] == "1"
    let candidates = NSApp.windows.filter { $0.isVisible && ($0.contentView?.bounds.width ?? 0) > 300 }
    guard let win = useKey ? (NSApp.keyWindow ?? candidates.first) : candidates.max(by: { $0.frame.width < $1.frame.width }),
          let view = win.contentView else { return }
    win.displayIfNeeded()
    let scale = win.backingScaleFactor
    let size = view.bounds.size
    guard let ctx = CGContext(
        data: nil,
        width: Int(size.width * scale),
        height: Int(size.height * scale),
        bitsPerComponent: 8,
        bytesPerRow: 0,
        space: CGColorSpaceCreateDeviceRGB(),
        bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
    ) else { return }
    // NSView 坐标系是左上原点，CGContext 默认左下 → 翻转，否则截图上下颠倒
    ctx.translateBy(x: 0, y: size.height * scale)
    ctx.scaleBy(x: scale, y: -scale)
    if let layer = view.layer {
        layer.render(in: ctx)
    } else {
        view.cacheDisplay(in: view.bounds, to: NSBitmapImageRep(cgImage: ctx.makeImage()!) )
    }
    guard let img = ctx.makeImage() else { return }
    let rep = NSBitmapImageRep(cgImage: img)
    if let data = rep.representation(using: .png, properties: [:]) {
        try? data.write(to: URL(fileURLWithPath: path))
    }
}
