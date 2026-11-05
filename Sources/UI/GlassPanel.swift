import SwiftUI
import AppKit

/// 粘土风表面：厚圆角 + 双层柔和阴影 + 顶部高光 + 2pt 描边。
/// 取代原来的液态玻璃（浅色主题下玻璃会显脏）。
extension View {

    /// 卡片：白底、柔和外阴影、顶部高光
    func clayCard(
        cornerRadius: CGFloat = Theme.Radius.panel,
        padding: CGFloat = Theme.Space.x4,
        tint: Color = Theme.Palette.card,
        lift: CGFloat = 10
    ) -> some View {
        self
            .padding(padding)
            .background {
                RoundedRectangle(cornerRadius: cornerRadius, style: .continuous)
                    .fill(tint)
                    .shadow(color: Theme.Palette.shade.opacity(0.16),
                            radius: lift * 1.9, x: 0, y: lift * 0.8)
                    .shadow(color: Color.white.opacity(0.9), radius: 2, x: 0, y: -1)
            }
            .overlay {
                RoundedRectangle(cornerRadius: cornerRadius, style: .continuous)
                    .strokeBorder(Theme.Palette.edge, lineWidth: 2)
            }
            .overlay {
                RoundedRectangle(cornerRadius: cornerRadius, style: .continuous)
                    .fill(
                        LinearGradient(
                            colors: [Color.white.opacity(0.85), Color.white.opacity(0)],
                            startPoint: .top, endPoint: .center
                        )
                    )
                    .allowsHitTesting(false)
            }
            .clipShape(RoundedRectangle(cornerRadius: cornerRadius, style: .continuous))
    }

    /// 内嵌凹槽：比卡片浅一档的底，用来放答题卡 / 日志
    func clayInset(
        cornerRadius: CGFloat = Theme.Radius.inner,
        padding: CGFloat = Theme.Space.x3,
        tint: Color = Theme.Palette.cardSoft
    ) -> some View {
        self
            .padding(padding)
            .background {
                RoundedRectangle(cornerRadius: cornerRadius, style: .continuous).fill(tint)
            }
            .overlay {
                RoundedRectangle(cornerRadius: cornerRadius, style: .continuous)
                    .strokeBorder(Theme.Palette.edge, lineWidth: 2)
            }
            .clipShape(RoundedRectangle(cornerRadius: cornerRadius, style: .continuous))
    }
}

/// 按下回弹（scale 0.96），不需要改布局
struct ClayPressStyle: ButtonStyle {
    var scale: CGFloat = 0.96
    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .scaleEffect(configuration.isPressed ? scale : 1)
            .animation(Theme.Motion.quick, value: configuration.isPressed)
    }
}
