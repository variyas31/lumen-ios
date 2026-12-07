import SwiftUI
import LumenCore
import LumenDesign

// SwiftUI bridges for the generated tokens. Views use `Theme.*`, never literal colours or sizes.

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
    static let breaking = P.breaking.color

    static func topic(_ t: Topic?) -> Color {
        guard let t, let c = Tokens.topic[t.rawValue] else { return accent }
        return c.color
    }

    static func claim(_ k: ClaimKind) -> (color: Color, symbol: String) {
        let s = Tokens.claim[k.rawValue]!
        return (s.color.color, s.symbol)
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
    /// Scales with Dynamic Type relative to the token's text style.
    var font: Font {
        .system(size: size, weight: fontWeight, design: fontDesign)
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
            .font(.system(size: style.size * scale, weight: style.fontWeight, design: style.fontDesign))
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
