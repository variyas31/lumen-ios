import SwiftUI
import LumenCore
import LumenDesign

// SwiftUI bridges for the generated tokens. Views use `Theme.*`, never literal colours or sizes.
// Direction ("Lumen: every story, split into its sources"): cool fog canvas, indigo ink, the
// brand accent blue, and the brand's dawn orange ("lamp") used at most once per screen (the
// Catch me up button, the deck's Save stamp, the finish ring). The memorable element is the
// Coverage Spectrum: one coloured band per outlet. See docs/DESIGN_SYSTEM.md.

extension AdaptiveColor {
    var color: Color {
        Color(uiColor: UIColor { traits in
            let c = traits.userInterfaceStyle == .dark ? dark : light
            return UIColor(red: c.r, green: c.g, blue: c.b, alpha: c.a)
        })
    }
}

enum Theme {
    typealias P = Tokens.Palette
    static let canvas = P.canvas.color
    static let surface = P.surface.color
    static let surfaceRaised = P.surfaceRaised.color
    static let ink = P.ink.color
    static let inkSecondary = P.inkSecondary.color
    static let inkTertiary = P.inkTertiary.color
    static let hairline = P.hairline.color
    static let scrim = P.scrim.color
    static let accent = P.accent.color
    static let onAccent = P.onAccent.color
    static let lamp = P.lamp.color
    static let onLamp = P.onLamp.color
    static let breaking = P.breaking.color

    static func topic(_ t: Topic?) -> Color {
        guard let t, let c = Tokens.topic[t.rawValue] else { return accent }
        return c.color
    }

    static func claim(_ k: ClaimKind) -> (color: Color, symbol: String) {
        let s = Tokens.claim[k.rawValue]!
        return (s.color.color, s.symbol)
    }

    /// Band colour for the n-th outlet in a story's Coverage Spectrum (wraps after 8).
    static func spectrum(_ index: Int) -> Color {
        let all = Tokens.spectrum
        return all[((index % all.count) + all.count) % all.count].color
    }
}

extension Tokens.TypeStyle {
    var swiftUITextStyle: Font.TextStyle {
        switch textStyle {
        case "largeTitle": .largeTitle
        case "title": .title
        case "title3": .title3
        case "subheadline": .subheadline
        case "footnote": .footnote
        case "caption": .caption
        default: .body
        }
    }
    var fontWeight: Font.Weight {
        switch weight {
        case "heavy": .heavy
        case "bold": .bold
        case "semibold": .semibold
        case "medium": .medium
        default: .regular
        }
    }
    var fontDesign: Font.Design {
        switch design {
        case .serif: .serif          // New York
        case .monospaced: .monospaced
        case .rounded: .rounded
        case .default: .default
        }
    }
    var fontWidth: Font.Width {
        switch width {
        case .condensed: .condensed
        case .compressed: .compressed
        case .expanded: .expanded
        case .standard: .standard
        }
    }
    func font(scale: CGFloat = 1) -> Font {
        var f = Font.system(size: size * scale, weight: fontWeight, design: fontDesign).width(fontWidth)
        if monospacedDigits { f = f.monospacedDigit() }
        return f
    }
}

struct TokenText: ViewModifier {
    let style: Tokens.TypeStyle
    @ScaledMetric private var scale: CGFloat = 1
    init(_ style: Tokens.TypeStyle) {
        self.style = style
        _scale = ScaledMetric(wrappedValue: 1, relativeTo: style.swiftUITextStyle)
    }
    func body(content: Content) -> some View {
        content
            .font(style.font(scale: scale))
            .tracking(style.tracking)
            .lineSpacing(style.size * scale * (style.leading - 1))
            .textCase(style.uppercase ? .uppercase : nil)
    }
}

extension View {
    func textStyle(_ style: Tokens.TypeStyle) -> some View { modifier(TokenText(style)) }
}

/// Motion that respects Reduce Motion: springs become short cross-fades.
enum Motion {
    static func spring(_ spec: Tokens.SpringSpec, reduceMotion: Bool) -> Animation {
        reduceMotion ? .easeInOut(duration: Tokens.Motion.reducedMotionFade)
                     : .spring(response: spec.response, dampingFraction: spec.dampingFraction)
    }
}

// MARK: - Surfaces

/// The one card shape in the app: continuous 28-pt corners, surface fill, ink-tinted shadow in
/// light mode, tone separation (no shadow) in dark mode.
struct LumenCard: ViewModifier {
    var radius: Double = Tokens.Radius.lg
    var elevation: Tokens.ShadowSpec = Tokens.Elevation.card
    @Environment(\.colorScheme) private var scheme
    func body(content: Content) -> some View {
        content
            .background(Theme.surface, in: .rect(cornerRadius: radius, style: .continuous))
            .clipShape(.rect(cornerRadius: radius, style: .continuous))
            .shadow(color: scheme == .dark ? .clear : Theme.ink.opacity(elevation.opacity),
                    radius: elevation.blur / 2, y: elevation.y)
    }
}

extension View {
    func lumenCard(radius: Double = Tokens.Radius.lg, elevation: Tokens.ShadowSpec = Tokens.Elevation.card) -> some View {
        modifier(LumenCard(radius: radius, elevation: elevation))
    }
}

// MARK: - Button styles

/// Lamp: the brand's dawn-orange button. At most one per screen (Catch me up, Get started).
/// Squashes slightly on press so the tap feels physical.
struct LampButtonStyle: ButtonStyle {
    var compact = false
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.isEnabled) private var enabled
    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .textStyle(Tokens.Typography.label)
            .foregroundStyle(Theme.onLamp)
            .padding(.horizontal, compact ? Tokens.Space.md : Tokens.Space.xl)
            .frame(minHeight: compact ? 36 : 54)
            .background(Theme.lamp.opacity(enabled ? 1 : 0.4), in: .capsule)
            .contentShape(.capsule)
            .scaleEffect(configuration.isPressed && !reduceMotion ? 0.95 : 1)
            .animation(Motion.spring(Tokens.Motion.bouncy, reduceMotion: reduceMotion), value: configuration.isPressed)
    }
}

/// Ink: the quiet primary. Inverted capsule (ink fill, surface text).
struct InkButtonStyle: ButtonStyle {
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.isEnabled) private var enabled
    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .textStyle(Tokens.Typography.label)
            .foregroundStyle(Theme.surface)
            .padding(.horizontal, Tokens.Space.xl)
            .frame(minHeight: 54)
            .frame(maxWidth: .infinity)
            .background(Theme.ink.opacity(enabled ? 1 : 0.3), in: .capsule)
            .contentShape(.capsule)
            .scaleEffect(configuration.isPressed && !reduceMotion ? 0.97 : 1)
            .animation(Motion.spring(Tokens.Motion.snappy, reduceMotion: reduceMotion), value: configuration.isPressed)
    }
}

/// Plain press feedback for tappable cards, tiles and chips.
struct PressableStyle: ButtonStyle {
    var scale: CGFloat = 0.97
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .scaleEffect(configuration.isPressed && !reduceMotion ? scale : 1)
            .opacity(configuration.isPressed ? 0.9 : 1)
            .animation(Motion.spring(Tokens.Motion.snappy, reduceMotion: reduceMotion), value: configuration.isPressed)
    }
}

/// Round icon button used in card action bars: 44-pt target, hairline ring.
struct IconButtonStyle: ButtonStyle {
    var active = false
    var activeColor: Color = Theme.ink
    var activeForeground: Color = Theme.surface
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .font(.system(size: 18, weight: .semibold))
            .foregroundStyle(active ? activeForeground : Theme.ink)
            .frame(width: Tokens.Layout.minTapTarget, height: Tokens.Layout.minTapTarget)
            .background {
                Circle().fill(active ? activeColor : Theme.surfaceRaised)
                    .overlay(Circle().strokeBorder(active ? Color.clear : Theme.hairline, lineWidth: 1))
            }
            .contentShape(.circle)
            .scaleEffect(configuration.isPressed && !reduceMotion ? 0.88 : 1)
            .animation(Motion.spring(Tokens.Motion.bouncy, reduceMotion: reduceMotion), value: configuration.isPressed)
    }
}

// MARK: - Loading shimmer

/// A soft highlight sweeping across placeholder shapes. Static with Reduce Motion.
struct Shimmer: ViewModifier {
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var x: CGFloat = -1
    /// A never-ending animation keeps UI tests from ever seeing the app idle, so tests skip it.
    private var animates: Bool { !reduceMotion && !TestMode.isOn }
    func body(content: Content) -> some View {
        content
            .overlay {
                if animates {
                    GeometryReader { g in
                        LinearGradient(colors: [.clear, Theme.surface.opacity(0.7), .clear], startPoint: .leading, endPoint: .trailing)
                            .frame(width: g.size.width * 0.5)
                            .offset(x: x * g.size.width * 1.5)
                    }
                    .mask(content)
                    .allowsHitTesting(false)
                }
            }
            .onAppear {
                guard animates else { return }
                withAnimation(.easeInOut(duration: 1.25).repeatForever(autoreverses: false)) { x = 1 }
            }
    }
}

extension View {
    func shimmer() -> some View { modifier(Shimmer()) }
}
