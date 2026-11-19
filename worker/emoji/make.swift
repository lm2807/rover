// Draws the Add to Rover reacji (see README › Slack › Reacji) from the app icon's art:
// swift emoji/make.swift, from worker/. Slack takes square PNGs up to 128 KB; these are 128×128.
import AppKit

let here = URL(fileURLWithPath: CommandLine.arguments[0]).deletingLastPathComponent()
let art = NSImage(contentsOf: here.appending(path: "../../Rover/Resources/AppIcon.icon/Assets/rover.png"))!
let signal = NSColor(srgbRed: 0xE8 / 255, green: 0x82 / 255, blue: 0x46 / 255, alpha: 1)
let emoji: [(name: String, label: String?)] = [
    ("rover", nil), ("rover-1h", "1h"), ("rover-3h", "3h"), ("rover-tomorrow", "tmrw"), ("rover-monday", "mon"),
]

for (name, label) in emoji {
    let size = 128
    let bitmap = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: size, pixelsHigh: size, bitsPerSample: 8,
                                  samplesPerPixel: 4, hasAlpha: true, isPlanar: false, colorSpaceName: .deviceRGB,
                                  bytesPerRow: 0, bitsPerPixel: 0)!
    NSGraphicsContext.saveGraphicsState()
    NSGraphicsContext.current = NSGraphicsContext(bitmapImageRep: bitmap)
    let bounds = NSRect(x: 0, y: 0, width: size, height: size)
    NSBezierPath(roundedRect: bounds, xRadius: 28, yRadius: 28).addClip()
    if let label {
        // The rover in the top part, the label across the bottom, big enough to read at Slack's ~22 pt.
        let band: CGFloat = 52
        // The whole rover above the label: the art drawn at 130 pt, its middle at the space's middle.
        art.draw(in: NSRect(x: -1, y: band + (128 - band) / 2 - 65, width: 130, height: 130))
        signal.setFill()
        NSRect(x: 0, y: 0, width: 128, height: band).fill()
        let font = NSFont.systemFont(ofSize: label.count > 2 ? 40 : 48, weight: .heavy)
        let text = NSAttributedString(string: label, attributes: [.font: font, .foregroundColor: NSColor.white, .kern: -1])
        let measured = text.size()
        text.draw(at: NSPoint(x: (128 - measured.width) / 2, y: (band - measured.height) / 2 + 1))
    } else {
        art.draw(in: bounds)
    }
    NSGraphicsContext.restoreGraphicsState()
    try! bitmap.representation(using: .png, properties: [:])!.write(to: here.appending(path: "\(name).png"))
    print("\(name).png")
}
