import SwiftUI

/// Deep-space neutrals, a warm signal accent, and one quiet color per source.
/// Color is never the only cue: every badge and state also has an icon and words.
enum Theme {
    /// The warm signal accent (also the asset catalog's AccentColor).
    static let signal = Color(light: 0xB8501C, dark: 0xFF9A5C)
    /// Lunar surfaces: the window background and the raised panels on it.
    static let surface = Color(light: 0xF6F4F0, dark: 0x0F1520)
    static let panel = Color(light: 0xFFFFFF, dark: 0x172030)
    static let hairline = Color(light: 0xE2DED6, dark: 0x263043)
    static let deepSpace = Color(light: 0x13213A, dark: 0x0A101B)
    static let overdue = Color(light: 0xB42318, dark: 0xFF7B6E)
    static let warning = Color(light: 0x9A5B00, dark: 0xFFC069)

    static func color(for source: SourceKind) -> Color {
        switch source {
        case .jira: Color(light: 0x2457B8, dark: 0x7FA7FF)
        case .slack: Color(light: 0x7A6000, dark: 0xF2D04B)
        case .reminders: Color(light: 0x1F7A35, dark: 0x6FD884)
        }
    }
}

extension Color {
    /// A color that follows the system appearance.
    init(light: UInt32, dark: UInt32) {
        #if os(macOS)
        self.init(nsColor: NSColor(name: nil) { appearance in
            let isDark = appearance.bestMatch(from: [.aqua, .darkAqua]) == .darkAqua
            return NSColor(rgb: isDark ? dark : light)
        })
        #else
        self.init(uiColor: UIColor { traits in UIColor(rgb: traits.userInterfaceStyle == .dark ? dark : light) })
        #endif
    }
}

#if os(macOS)
extension NSColor {
    convenience init(rgb: UInt32) {
        self.init(srgbRed: CGFloat((rgb >> 16) & 0xFF) / 255, green: CGFloat((rgb >> 8) & 0xFF) / 255,
                  blue: CGFloat(rgb & 0xFF) / 255, alpha: 1)
    }
}
#else
extension UIColor {
    convenience init(rgb: UInt32) {
        self.init(red: CGFloat((rgb >> 16) & 0xFF) / 255, green: CGFloat((rgb >> 8) & 0xFF) / 255,
                  blue: CGFloat(rgb & 0xFF) / 255, alpha: 1)
    }
}
#endif
