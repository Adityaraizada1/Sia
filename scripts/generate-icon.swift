import AppKit
import Foundation

guard CommandLine.arguments.count > 1 else {
    fputs("Usage: generate-icon.swift <output.icns>\n", stderr)
    exit(1)
}

let outputPath = CommandLine.arguments[1]

// Standard macOS ICNS PNG-backed icon types
let entries: [(tag: String, px: Int)] = [
    ("icp4", 16),
    ("icp5", 32),
    ("ic11", 32),
    ("ic12", 64),
    ("ic07", 128),
    ("ic13", 256),
    ("ic08", 256),
    ("ic14", 512),
    ("ic09", 512),
    ("ic10", 1024)
]

func renderPNG(px: Int) -> Data? {
    let size = CGFloat(px)
    guard let rep = NSBitmapImageRep(
        bitmapDataPlanes: nil,
        pixelsWide: px,
        pixelsHigh: px,
        bitsPerSample: 8,
        samplesPerPixel: 4,
        hasAlpha: true,
        isPlanar: false,
        colorSpaceName: .deviceRGB,
        bytesPerRow: 0,
        bitsPerPixel: 0
    ) else { return nil }
    rep.size = NSSize(width: size, height: size)

    NSGraphicsContext.saveGraphicsState()
    NSGraphicsContext.current = NSGraphicsContext(bitmapImageRep: rep)

    let rect = NSRect(x: 0, y: 0, width: size, height: size)
    let inset = size * 0.08
    let cardRect = rect.insetBy(dx: inset, dy: inset)
    let corner = size * 0.22
    let cardPath = NSBezierPath(roundedRect: cardRect, xRadius: corner, yRadius: corner)

    // Deep obsidian squircle background
    if let bgGrad = NSGradient(colors: [
        NSColor(calibratedRed: 0.08, green: 0.10, blue: 0.18, alpha: 1.0),
        NSColor(calibratedRed: 0.03, green: 0.04, blue: 0.09, alpha: 1.0)
    ]) {
        bgGrad.draw(in: cardPath, angle: -90)
    }

    // Outer ambient cyan-violet glow
    let haloRect = rect.insetBy(dx: size * 0.14, dy: size * 0.14)
    let haloPath = NSBezierPath(ovalIn: haloRect)
    if let haloGrad = NSGradient(colors: [
        NSColor(calibratedRed: 0.05, green: 0.85, blue: 1.0, alpha: 0.34),
        NSColor(calibratedRed: 0.45, green: 0.25, blue: 0.98, alpha: 0.0)
    ]) {
        haloGrad.draw(in: haloPath, relativeCenterPosition: .zero)
    }

    // Luminous plasma orb centerpiece
    let orbRect = rect.insetBy(dx: size * 0.24, dy: size * 0.24)
    let orbPath = NSBezierPath(ovalIn: orbRect)
    if let orbGrad = NSGradient(colors: [
        NSColor(calibratedRed: 0.86, green: 0.99, blue: 1.0, alpha: 1.0),
        NSColor(calibratedRed: 0.04, green: 0.84, blue: 1.0, alpha: 0.96),
        NSColor(calibratedRed: 0.28, green: 0.36, blue: 0.98, alpha: 0.94),
        NSColor(calibratedRed: 0.62, green: 0.22, blue: 0.96, alpha: 0.88)
    ], atLocations: [0.0, 0.36, 0.72, 1.0], colorSpace: .deviceRGB) {
        orbGrad.draw(in: orbPath, relativeCenterPosition: NSPoint(x: -0.18, y: 0.20))
    }

    // Crisp rim highlight
    NSColor.white.withAlphaComponent(0.22).setStroke()
    cardPath.lineWidth = max(1.0, size * 0.012)
    cardPath.stroke()

    NSGraphicsContext.restoreGraphicsState()
    return rep.representation(using: .png, properties: [:])
}

func appendUInt32BE(_ value: UInt32, to data: inout Data) {
    var be = value.bigEndian
    withUnsafeBytes(of: &be) { data.append(contentsOf: $0) }
}

var cache: [Int: Data] = [:]
var body = Data()

for entry in entries {
    let png = cache[entry.px] ?? renderPNG(px: entry.px)
    guard let png else { continue }
    cache[entry.px] = png
    body.append(entry.tag.data(using: .ascii)!)
    appendUInt32BE(UInt32(8 + png.count), to: &body)
    body.append(png)
}

var icns = Data("icns".utf8)
appendUInt32BE(UInt32(8 + body.count), to: &icns)
icns.append(body)

try icns.write(to: URL(fileURLWithPath: outputPath))
print("Generated \(outputPath) (\(icns.count) bytes)")
