// Prints the window IDs of a running app, frontmost first, for `screencapture -l`.
// Usage: swift scripts/windows.swift "Apollo Dev"
import CoreGraphics

let owner = CommandLine.arguments.dropFirst().first ?? "Apollo Dev"
let windows = CGWindowListCopyWindowInfo([.optionOnScreenOnly, .excludeDesktopElements], kCGNullWindowID) as? [[String: Any]] ?? []
for window in windows where window[kCGWindowOwnerName as String] as? String == owner
    && window[kCGWindowLayer as String] as? Int == 0 {
    print(window[kCGWindowNumber as String] as! Int)
}
