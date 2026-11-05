import SwiftUI
import AppKit

// MARK: - 色值工具

extension Color {
    init(hex: UInt32, alpha: Double = 1) {
        self.init(
            .sRGB,
            red: Double((hex >> 16) & 0xFF) / 255,
            green: Double((hex >> 8) & 0xFF) / 255,
            blue: Double(hex & 0xFF) / 255,
            opacity: alpha
        )
    }
}

/// 设计令牌：卡通粘土风（claymorphism）· 温柔浅色
///
/// 参考 ui-ux-pro-max `claymorphism`：柔和 3D、大圆角、厚描边、双层阴影、粉彩；
/// 配色偏"柔和奶油 + 淡紫"，不用系统深色玻璃。
enum Theme {

    // MARK: - 间距（4 的倍数，只用这几档）
    enum Space {
        static let x1: CGFloat = 4
        static let x2: CGFloat = 8
        static let x3: CGFloat = 12
        static let x4: CGFloat = 16
        static let x6: CGFloat = 24
        static let x8: CGFloat = 32
    }

    // MARK: - 圆角（粘土：外大内小，同心）
    enum Radius {
        static let panel: CGFloat = 26
        static let inner: CGFloat = 16
        static let chip: CGFloat = 12
        static let button: CGFloat = 18
        static let pill: CGFloat = 999
    }

    // MARK: - 颜色
    enum Palette {
        // 墨色（在白色卡片上对比度 > 7:1）
        static let ink = Color(hex: 0x3A3355)
        static let inkSoft = Color(hex: 0x6A6386)
        static let inkFaint = Color(hex: 0x9A93B4)

        // 画布 / 卡片
        static let canvasA = Color(hex: 0xFFF8F2)
        static let canvasB = Color(hex: 0xF2F0FF)
        static let card = Color.white
        static let cardSoft = Color(hex: 0xFBF8FF)
        static let edge = Color(hex: 0xEDE5FB)
        static let edgeStrong = Color(hex: 0xDDD2F5)
        static let shade = Color(hex: 0x8B7BF7)

        // 主色（按钮填充用深一档，保证白字对比度）
        static let primary = Color(hex: 0x8B7BF7)
        static let primaryDeep = Color(hex: 0x6E5AE6)
        static let lilacSoft = Color(hex: 0xEFE9FF)

        // 辅助粉彩
        static let mint = Color(hex: 0x74DDB4)
        static let mintSoft = Color(hex: 0xE4FBF2)
        static let peach = Color(hex: 0xFFB59B)
        static let peachSoft = Color(hex: 0xFFF0EA)
        static let butter = Color(hex: 0xFFD37A)
        static let butterSoft = Color(hex: 0xFFF7E2)
        static let sky = Color(hex: 0x8FD3FF)
        static let skySoft = Color(hex: 0xE9F6FF)
        static let rose = Color(hex: 0xFF93A8)
        static let roseSoft = Color(hex: 0xFFEDF1)

        // 状态色（饱和适中，配 Soft 底）
        static let high = Color(hex: 0x1FA971)
        static let medium = Color(hex: 0xD9861B)
        static let low = Color(hex: 0xD94C5C)
        static let idle = Color(hex: 0x9A93B4)
    }

    static func confidenceColor(_ c: Confidence) -> Color {
        switch c {
        case .high: return Palette.high
        case .medium: return Palette.medium
        case .low: return Palette.low
        }
    }

    static func confidenceSoft(_ c: Confidence) -> Color {
        switch c {
        case .high: return Palette.mintSoft
        case .medium: return Palette.butterSoft
        case .low: return Palette.roseSoft
        }
    }

    // MARK: - 字体（圆体，卡通感；不引入外部字体文件）
    enum Font {
        static let brand = SwiftUI.Font.system(size: 21, weight: .bold, design: .rounded)
        static let title = SwiftUI.Font.system(size: 18, weight: .bold, design: .rounded)
        static let section = SwiftUI.Font.system(size: 13, weight: .semibold, design: .rounded)
        static let stem = SwiftUI.Font.system(size: 15, weight: .medium, design: .rounded)
        static let option = SwiftUI.Font.system(size: 14, weight: .regular, design: .rounded)
        static let chip = SwiftUI.Font.system(size: 11.5, weight: .semibold, design: .rounded)
        static let caption = SwiftUI.Font.system(size: 11, weight: .medium, design: .rounded)
        static let mono = SwiftUI.Font.system(size: 11, design: .monospaced)
        static let button = SwiftUI.Font.system(size: 13, weight: .bold, design: .rounded)
    }

    // MARK: - 动效（弹一点，但不飘）
    enum Motion {
        static let standard = Animation.spring(response: 0.38, dampingFraction: 0.72)
        static let quick = Animation.spring(response: 0.24, dampingFraction: 0.78)
        static let bouncy = Animation.spring(response: 0.46, dampingFraction: 0.62)
    }
}

// MARK: - 背景：奶油渐变 + 三团柔光 + 圆点网格

struct AppBackground: View {
    var body: some View {
        ZStack {
            LinearGradient(
                colors: [Theme.Palette.canvasA, Theme.Palette.canvasB],
                startPoint: .topLeading,
                endPoint: .bottomTrailing
            )

            Circle()
                .fill(Theme.Palette.peach.opacity(0.30))
                .frame(width: 420, height: 420)
                .blur(radius: 90)
                .offset(x: -230, y: -210)

            Circle()
                .fill(Theme.Palette.sky.opacity(0.26))
                .frame(width: 380, height: 380)
                .blur(radius: 90)
                .offset(x: 260, y: -120)

            Circle()
                .fill(Theme.Palette.mint.opacity(0.22))
                .frame(width: 460, height: 460)
                .blur(radius: 110)
                .offset(x: 180, y: 320)

            DotGrid()
                .opacity(0.5)
        }
        .ignoresSafeArea()
    }
}

/// 极淡圆点网格，给浅色背景一点质感
struct DotGrid: View {
    var body: some View {
        Canvas { ctx, size in
            let step: CGFloat = 22
            let dot: CGFloat = 1.6
            var y: CGFloat = step / 2
            while y < size.height {
                var x: CGFloat = step / 2
                while x < size.width {
                    ctx.fill(
                        Path(ellipseIn: CGRect(x: x, y: y, width: dot, height: dot)),
                        with: .color(Theme.Palette.shade.opacity(0.13))
                    )
                    x += step
                }
                y += step
            }
        }
        .allowsHitTesting(false)
    }
}
