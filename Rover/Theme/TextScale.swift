import SwiftUI

/// Rover's own text size. macOS doesn't apply Dynamic Type to apps, so every
/// font in Rover goes through `scaledFont`, sized from the Mac's text styles
/// times the user's choice (View › Bigger Text / Smaller Text, or Settings).
enum TextScale {
    static let steps: [CGFloat] = [0.85, 1.0, 1.15, 1.3, 1.5, 1.75]
    /// One step above the Mac's standard size.
    static let defaultIndex = 2

    /// How much fixed widths (sidebar, detail pane, sheets) grow with text: capped so
    /// the list between them keeps its room.
    static func widthFactor(_ scale: CGFloat) -> CGFloat { min(max(scale, 1), 1.4) }

    /// iPhone body text (17 pt) over the Mac's (13 pt), for sizes given in Mac points.
    static let phoneFactor: CGFloat = 17.0 / 13.0

    static func label(_ index: Int) -> String {
        "\(Int((steps[index] * 100).rounded()))%"
    }

    /// The point size of each text style on macOS at 100%.
    static func baseSize(_ style: Font.TextStyle) -> CGFloat {
        switch style {
        case .largeTitle: 26
        case .title: 22
        case .title2: 17
        case .title3: 15
        case .headline, .body: 13
        case .callout: 12
        case .subheadline: 11
        case .footnote, .caption, .caption2: 10
        @unknown default: 13
        }
    }
}

extension EnvironmentValues {
    @Entry var textScale: CGFloat = 1
}

private struct ScaledFont: ViewModifier {
    @Environment(\.textScale) private var scale
    /// iPhone: Dynamic Type grows fixed sizes along with the text styles.
    @ScaledMetric(relativeTo: .body) private var dynamic: CGFloat = 1
    var style: Font.TextStyle?
    var size: CGFloat
    var weight: Font.Weight?
    var design: Font.Design?

    func body(content: Content) -> some View {
        #if os(macOS)
        content.font(.system(size: (size * scale).rounded(), weight: weight, design: design))
        #else
        // The iPhone's own text styles, which follow Settings › Display & Brightness › Text Size.
        if let style {
            content.font(.system(style, design: design, weight: weight))
        } else {
            content.font(.system(size: (size * TextScale.phoneFactor * dynamic).rounded(), weight: weight, design: design))
        }
        #endif
    }
}

private struct ScaledFrame: ViewModifier {
    @Environment(\.textScale) private var scale
    var width: CGFloat

    func body(content: Content) -> some View {
        // Grows with text, but not so far that the list in between gets squeezed.
        content.frame(width: (width * TextScale.widthFactor(scale)).rounded())
    }
}

/// Sets the default font, control size and scale for a window's content.
private struct TextScaleRoot: ViewModifier {
    var scale: CGFloat

    func body(content: Content) -> some View {
        #if os(macOS)
        content
            .environment(\.textScale, scale)
            .font(.system(size: (13 * scale).rounded()))
            .controlSize(scale >= 1.3 ? .large : scale < 1 ? .small : .regular)
        #else
        // Dynamic Type sizes text on iPhone; spacing tuned in Mac points grows to match.
        content.environment(\.textScale, TextScale.phoneFactor)
        #endif
    }
}

/// A quiet bordered button whose label follows Rover's text size (the
/// system's bordered buttons on macOS keep a fixed font).
struct ScaledButtonStyle: ButtonStyle {
    @Environment(\.isEnabled) private var isEnabled
    @Environment(\.textScale) private var scale

    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .padding(.horizontal, (9 * scale).rounded())
            .padding(.vertical, (4 * scale).rounded())
            .background(Color.primary.opacity(configuration.isPressed ? 0.2 : 0.1), in: .rect(cornerRadius: (6 * scale).rounded()))
            .foregroundStyle(.primary)
            .opacity(isEnabled ? 1 : 0.45)
            .contentShape(.rect)
    }
}

extension ButtonStyle where Self == ScaledButtonStyle {
    static var scaled: ScaledButtonStyle { ScaledButtonStyle() }
}

extension View {
    /// A text style (headline, body, caption…) at the user's text size.
    func scaledFont(_ style: Font.TextStyle, weight: Font.Weight? = nil, design: Font.Design? = nil) -> some View {
        modifier(ScaledFont(style: style, size: TextScale.baseSize(style), weight: style == .headline ? (weight ?? .bold) : weight, design: design))
    }

    /// A fixed point size at the user's text size (for icons sized like text).
    func scaledFont(size: CGFloat, weight: Font.Weight? = nil) -> some View {
        modifier(ScaledFont(style: nil, size: size, weight: weight, design: nil))
    }

    /// A fixed width that grows with larger text so labels don't truncate.
    func scaledFrame(width: CGFloat) -> some View {
        modifier(ScaledFrame(width: width))
    }

    func textScaleRoot(_ scale: CGFloat) -> some View {
        modifier(TextScaleRoot(scale: scale))
    }
}
