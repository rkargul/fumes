// Draws the Fumes app icon and writes the whole icon set.
//
//   swift scripts/make-icon.swift
//
// The icon is generated rather than hand-drawn so it stays editable: the shape
// is a handful of numbers below, and every size is redrawn from them instead of
// being downsampled from one big image, which keeps the small renderings crisp.
//
// Three wisps of smoke rise from the bottom of a dark plate. At 16 points
// there is no room for three, so that size gets a simplified two wisp layout;
// three would blur into a smudge.

import AppKit
import CoreGraphics

/// Everything is expressed against a 1024 point design grid and scaled.
let grid: CGFloat = 1024

// MARK: - Color

private func rgb(_ hex: UInt32, _ alpha: CGFloat = 1) -> CGColor {
    CGColor(srgbRed: CGFloat((hex >> 16) & 0xFF) / 255,
            green: CGFloat((hex >> 8) & 0xFF) / 255,
            blue: CGFloat(hex & 0xFF) / 255,
            alpha: alpha)
}

/// The plate is dark so the icon holds its shape on both light and dark
/// notification banners, where a pale icon would dissolve into the panel.
private let plateTop = rgb(0x424653)
private let plateBottom = rgb(0x1B1D23)

/// The near wisp is the clay orange the app already uses for Claude, fading
/// pale as it rises, so the smoke reads as thinning out rather than as flame.
private let nearWispBottom = rgb(0xE08A63)
private let nearWispTop = rgb(0xFBE6D6)

/// The flanking wisps are desaturated rather than transparent. Fading them
/// with alpha muddies them against the dark plate; a duller color at full
/// opacity gives the same depth and stays clean.
private let farWispBottom = rgb(0xA9836F)
private let farWispTop = rgb(0xDBC8BC)

// MARK: - Shape

/// A wisp center line: rises from `base` to `top`, swaying `amp` either side of
/// `cx` over `cycles` of a sine. The sine starts at zero, so the smoke leaves
/// its source centered instead of kicked to one side.
private func wisp(cx: CGFloat, base: CGFloat, top: CGFloat, amp: CGFloat,
                  cycles: CGFloat = 1.4) -> CGPath {
    let steps = 90
    let path = CGMutablePath()
    for step in 0...steps {
        let t = CGFloat(step) / CGFloat(steps)
        let point = CGPoint(x: cx + amp * sin(2 * .pi * cycles * t),
                            y: base + (top - base) * t)
        if step == 0 { path.move(to: point) } else { path.addLine(to: point) }
    }
    return path
}

/// Strokes `path` with a vertical gradient, by converting the stroke into a
/// clipping region and filling it. Core Graphics cannot stroke a gradient
/// directly.
private func strokeGradient(_ ctx: CGContext, _ path: CGPath, width: CGFloat,
                            bottom: CGColor, top: CGColor,
                            baseY: CGFloat, topY: CGFloat) {
    ctx.saveGState()
    defer { ctx.restoreGState() }

    ctx.addPath(path)
    ctx.setLineWidth(width)
    ctx.setLineCap(.round)
    ctx.setLineJoin(.round)
    ctx.replacePathWithStrokedPath()
    ctx.clip()

    let gradient = CGGradient(colorsSpace: CGColorSpaceCreateDeviceRGB(),
                              colors: [bottom, top] as CFArray,
                              locations: [0, 1])!
    ctx.drawLinearGradient(gradient,
                           start: CGPoint(x: 0, y: baseY),
                           end: CGPoint(x: 0, y: topY),
                           options: [.drawsBeforeStartLocation, .drawsAfterEndLocation])
}

/// The rounded plate. macOS icons are inset inside their canvas rather than
/// bleeding to the edge, so 824 points of a 1024 grid.
private func drawPlate(_ ctx: CGContext) {
    let inset: CGFloat = 100
    let rect = CGRect(x: inset, y: inset, width: grid - inset * 2, height: grid - inset * 2)
    let radius = rect.width * 0.2237
    let body = CGPath(roundedRect: rect, cornerWidth: radius, cornerHeight: radius,
                      transform: nil)

    ctx.saveGState()
    ctx.addPath(body)
    ctx.clip()
    let gradient = CGGradient(colorsSpace: CGColorSpaceCreateDeviceRGB(),
                              colors: [plateTop, plateBottom] as CFArray,
                              locations: [0, 1])!
    ctx.drawLinearGradient(gradient,
                           start: CGPoint(x: 0, y: rect.maxY),
                           end: CGPoint(x: 0, y: rect.minY),
                           options: [])
    ctx.restoreGState()

    // A hairline rim. Without it a flat dark plate reads as a hole punched in
    // whatever is behind it at the larger sizes.
    ctx.saveGState()
    ctx.addPath(body)
    ctx.setLineWidth(4)
    ctx.setStrokeColor(rgb(0xFFFFFF, 0.10))
    ctx.strokePath()
    ctx.restoreGState()
}

/// `points` is the size the icon is displayed at and `pixels` the size it is
/// drawn at, which differ on Retina. Simplification follows the displayed size,
/// not the pixel count: a 16 point slot needs the simpler shape whether it is
/// rendered at 16 pixels or 32.
private func drawIcon(_ ctx: CGContext, points: Int, pixels: Int) {
    ctx.scaleBy(x: CGFloat(pixels) / grid, y: CGFloat(pixels) / grid)
    drawPlate(ctx)

    let mid = grid / 2
    // At 16 points three wisps blur into each other, so drop to two and fatten
    // them. The silhouette still says smoke.
    let simplified = points <= 16

    let nearBase: CGFloat = 262
    let nearTop: CGFloat = 762
    strokeGradient(ctx,
                   wisp(cx: simplified ? mid - 70 : mid, base: nearBase, top: nearTop,
                        amp: simplified ? 58 : 48),
                   width: simplified ? 96 : 70,
                   bottom: nearWispBottom, top: nearWispTop,
                   baseY: nearBase, topY: nearTop)

    let farBase: CGFloat = 302
    let farTop: CGFloat = 636
    let offsets: [CGFloat] = simplified ? [190] : [-200, 200]
    for dx in offsets {
        strokeGradient(ctx,
                       wisp(cx: mid + dx, base: farBase, top: farTop,
                            amp: simplified ? 40 : 33),
                       width: simplified ? 80 : 56,
                       bottom: farWispBottom, top: farWispTop,
                       baseY: farBase, topY: farTop)
    }
}

// MARK: - Output

private func writePNG(points: Int, pixels: Int, to url: URL) throws {
    guard let ctx = CGContext(data: nil, width: pixels, height: pixels,
                              bitsPerComponent: 8, bytesPerRow: 0,
                              space: CGColorSpaceCreateDeviceRGB(),
                              bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else {
        throw CocoaError(.fileWriteUnknown)
    }
    drawIcon(ctx, points: points, pixels: pixels)
    guard let image = ctx.makeImage() else { throw CocoaError(.fileWriteUnknown) }
    let rep = NSBitmapImageRep(cgImage: image)
    rep.size = NSSize(width: pixels, height: pixels)
    guard let data = rep.representation(using: .png, properties: [:]) else {
        throw CocoaError(.fileWriteUnknown)
    }
    try data.write(to: url)
}

/// One entry per slot macOS asks for. Every slot gets its own file even where
/// two would render identically: actool drops a whole size family if any of its
/// slots names a file another slot already used, and does so silently.
private let slots: [(point: Int, scale: Int)] = [
    (16, 1), (16, 2), (32, 1), (32, 2),
    (128, 1), (128, 2), (256, 1), (256, 2), (512, 1), (512, 2),
]

private func filename(_ slot: (point: Int, scale: Int)) -> String {
    let suffix = slot.scale == 1 ? "" : "@\(slot.scale)x"
    return "icon_\(slot.point)x\(slot.point)\(suffix).png"
}

private func contentsJSON() -> String {
    let images = slots.map { slot in
        """
            {
              "filename" : "\(filename(slot))",
              "idiom" : "mac",
              "scale" : "\(slot.scale)x",
              "size" : "\(slot.point)x\(slot.point)"
            }
        """
    }
    return """
    {
      "images" : [
    \(images.joined(separator: ",\n"))
      ],
      "info" : {
        "author" : "scripts/make-icon.swift",
        "version" : 1
      }
    }

    """
}

let root = URL(fileURLWithPath: #filePath)
    .deletingLastPathComponent()
    .deletingLastPathComponent()
let iconSet = root
    .appendingPathComponent("Fumes/Assets.xcassets/AppIcon.appiconset")

// Rebuilt from scratch, so a renamed or dropped slot cannot leave a stale PNG
// behind for actool to pick up.
try? FileManager.default.removeItem(at: iconSet)
try FileManager.default.createDirectory(at: iconSet, withIntermediateDirectories: true)

for slot in slots {
    try writePNG(points: slot.point, pixels: slot.point * slot.scale,
                 to: iconSet.appendingPathComponent(filename(slot)))
}
try contentsJSON().write(to: iconSet.appendingPathComponent("Contents.json"),
                         atomically: true, encoding: .utf8)

print("Wrote \(slots.count) slots to \(iconSet.path)")
