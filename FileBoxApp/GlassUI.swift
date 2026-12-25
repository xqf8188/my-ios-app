import SwiftUI

// 液态玻璃风格（布局不变，只换材质与背景）
struct LiquidGlassBackground: View {
    @Environment(\.colorScheme) private var scheme
    var body: some View {
        ZStack {
            LinearGradient(
                colors: scheme == .dark
                    ? [Color(red: 0.05, green: 0.07, blue: 0.16), Color(red: 0.10, green: 0.05, blue: 0.22), Color.black]
                    : [Color(red: 0.85, green: 0.92, blue: 1.0), Color(red: 0.92, green: 0.88, blue: 1.0), Color(red: 0.88, green: 0.98, blue: 0.95)],
                startPoint: .topLeading, endPoint: .bottomTrailing)
            Circle().fill(Color.blue.opacity(scheme == .dark ? 0.35 : 0.28))
                .frame(width: 320, height: 320).blur(radius: 70)
                .offset(x: -120, y: -260)
            Circle().fill(Color.purple.opacity(scheme == .dark ? 0.32 : 0.24))
                .frame(width: 300, height: 300).blur(radius: 80)
                .offset(x: 140, y: -60)
            Circle().fill(Color.teal.opacity(scheme == .dark ? 0.28 : 0.22))
                .frame(width: 280, height: 280).blur(radius: 80)
                .offset(x: -80, y: 280)
        }
        .ignoresSafeArea()
    }
}

struct GlassCardModifier: ViewModifier {
    var cornerRadius: CGFloat = 18
    func body(content: Content) -> some View {
        if #available(iOS 26.0, *) {
            content.glassEffect(.regular, in: RoundedRectangle(cornerRadius: cornerRadius))
        } else {
            content
                .background(.ultraThinMaterial, in: RoundedRectangle(cornerRadius: cornerRadius))
                .overlay {
                    RoundedRectangle(cornerRadius: cornerRadius)
                        .strokeBorder(LinearGradient(colors: [.white.opacity(0.55), .white.opacity(0.08)],
                                                     startPoint: .topLeading, endPoint: .bottomTrailing),
                                      lineWidth: 1)
                }
                .shadow(color: .black.opacity(0.08), radius: 12, y: 4)
        }
    }
}

extension View {
    func liquidGlassBackground() -> some View {
        background { LiquidGlassBackground() }
    }
    func glassCard(cornerRadius: CGFloat = 18) -> some View {
        modifier(GlassCardModifier(cornerRadius: cornerRadius))
    }
    func glassList() -> some View {
        scrollContentBackground(.hidden)
            .liquidGlassBackground()
    }
}
