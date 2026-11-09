import SwiftUI
#if os(macOS)
import AppKit
#else
import UIKit
#endif

/// The few things the Mac and iPhone do differently, so shared views don't need to know which they're on.
enum Clipboard {
    static func copy(_ text: String) {
        #if os(macOS)
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(text, forType: .string)
        #else
        UIPasteboard.general.string = text
        #endif
    }
}

extension EnvironmentValues {
    /// Opens Rover's settings: the Settings window on the Mac, a sheet on iPhone.
    @Entry var showSettings: @MainActor () -> Void = {}
}

extension ToggleStyle where Self == DefaultToggleStyle {
    /// A checkbox on the Mac; the usual switch on iPhone, which has no checkboxes.
    static var checkboxOnMac: some ToggleStyle {
        #if os(macOS)
        CheckboxToggleStyle()
        #else
        DefaultToggleStyle()
        #endif
    }
}

extension PrimitiveButtonStyle where Self == DefaultButtonStyle {
    /// A link-styled button on the Mac; a plain borderless one on iPhone.
    static var linkOnMac: some PrimitiveButtonStyle {
        #if os(macOS)
        LinkButtonStyle()
        #else
        BorderlessButtonStyle()
        #endif
    }
}
