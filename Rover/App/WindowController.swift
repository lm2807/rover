import AppKit
import Observation
import SwiftUI

/// The main window's Mac-only behavior: Keep on Top, remembered size, and
/// switching between the portrait and horizontal shapes.
@MainActor
@Observable
final class WindowController {
    @ObservationIgnored weak var window: NSWindow?

    var keepOnTop: Bool = UserDefaults.standard.bool(forKey: "keepOnTop") {
        didSet {
            UserDefaults.standard.set(keepOnTop, forKey: "keepOnTop")
            apply()
        }
    }

    /// Below this width the list is the portrait panel; at or above it, the
    /// horizontal layout. Larger text needs a wider window for three columns.
    /// Sidebar (210) + list (at least 280) + detail (320), as they grow with text (see `scaledFrame`).
    static func horizontalWidth(scale: CGFloat) -> CGFloat { (820 * TextScale.widthFactor(scale)).rounded() }
    /// The user's text scale (set by AppModel).
    @ObservationIgnored var textScale: () -> CGFloat = { 1 }
    var horizontalWidth: CGFloat { Self.horizontalWidth(scale: textScale()) }
    static let portraitSize = CGSize(width: 380, height: 860)
    static let horizontalSize = CGSize(width: 1120, height: 720)

    func attach(_ window: NSWindow) {
        guard self.window !== window else { return }
        self.window = window
        window.setFrameAutosaveName("RoverMain")
        window.tabbingMode = .disallowed
        apply()
        if LaunchOptions.wide {
            DispatchQueue.main.async { self.switchTo(horizontal: true) }
        }
    }

    private func apply() {
        window?.level = keepOnTop ? .floating : .normal
        window?.collectionBehavior = keepOnTop ? [.fullScreenAuxiliary, .moveToActiveSpace] : []
    }

    var isHorizontal: Bool { (window?.frame.width ?? 0) >= horizontalWidth }

    /// Reshapes the window, remembering the size it had in the other shape.
    func switchTo(horizontal: Bool) {
        guard let window, horizontal != isHorizontal else { return }
        let defaults = UserDefaults.standard
        let current = window.frame.size
        defaults.set(NSStringFromSize(current), forKey: isHorizontal ? "size.horizontal" : "size.portrait")
        let key = horizontal ? "size.horizontal" : "size.portrait"
        var size = defaults.string(forKey: key).map(NSSizeFromString) ?? (horizontal ? Self.horizontalSize : Self.portraitSize)
        if horizontal { size.width = max(size.width, horizontalWidth) } else { size.width = min(size.width, horizontalWidth - 1) }
        var frame = window.frame
        frame.origin.y += frame.height - size.height
        frame.size = size
        if let screen = window.screen?.visibleFrame { frame = frame.intersection(screen).isEmpty ? frame : constrain(frame, to: screen) }
        window.setFrame(frame, display: true, animate: true)
    }

    private func constrain(_ frame: NSRect, to screen: NSRect) -> NSRect {
        var frame = frame
        frame.size.width = min(frame.width, screen.width)
        frame.size.height = min(frame.height, screen.height)
        frame.origin.x = min(max(frame.minX, screen.minX), screen.maxX - frame.width)
        frame.origin.y = min(max(frame.minY, screen.minY), screen.maxY - frame.height)
        return frame
    }
}

/// Hands the hosting NSWindow to the controller.
struct WindowAccessor: NSViewRepresentable {
    let controller: WindowController

    func makeNSView(context: Context) -> NSView {
        let view = NSView()
        DispatchQueue.main.async { [weak view] in
            if let window = view?.window { controller.attach(window) }
        }
        return view
    }

    func updateNSView(_ view: NSView, context: Context) {
        if let window = view.window { controller.attach(window) }
    }
}
