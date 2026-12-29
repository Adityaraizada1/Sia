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

    // Clean deep frosted-sky glass squircle background
    if let bgGrad = NSGradient(colors: [
        NSColor(calibratedRed: 0.09, green: 0.16, blue: 0.28, alpha: 1.0),
        NSColor(calibratedRed: 0.04, green: 0.07, blue: 0.14, alpha: 1.0)
    ]) {
        bgGrad.draw(in: cardPath, angle: -90)
    }

    // Soft sky halo behind the fluid cloud sphere
    let haloRect = rect.insetBy(dx: size * 0.14, dy: size * 0.14)
    let haloPath = NSBezierPath(ovalIn: haloRect)
    if let haloGrad = NSGradient(colors: [
        NSColor(calibratedRed: 0.22, green: 0.78, blue: 1.0, alpha: 0.42),
        NSColor(calibratedRed: 0.08, green: 0.42, blue: 0.92, alpha: 0.0)
    ]) {
        haloGrad.draw(in: haloPath, relativeCenterPosition: .zero)
    }

    // ChatGPT-Voice-inspired Sky-Blue & Pearl-White Fluid Cloud Sphere
    let orbRect = rect.insetBy(dx: size * 0.22, dy: size * 0.22)
    let orbPath = NSBezierPath(ovalIn: orbRect)

    cg.saveGState()
    orbPath.addClip()

    // Base cerulean-sky gradient
    if let baseGrad = NSGradient(colors: [
        NSColor(calibratedRed: 0.36, green: 0.84, blue: 1.0, alpha: 1.0),
        NSColor(calibratedRed: 0.12, green: 0.56, blue: 0.96, alpha: 1.0),
        NSColor(calibratedRed: 0.06, green: 0.28, blue: 0.76, alpha: 1.0)
    ], atLocations: [0.0, 0.52, 1.0], colorSpace: .deviceRGB) {
        baseGrad.draw(in: orbRect, angle: -60)
    }

    // Painterly billowing pearl-white cloud puffs inside the liquid sphere
    let cloudPuffs: [(dx: CGFloat, dy: CGFloat, r: CGFloat, alpha: CGFloat)] = [
        (-0.14,  0.16, 0.34, 0.92),
        ( 0.16,  0.08, 0.28, 0.78),
        (-0.04, -0.14, 0.30, 0.55),
        ( 0.18, -0.18, 0.22, 0.40)
    ]
    for puff in cloudPuffs {
        let cx = size * (0.5 + puff.dx)
        let cy = size * (0.5 + puff.dy)
        let rad = size * puff.r
        let puffRect = NSRect(x: cx - rad, y: cy - rad, width: rad * 2, height: rad * 2)
        let puffPath = NSBezierPath(ovalIn: puffRect)
        if let g = NSGradient(colors: [
            NSColor(calibratedRed: 0.98, green: 0.995, blue: 1.0, alpha: puff.alpha),
            NSColor(calibratedRed: 0.72, green: 0.92, blue: 1.0, alpha: puff.alpha * 0.35),
            NSColor(calibratedRed: 0.30, green: 0.78, blue: 1.0, alpha: 0.0)
        ], atLocations: [0.0, 0.55, 1.0], colorSpace: .deviceRGB) {
            g.draw(in: puffPath, relativeCenterPosition: .zero)
        }
    }

    // Airy fresnel edge gleam on the sphere
    NSColor.white.withAlphaComponent(0.35).setStroke()
    orbPath.lineWidth = max(1.2, size * 0.015)
    orbPath.stroke()

    cg.restoreGState()

    // Crisp Liquid Glass squircle bevel highlight
    NSColor.white.withAlphaComponent(0.28).setStroke()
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
