import SwiftUI

/// YUV.AI "Neon Studio" (v5): a black studio lit by cyan and violet. The gradient is an accent, never a background.
enum Neon {
    static let background = Color(hex: 0x08080C)
    static let panel = Color(hex: 0x14141B)
    static let panelRaised = Color(hex: 0x1D1D26)
    static let violet = Color(hex: 0x4645AA)
    static let violetBright = Color(hex: 0x7A6BFF)
    static let cyan = Color(hex: 0x17BCCF)
    static let cyanText = Color(hex: 0x5DE1EE)
    static let secondary = Color(hex: 0xB9B9C9)
    static let gradient = LinearGradient(colors: [cyan, violetBright], startPoint: .leading, endPoint: .trailing)

    static let isHebrew = Bundle.main.preferredLocalizations.first?.hasPrefix("he") ?? false

    static func display(_ size: CGFloat) -> Font {
        .custom(isHebrew ? "Assistant-Bold" : "InterTight-Medium", size: size, relativeTo: .largeTitle)
    }
    static func text(_ size: CGFloat, strong: Bool = false) -> Font {
        let name = isHebrew ? (strong ? "Assistant-Bold" : "Assistant-Medium") : (strong ? "InterTight-SemiBold" : "InterTight-Medium")
        return .custom(name, size: size, relativeTo: .body)
    }
}

extension Color {
    init(hex: UInt32) {
        self.init(.sRGB, red: Double(hex >> 16 & 0xFF) / 255, green: Double(hex >> 8 & 0xFF) / 255, blue: Double(hex & 0xFF) / 255)
    }
}

struct StudioBackdrop: View {
    var body: some View {
        GeometryReader { proxy in
            let reach = max(proxy.size.width, proxy.size.height)
            ZStack {
                Neon.background
                RadialGradient(colors: [Neon.violet.opacity(0.42), .clear], center: UnitPoint(x: 0.15, y: 0), startRadius: 0, endRadius: reach * 0.75)
                RadialGradient(colors: [Neon.cyan.opacity(0.16), .clear], center: UnitPoint(x: 1, y: 1), startRadius: 0, endRadius: reach * 0.6)
            }
        }
        .ignoresSafeArea()
        .accessibilityHidden(true)
    }
}

/// The one main button of a screen: a white pill in front of a slowly turning neon ring.
struct NeonPill: ButtonStyle {
    var ring = true
    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .font(Neon.text(17, strong: true))
            .foregroundStyle(.black)
            .padding(.horizontal, 26)
            .frame(minHeight: 50)
            .background(Capsule().fill(.white))
            .background { if ring { TurningRing().blur(radius: 6).padding(-4) } }
            .scaleEffect(configuration.isPressed ? 0.96 : 1)
            .animation(.spring(duration: 0.25), value: configuration.isPressed)
    }
}

/// A neon outline whose light travels around the pill, one turn every 5 seconds.
struct TurningRing: View {
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    var body: some View {
        TimelineView(.animation(minimumInterval: 1 / 30, paused: reduceMotion)) { context in
            let turn = context.date.timeIntervalSinceReferenceDate.truncatingRemainder(dividingBy: 5) / 5
            Capsule().strokeBorder(
                AngularGradient(colors: [Neon.cyan, Neon.violet, Neon.violetBright, Neon.violet, Neon.cyan], center: .center,
                                angle: .degrees(reduceMotion ? 0 : turn * 360)), lineWidth: 7)
        }
        .accessibilityHidden(true)
    }
}

extension View {
    /// Liquid Glass where the system has it, dark blurred glass before that.
    @ViewBuilder func neonGlass(_ radius: CGFloat) -> some View {
        let shape = RoundedRectangle(cornerRadius: radius, style: .continuous)
        if #available(iOS 26, *) {
            // The dark layer keeps white text readable over a bright sky.
            background(Neon.panel.opacity(0.62), in: shape).glassEffect(.regular.tint(Neon.panel.opacity(0.5)), in: shape)
        } else {
            background(Neon.panel.opacity(0.62), in: shape).background(.ultraThinMaterial, in: shape).overlay(shape.strokeBorder(.white.opacity(0.1)))
        }
    }
}
