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
        keepChosenFrame(of: window)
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

    // MARK: - Putting the window back after sleep

    /// The frame the user gave the window. While displays reconnect after sleep, a screen can be
    /// missing or briefly have the Dock, and macOS squeezes the window to fit, then never puts it
    /// back. Rover remembers the frame and restores it once the screens have settled.
    @ObservationIgnored private var chosen: (frame: NSRect, previous: NSRect, at: Date)?
    @ObservationIgnored private var asleep = false
    @ObservationIgnored private var settlingUntil = Date.distantPast
    @ObservationIgnored private var restores: [Task<Void, Never>] = []
    @ObservationIgnored private var observers: [NSObjectProtocol] = []

    private func keepChosenFrame(of window: NSWindow) {
        chosen = (window.frame, window.frame, .now)
        let center = NotificationCenter.default
        let workspace = NSWorkspace.shared.notificationCenter
        func on(_ center: NotificationCenter, _ name: Notification.Name, _ object: AnyObject? = nil,
                _ action: @escaping @MainActor (WindowController) -> Void) {
            observers.append(center.addObserver(forName: name, object: object, queue: .main) { [weak self] _ in
                MainActor.assumeIsolated { if let self { action(self) } }
            })
        }
        on(center, NSWindow.didResizeNotification, window) { $0.recordFrame() }
        on(center, NSWindow.didMoveNotification, window) { $0.recordFrame() }
        on(workspace, NSWorkspace.willSleepNotification) { $0.asleep = true }
        on(workspace, NSWorkspace.screensDidSleepNotification) { $0.asleep = true }
        on(workspace, NSWorkspace.didWakeNotification) { $0.screensChanged(waking: true) }
        on(workspace, NSWorkspace.screensDidWakeNotification) { $0.screensChanged(waking: true) }
        on(center, NSApplication.didChangeScreenParametersNotification) { $0.screensChanged(waking: false) }
    }

    private func recordFrame() {
        guard let window, !asleep, Date.now > settlingUntil, !window.isMiniaturized,
              !window.styleMask.contains(.fullScreen), window.frame != chosen?.frame else { return }
        chosen = (window.frame, chosen?.frame ?? window.frame, .now)
    }

    private func screensChanged(waking: Bool) {
        if waking { asleep = false }
        guard !asleep, var chosen else { return }
        // The squeeze can land just before the notice that the screens changed; that wasn't the user.
        if Date.now > settlingUntil, Date.now.timeIntervalSince(chosen.at) < 1 {
            chosen.frame = chosen.previous
            self.chosen = chosen
        }
        // Displays come back one at a time and the Dock settles last, so try a few times.
        settlingUntil = .now + 6
        restores.forEach { $0.cancel() }
        restores = [0.5, 2, 5].map { delay in
            Task { [weak self] in
                try? await Task.sleep(for: .seconds(delay))
                guard !Task.isCancelled else { return }
                self?.restoreChosenFrame()
            }
        }
    }

    private func restoreChosenFrame() {
        guard let window, let frame = chosen?.frame, !window.inLiveResize, NSEvent.pressedMouseButtons == 0, !window.isMiniaturized,
              !window.styleMask.contains(.fullScreen),
              let restored = Self.restoredFrame(chosen: frame, current: window.frame,
                                                screens: NSScreen.screens.map(\.visibleFrame)) else { return }
        window.setFrame(restored, display: true)
    }

    /// The frame to put back: the chosen one, once a screen has room for it again.
    nonisolated static func restoredFrame(chosen: NSRect, current: NSRect, screens: [NSRect]) -> NSRect? {
        guard chosen != current, screens.contains(where: { $0.insetBy(dx: -2, dy: -2).contains(chosen) }) else { return nil }
        return chosen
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
