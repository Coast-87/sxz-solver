import SwiftUI

// MARK: - 状态点

struct StatusDot: View {
    var color: Color
    var breathing: Bool = false
    @State private var phase: CGFloat = 0

    var body: some View {
        Circle()
            .fill(color)
            .frame(width: 9, height: 9)
            .overlay(Circle().strokeBorder(Color.white.opacity(0.9), lineWidth: 1.5))
            .background(
                Circle()
                    .fill(color.opacity(breathing ? 0.28 : 0))
                    .scaleEffect(1 + phase * 1.9)
                    .opacity(Double(1 - phase))
            )
            .onAppear {
                guard breathing else { return }
                withAnimation(.easeOut(duration: 1.7).repeatForever(autoreverses: false)) {
                    phase = 1
                }
            }
    }
}

// MARK: - 小胶囊

struct Chip: View {
    var text: String
    var tint: Color = Theme.Palette.inkSoft
    var filled: Bool = false

    var body: some View {
        Text(text)
            .font(Theme.Font.chip)
            .monospacedDigit()
            .foregroundStyle(filled ? .white : Theme.Palette.ink)
            .padding(.horizontal, Theme.Space.x2 + 2)
            .padding(.vertical, 4)
            .background(
                Capsule().fill(filled ? tint : tint.opacity(0.16))
            )
            .overlay(
                Capsule().strokeBorder(filled ? Color.white.opacity(0.4) : tint.opacity(0.45), lineWidth: 1.5)
            )
    }
}

// MARK: - 状态胶囊

struct StatusPill: View {
    var state: EngineState

    private var color: Color {
        switch state {
        case .idle, .stopped: return Theme.Palette.idle
        case .waitingPage: return Theme.Palette.medium
        case .running: return Theme.Palette.high
        case .failed: return Theme.Palette.low
        }
    }

    private var breathing: Bool {
        if case .waitingPage = state { return true }
        return false
    }

    var body: some View {
        HStack(spacing: Theme.Space.x2) {
            StatusDot(color: color, breathing: breathing)
            Text(state.label)
                .font(Theme.Font.chip)
                .foregroundStyle(Theme.Palette.ink)
        }
        .padding(.horizontal, Theme.Space.x3)
        .padding(.vertical, 6)
        .background(Capsule().fill(color.opacity(0.16)))
        .overlay(Capsule().strokeBorder(color.opacity(0.38), lineWidth: 1.5))
    }
}

// MARK: - 选项行

enum OptionState {
    case normal
    case suggested      // 建议答案
    case ambiguous      // 歧义候选
    case dimmed
}

struct OptionRow: View {
    var letter: String
    var text: String
    var state: OptionState

    private var isSuggested: Bool { state == .suggested }
    private var isDimmed: Bool { state == .dimmed }

    var body: some View {
        HStack(alignment: .top, spacing: Theme.Space.x3) {
            Text(letter)
                .font(.system(size: 12.5, weight: .bold, design: .rounded))
                .monospacedDigit()
                .foregroundStyle(isSuggested ? .white : Theme.Palette.primaryDeep)
                .frame(width: 26, height: 26)
                .background(
                    Circle().fill(isSuggested ? Theme.Palette.primaryDeep : Theme.Palette.lilacSoft)
                )
                .overlay(Circle().strokeBorder(Color.white.opacity(isSuggested ? 0.45 : 0.9), lineWidth: 1.5))

            Text(text)
                .font(Theme.Font.option)
                .fontWeight(isSuggested ? .semibold : .regular)
                .foregroundStyle(isDimmed ? Theme.Palette.inkFaint : Theme.Palette.ink)
                .lineSpacing(3)
                .fixedSize(horizontal: false, vertical: true)
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(.top, 3)
        }
        .padding(.horizontal, Theme.Space.x3)
        .padding(.vertical, Theme.Space.x2 + 2)
        .background(
            RoundedRectangle(cornerRadius: Theme.Radius.inner, style: .continuous)
                .fill(isSuggested ? Theme.Palette.lilacSoft : Theme.Palette.cardSoft)
        )
        .overlay(
            RoundedRectangle(cornerRadius: Theme.Radius.inner, style: .continuous)
                .strokeBorder(isSuggested ? Theme.Palette.primary.opacity(0.55) : Theme.Palette.edge,
                              lineWidth: 2)
        )
        .shadow(color: isSuggested ? Theme.Palette.primary.opacity(0.18) : .clear, radius: 8, x: 0, y: 3)
        .fixedSize(horizontal: false, vertical: true)
    }
}

// MARK: - 题卡

struct QuestionCard: View {
    var no: String
    var type: String
    var score: String
    var stem: String
    var options: [ScreenOption]
    var suggested: Set<String>
    var confidence: Confidence?

    var body: some View {
        VStack(alignment: .leading, spacing: Theme.Space.x4) {
            HStack(spacing: Theme.Space.x2) {
                HStack(spacing: 6) {
                    Image(systemName: "number")
                        .font(.system(size: 10, weight: .bold))
                    Text(no)
                        .font(.system(size: 13, weight: .bold, design: .rounded))
                        .monospacedDigit()
                }
                .foregroundStyle(.white)
                .padding(.horizontal, Theme.Space.x3)
                .padding(.vertical, 6)
                .background(
                    Capsule().fill(
                        LinearGradient(colors: [Theme.Palette.primary, Theme.Palette.primaryDeep],
                                       startPoint: .topLeading, endPoint: .bottomTrailing)
                    )
                )
                .overlay(Capsule().strokeBorder(Color.white.opacity(0.4), lineWidth: 1.5))

                Chip(text: type, tint: Theme.Palette.sky)
                if !score.isEmpty { Chip(text: "\(score) 分", tint: Theme.Palette.butter) }

                Spacer()

                if let c = confidence {
                    Chip(text: "\(c.label)置信",
                         tint: Theme.confidenceColor(c),
                         filled: true)
                }
            }

            Text(stem)
                .font(Theme.Font.stem)
                .lineSpacing(5)
                .foregroundStyle(Theme.Palette.ink)
                .fixedSize(horizontal: false, vertical: true)

            VStack(spacing: Theme.Space.x2) {
                ForEach(options, id: \.key) { opt in
                    OptionRow(
                        letter: opt.key,
                        text: opt.text,
                        state: suggested.contains(opt.key) ? .suggested : .normal
                    )
                }
            }
            .fixedSize(horizontal: false, vertical: true)

            Spacer(minLength: 0)
        }
        .padding(Theme.Space.x6)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
    }
}

// MARK: - 答题卡网格

struct AnswerGrid: View {
    var items: [GridItemModel]
    var onTap: ((String) -> Void)? = nil

    struct GridItemModel: Identifiable {
        var id: String { no }
        var no: String
        var confidence: Confidence?
    }

    private let cols = Array(repeating: GridItem(.adaptive(minimum: 36, maximum: 42), spacing: 9), count: 1)

    var body: some View {
        LazyVGrid(columns: cols, spacing: 9) {
            ForEach(items) { it in
                GridCell(item: it, onTap: onTap)
            }
        }
    }
}

private struct GridCell: View {
    var item: AnswerGrid.GridItemModel
    var onTap: ((String) -> Void)?
    @State private var hover = false

    var body: some View {
        Button {
            onTap?(item.no)
        } label: {
            Text(item.no)
                .font(.system(size: 11.5, weight: .bold, design: .rounded))
                .monospacedDigit()
                .foregroundStyle(item.confidence == nil ? Theme.Palette.inkFaint : Theme.Palette.ink)
                .frame(width: 34, height: 26)
                .background(
                    RoundedRectangle(cornerRadius: 10, style: .continuous)
                        .fill(background)
                )
                .overlay(
                    RoundedRectangle(cornerRadius: 10, style: .continuous)
                        .strokeBorder(stroke, lineWidth: 2)
                )
                .shadow(color: item.confidence == nil ? .clear : shadowColor,
                        radius: hover ? 7 : 4, x: 0, y: 2)
                .scaleEffect(hover ? 1.08 : 1)
                .animation(Theme.Motion.quick, value: hover)
        }
        .buttonStyle(.plain)
        .onHover { hover = $0 }
    }

    private var background: Color {
        guard let c = item.confidence else { return Theme.Palette.cardSoft }
        return Theme.confidenceSoft(c)
    }

    private var stroke: Color {
        guard let c = item.confidence else { return Theme.Palette.edge }
        return Theme.confidenceColor(c).opacity(0.45)
    }

    private var shadowColor: Color {
        guard let c = item.confidence else { return .clear }
        return Theme.confidenceColor(c).opacity(0.25)
    }
}

// MARK: - 日志

struct LogRow: Identifiable {
    let id = UUID()
    let time: String
    let text: String
    var level: LogLine.Level = .info

    var color: Color {
        switch level {
        case .info: return Theme.Palette.inkSoft
        case .ok: return Theme.Palette.high
        case .warn: return Theme.Palette.medium
        case .error: return Theme.Palette.low
        }
    }
}

struct LogPanel: View {
    var rows: [LogRow]

    var body: some View {
        ScrollView(.vertical, showsIndicators: false) {
            VStack(alignment: .leading, spacing: 3) {
                ForEach(rows) { r in
                    HStack(alignment: .top, spacing: Theme.Space.x3) {
                        Text(r.time)
                            .font(Theme.Font.mono)
                            .foregroundStyle(Theme.Palette.inkFaint)
                            .monospacedDigit()
                        Text(r.text)
                            .font(Theme.Font.mono)
                            .foregroundStyle(r.color)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(.vertical, 2)
        }
    }
}

// MARK: - 按钮

struct ClayButton: View {
    enum Kind { case primary, mint, peach, ghost }

    var title: String
    var systemImage: String? = nil
    var kind: Kind = .ghost
    var action: () -> Void

    var body: some View {
        Button(action: action) {
            HStack(spacing: 7) {
                if let s = systemImage {
                    Image(systemName: s).font(.system(size: 12, weight: .bold))
                }
                Text(title).font(Theme.Font.button)
            }
            .foregroundStyle(textColor)
            .padding(.horizontal, Theme.Space.x4 + 2)
            .padding(.vertical, 11)
            .background(
                Capsule().fill(fill)
            )
            .overlay(
                Capsule().strokeBorder(borderColor, lineWidth: 2)
            )
            .overlay(alignment: .top) {
                Capsule()
                    .fill(Color.white.opacity(kind == .ghost ? 0.9 : 0.32))
                    .frame(height: 6)
                    .padding(.horizontal, 14)
                    .padding(.top, 3)
                    .blur(radius: 1)
                    .allowsHitTesting(false)
            }
            .shadow(color: shadowColor, radius: 9, x: 0, y: 4)
        }
        .buttonStyle(ClayPressStyle())
    }

    private var fill: Color {
        switch kind {
        case .primary: return Theme.Palette.primaryDeep
        case .mint: return Theme.Palette.mint
        case .peach: return Theme.Palette.peach
        case .ghost: return Theme.Palette.card
        }
    }

    private var textColor: Color {
        switch kind {
        case .primary: return .white
        case .mint, .peach: return Theme.Palette.ink
        case .ghost: return Theme.Palette.ink
        }
    }

    private var borderColor: Color {
        switch kind {
        case .primary: return Color.white.opacity(0.45)
        case .mint: return Color.white.opacity(0.65)
        case .peach: return Color.white.opacity(0.65)
        case .ghost: return Theme.Palette.edgeStrong
        }
    }

    private var shadowColor: Color {
        switch kind {
        case .primary: return Theme.Palette.primaryDeep.opacity(0.35)
        case .mint: return Theme.Palette.mint.opacity(0.5)
        case .peach: return Theme.Palette.peach.opacity(0.5)
        case .ghost: return Theme.Palette.shade.opacity(0.12)
        }
    }
}

struct IconButton: View {
    var systemImage: String
    var help: String = ""
    var prominent: Bool = false
    var action: () -> Void

    var body: some View {
        Button(action: action) {
            Image(systemName: systemImage)
                .font(.system(size: 12.5, weight: .bold))
                .foregroundStyle(prominent ? .white : Theme.Palette.inkSoft)
                .frame(width: 36, height: 36)
                .background(
                    Circle().fill(prominent ? Theme.Palette.primaryDeep : Theme.Palette.card)
                )
                .overlay(
                    Circle().strokeBorder(prominent ? Color.white.opacity(0.45) : Theme.Palette.edgeStrong,
                                          lineWidth: 2)
                )
                .shadow(color: prominent
                        ? Theme.Palette.primaryDeep.opacity(0.35)
                        : Theme.Palette.shade.opacity(0.10),
                        radius: 7, x: 0, y: 3)
        }
        .buttonStyle(ClayPressStyle(scale: 0.93))
        .help(help)
    }
}
