import AppKit
import Foundation

guard CommandLine.arguments.count > 1 else {
    fputs("Usage: generate-icon.swift <output.icns>\n", stderr)
    exit(1)
}

let outputPath = CommandLine.arguments[1]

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
    let ctx = NSGraphicsContext(bitmapImageRep: rep)
    NSGraphicsContext.current = ctx
    guard let cg = ctx?.cgContext else { return nil }

    let rect = NSRect(x: 0, y: 0, width: size, height: size)
    let inset = size * 0.08
    let cardRect = rect.insetBy(dx: inset, dy: inset)
    let corner = size * 0.225
    let cardPath = NSBezierPath(roundedRect: cardRect, xRadius: corner, yRadius: corner)

    // Deep obsidian squircle base
    if let bgGrad = NSGradient(colors: [
        NSColor(calibratedRed: 0.055, green: 0.065, blue: 0.115, alpha: 1.0),
        NSColor(calibratedRed: 0.015, green: 0.018, blue: 0.036, alpha: 1.0)
    ]) {
        bgGrad.draw(in: cardPath, angle: -90)
    }

    // Subtle deep cobalt-cyan radial ambience
    let center = NSPoint(x: size * 0.5, y: size * 0.5)
    let haloRect = rect.insetBy(dx: size * 0.14, dy: size * 0.14)
    let haloPath = NSBezierPath(ovalIn: haloRect)
    if let haloGrad = NSGradient(colors: [
        NSColor(calibratedRed: 0.05, green: 0.85, blue: 1.0, alpha: 0.26),
        NSColor(calibratedRed: 0.45, green: 0.24, blue: 0.98, alpha: 0.10),
        NSColor(calibratedRed: 0.0, green: 0.0, blue: 0.0, alpha: 0.0)
    ], atLocations: [0.0, 0.5, 1.0], colorSpace: .deviceRGB) {
        haloGrad.draw(in: haloPath, relativeCenterPosition: .zero)
    }

    // Sculptural braided orbital light rings matching the live Metal emblem
    let ringConfigs: [(angleDeg: CGFloat, rx: CGFloat, ry: CGFloat, color: NSColor, width: CGFloat)] = [
        (32,  size * 0.275, size * 0.165, NSColor(calibratedRed: 0.05, green: 0.90, blue: 1.0, alpha: 0.95), max(1.6, size * 0.026)),
        (-28, size * 0.265, size * 0.160, NSColor(calibratedRed: 0.34, green: 0.50, blue: 1.0, alpha: 0.90), max(1.5, size * 0.024)),
        (88,  size * 0.255, size * 0.155, NSColor(calibratedRed: 0.72, green: 0.34, blue: 1.0, alpha: 0.88), max(1.4, size * 0.022))
    ]

    for ring in ringConfigs {
        cg.saveGState()
        cg.translateBy(x: center.x, y: center.y)
        cg.rotate(by: ring.angleDeg * .pi / 180.0)
        cg.setShadow(offset: .zero, blur: size * 0.045, color: ring.color.cgColor)
        cg.setStrokeColor(ring.color.cgColor)
        cg.setLineWidth(ring.width)
        let ellipse = CGRect(x: -ring.rx, y: -ring.ry, width: ring.rx * 2, height: ring.ry * 2)
        cg.strokeEllipse(in: ellipse)
        cg.restoreGState()
    }

    // Incandescent central star-core
    let coreRect = NSRect(x: center.x - size * 0.11, y: center.y - size * 0.11, width: size * 0.22, height: size * 0.22)
    let corePath = NSBezierPath(ovalIn: coreRect)
    if let coreGrad = NSGradient(colors: [
        NSColor(calibratedRed: 1.0, green: 1.0, blue: 1.0, alpha: 1.0),
        NSColor(calibratedRed: 0.25, green: 0.92, blue: 1.0, alpha: 0.82),
        NSColor(calibratedRed: 0.25, green: 0.52, blue: 1.0, alpha: 0.0)
    ], atLocations: [0.0, 0.42, 1.0], colorSpace: .deviceRGB) {
        coreGrad.draw(in: corePath, relativeCenterPosition: .zero)
    }

    // Precision metallic squircle rim
    NSColor.white.withAlphaComponent(0.20).setStroke()
    cardPath.lineWidth = max(1.0, size * 0.011)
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
