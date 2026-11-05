import SwiftUI
import AppKit

@main
struct SxzSolverApp: App {
    @NSApplicationDelegateAdaptor(AppDelegate.self) private var delegate

    var body: some Scene {
        WindowGroup {
            ContentView()
                .background(WindowAccessor())
                .preferredColorScheme(.light)
        }
        .windowStyle(.hiddenTitleBar)
        .defaultSize(width: 760, height: 920)
        .commands {
            CommandGroup(replacing: .newItem) {}
            CommandGroup(after: .appInfo) {
                Button("诊断") { Engine.shared.diagnose() }
                    .keyboardShortcut("d", modifiers: [.command, .shift])
            }
        }

        SwiftUI.Settings {
            SettingsView()
        }

        MenuBarExtra {
            MenuBarView()
        } label: {
            Image(systemName: "shield.lefthalf.filled")
        }
        .menuBarExtraStyle(.window)
    }
}

/// 菜单栏弹窗：状态 + 当前建议 + 快捷操作
struct MenuBarView: View {
    @ObservedObject private var engine = Engine.shared

    var body: some View {
        VStack(alignment: .leading, spacing: Theme.Space.x3) {
            HStack(spacing: Theme.Space.x2) {
                StatusPill(state: engine.state)
                Spacer()
                Text("\(Settings.shared.port)")
                    .font(Theme.Font.mono)
                    .foregroundStyle(.secondary)
            }

            if let a = engine.advice {
                VStack(alignment: .leading, spacing: Theme.Space.x1) {
                    Text("第 \(a.question.no) 题 → \(a.letters)")
                        .font(.system(size: 15, weight: .semibold))
                        .monospacedDigit()
                    ForEach(a.picks, id: \.key) { p in
                        Text("\(p.key). \(String(p.text.prefix(28)))")
                            .font(Theme.Font.caption)
                            .foregroundStyle(.secondary)
                    }
                    Text("置信 \(a.confidence.label)")
                        .font(Theme.Font.caption)
                        .foregroundStyle(Theme.confidenceColor(a.confidence))
                }
                .frame(maxWidth: .infinity, alignment: .leading)
            } else {
                Text(engine.current == nil ? "尚无题目" : "已读到题目，等待作答")
                    .font(Theme.Font.caption)
                    .foregroundStyle(.secondary)
            }

            Divider()

            HStack(spacing: Theme.Space.x2) {
                Button(engine.state == .idle || engine.state == .stopped ? "开始" : "停止") {
                    engine.toggle()
                }
                .buttonStyle(.borderedProminent)
                .controlSize(.small)
                Button("设置") { openSettingsWindow() }
                    .buttonStyle(.bordered)
                    .controlSize(.small)
                Spacer()
                Button("退出") { NSApp.terminate(nil) }
                    .buttonStyle(.borderless)
                    .controlSize(.small)
            }
        }
        .padding(Theme.Space.x4)
        .frame(width: 272)
        .background(
            ZStack {
                Theme.Palette.canvasA
                Circle().fill(Theme.Palette.peach.opacity(0.22)).frame(width: 200, height: 200)
                    .blur(radius: 60).offset(x: -90, y: -70)
            }
        )
        .preferredColorScheme(.light)
    }
}

@MainActor func openSettingsWindow() {
    NSApp.activate(ignoringOtherApps: true)
    SettingsWindow.shared.show()
}

/// 自建设置窗口：托管 SwiftUI 视图，行为可控
@MainActor
final class SettingsWindow {
    static let shared = SettingsWindow()
    private var window: NSWindow?

    func show() {
        if let w = window {
            w.makeKeyAndOrderFront(nil)
            return
        }
        let host = NSHostingController(rootView: SettingsView())
        let w = NSWindow(contentViewController: host)
        w.title = "SxzSolver 设置"
        w.styleMask = [.titled, .closable, .miniaturizable, .fullSizeContentView]
        w.titlebarAppearsTransparent = true
        w.isReleasedWhenClosed = false
        w.backgroundColor = .clear
        w.isOpaque = false
        w.center()
        w.setContentSize(NSSize(width: 520, height: 640))
        w.makeKeyAndOrderFront(nil)
        window = w
    }
}

final class AppDelegate: NSObject, NSApplicationDelegate {
    func applicationDidFinishLaunching(_ notification: Notification) {
        NSApp.setActivationPolicy(.regular)
        NSApp.activate(ignoringOtherApps: true)

        // 调试用：SXZ_SHOW_SETTINGS=1 启动时直接打开设置窗
        if ProcessInfo.processInfo.environment["SXZ_SHOW_SETTINGS"] == "1" {
            Task { @MainActor in
                try? await Task.sleep(nanoseconds: 800_000_000)
                openSettingsWindow()
            }
        }
    }

    func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool {
        false
    }

    func applicationWillTerminate(_ notification: Notification) {
        Settings.shared.flush()
    }
}
