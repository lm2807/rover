// Draws Rover's mark: a small rover on a lunar ridge, its trail passing three
// markers (one per connected source, each a different shape so they don't rely
// on color). Original artwork; no agency insignia.
//
//   swift scripts/draw-icon.swift <out-dir>
// writes mark.png (transparent), badge.png (on its deep-space tile, used
// inside the app) and full.png (square, unmasked: the app icon's layer).
import AppKit
import CoreGraphics

let outDir = URL(fileURLWithPath: CommandLine.arguments.dropFirst().first ?? ".")
let size: CGFloat = 1024

func color(_ hex: UInt32, _ alpha: CGFloat = 1) -> CGColor {
    CGColor(srgbRed: CGFloat((hex >> 16) & 0xFF) / 255, green: CGFloat((hex >> 8) & 0xFF) / 255,
            blue: CGFloat(hex & 0xFF) / 255, alpha: alpha)
}

func roundedRect(_ rect: CGRect, _ radius: CGFloat) -> CGPath {
    CGPath(roundedRect: rect, cornerWidth: radius, cornerHeight: radius, transform: nil)
}

func drawMark(_ c: CGContext) {
    // Lunar ridge: a broad arc across the lower part.
    let ground = CGMutablePath()
    ground.move(to: CGPoint(x: -40, y: 290))
    ground.addCurve(to: CGPoint(x: 1064, y: 330), control1: CGPoint(x: 300, y: 480), control2: CGPoint(x: 720, y: 480))
    ground.addLine(to: CGPoint(x: 1064, y: -60))
    ground.addLine(to: CGPoint(x: -40, y: -60))
    ground.closeSubpath()
    c.addPath(ground)
    c.setFillColor(color(0xD8D2C6))
    c.fillPath()
    // Two quiet craters.
    c.setFillColor(color(0xBFB7A8))
    c.fillEllipse(in: CGRect(x: 250, y: 255, width: 120, height: 34))
    c.fillEllipse(in: CGRect(x: 610, y: 225, width: 86, height: 26))

    // The trail, from the left horizon to the rover.
    let trail = CGMutablePath()
    trail.move(to: CGPoint(x: 40, y: 330))
    trail.addCurve(to: CGPoint(x: 520, y: 425), control1: CGPoint(x: 240, y: 410), control2: CGPoint(x: 390, y: 440))
    c.addPath(trail)
    c.setStrokeColor(color(0x8E8676))
    c.setLineWidth(14)
    c.setLineCap(.round)
    c.setLineDash(phase: 0, lengths: [2, 34])
    c.strokePath()
    c.setLineDash(phase: 0, lengths: [])

    // Three trail markers on posts: circle, diamond, square.
    func post(_ x: CGFloat, _ y: CGFloat) {
        c.setStrokeColor(color(0x3A4458))
        c.setLineWidth(10)
        c.move(to: CGPoint(x: x, y: y))
        c.addLine(to: CGPoint(x: x, y: y + 92))
        c.strokePath()
    }
    post(170, 385); c.setFillColor(color(0x7FA7FF)); c.fillEllipse(in: CGRect(x: 136, y: 470, width: 68, height: 68))
    post(300, 420)
    let diamond = CGMutablePath()
    diamond.move(to: CGPoint(x: 300, y: 485)); diamond.addLine(to: CGPoint(x: 340, y: 525))
    diamond.addLine(to: CGPoint(x: 300, y: 565)); diamond.addLine(to: CGPoint(x: 260, y: 525)); diamond.closeSubpath()
    c.addPath(diamond); c.setFillColor(color(0xD69AE6)); c.fillPath()
    post(425, 432)
    c.addPath(roundedRect(CGRect(x: 395, y: 500, width: 60, height: 60), 10)); c.setFillColor(color(0x5FD3B0)); c.fillPath()

    // The rover.
    let wheel = color(0x232B3A), hub = color(0xAEB7C7)
    for x in [560.0, 680.0, 800.0] {
        c.setFillColor(wheel)
        c.fillEllipse(in: CGRect(x: x - 52, y: 382, width: 104, height: 104))
        c.setFillColor(hub)
        c.fillEllipse(in: CGRect(x: x - 20, y: 414, width: 40, height: 40))
    }
    // Suspension.
    c.setStrokeColor(color(0x3A4458)); c.setLineWidth(16); c.setLineCap(.round); c.setLineJoin(.round)
    c.move(to: CGPoint(x: 560, y: 434)); c.addLine(to: CGPoint(x: 620, y: 512)); c.addLine(to: CGPoint(x: 680, y: 434))
    c.move(to: CGPoint(x: 680, y: 434)); c.addLine(to: CGPoint(x: 740, y: 512)); c.addLine(to: CGPoint(x: 800, y: 434))
    c.strokePath()
    // Body.
    c.addPath(roundedRect(CGRect(x: 530, y: 500, width: 310, height: 120), 30))
    c.setFillColor(color(0xF3EFE7)); c.fillPath()
    c.addPath(roundedRect(CGRect(x: 530, y: 500, width: 310, height: 34), 17))
    c.setFillColor(color(0xCFC8BA)); c.fillPath()
    // Mast and camera head.
    c.setStrokeColor(color(0xF3EFE7)); c.setLineWidth(18)
    c.move(to: CGPoint(x: 600, y: 610)); c.addLine(to: CGPoint(x: 600, y: 730)); c.strokePath()
    c.addPath(roundedRect(CGRect(x: 552, y: 718, width: 120, height: 66), 20))
    c.setFillColor(color(0xF3EFE7)); c.fillPath()
    c.setFillColor(color(0x232B3A)); c.fillEllipse(in: CGRect(x: 618, y: 733, width: 38, height: 38))
    // Antenna with the warm signal light.
    c.setStrokeColor(color(0xF3EFE7)); c.setLineWidth(10)
    c.move(to: CGPoint(x: 790, y: 615)); c.addLine(to: CGPoint(x: 790, y: 700)); c.strokePath()
    c.setFillColor(color(0xFF9A5C)); c.fillEllipse(in: CGRect(x: 762, y: 690, width: 56, height: 56))
}

func render(_ name: String, background: Bool, clip: Bool = true) throws {
    let rep = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: Int(size), pixelsHigh: Int(size), bitsPerSample: 8,
                               samplesPerPixel: 4, hasAlpha: true, isPlanar: false, colorSpaceName: .deviceRGB,
                               bytesPerRow: 0, bitsPerPixel: 0)!
    let context = NSGraphicsContext(bitmapImageRep: rep)!
    let c = context.cgContext
    c.clear(CGRect(x: 0, y: 0, width: size, height: size))
    if background {
        if clip {
            c.addPath(roundedRect(CGRect(x: 0, y: 0, width: size, height: size), 230))
            c.clip()
        }
        let gradient = CGGradient(colorsSpace: CGColorSpace(name: CGColorSpace.sRGB), colors: [color(0x22355A), color(0x0B1220)] as CFArray, locations: [0, 1])!
        c.drawLinearGradient(gradient, start: CGPoint(x: 0, y: size), end: CGPoint(x: 0, y: 0), options: [])
        c.setFillColor(color(0xFFFFFF, 0.7))
        c.fillEllipse(in: CGRect(x: 180, y: 820, width: 12, height: 12))
        c.fillEllipse(in: CGRect(x: 860, y: 880, width: 9, height: 9))
        c.fillEllipse(in: CGRect(x: 420, y: 905, width: 7, height: 7))
    }
    // Center the artwork a little lower-left to balance the mast.
    c.translateBy(x: 0, y: 40)
    drawMark(c)
    try rep.representation(using: .png, properties: [:])!.write(to: outDir.appending(path: name))
}

try FileManager.default.createDirectory(at: outDir, withIntermediateDirectories: true)
try render("mark.png", background: false)
try render("badge.png", background: true)
try render("full.png", background: true, clip: false)
print("Wrote mark.png, badge.png and full.png (the app icon's square art) to \(outDir.path)")
