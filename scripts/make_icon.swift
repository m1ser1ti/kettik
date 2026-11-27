// Draws the earlier Kettik "K" icon and builds Resources/AppIcon.icns from it.
//
//     swift scripts/make_icon.swift                  icon in the default palette
//     swift scripts/make_icon.swift violet           another palette: sky, violet, dark
//     swift scripts/make_icon.swift --sheet file.png all palettes side by side, to choose from
//
// The icon is the letter "K" made of three rounded strokes on a rounded square. Everything is drawn
// as vectors separately for each size, so small icons aren't blurry.
import CoreGraphics
import Foundation
import ImageIO
import UniformTypeIdentifiers

struct Palette {
    let top: [CGFloat]
    let bottom: [CGFloat]
    let glyph: [CGFloat]
}

let palettes: [String: Palette] = [
    // Sky blue with gold.
    "sky": Palette(top: [0.16, 0.76, 0.88], bottom: [0.00, 0.50, 0.72], glyph: [1.00, 0.82, 0.20]),
    // Blue-violet with white.
    "violet": Palette(top: [0.38, 0.48, 1.00], bottom: [0.45, 0.20, 0.86], glyph: [1.00, 1.00, 1.00]),
    // Graphite with mint.
    "dark": Palette(top: [0.19, 0.20, 0.25], bottom: [0.07, 0.07, 0.10], glyph: [0.32, 0.92, 0.72]),
]
let defaultPalette = "sky"
let order = ["sky", "violet", "dark"]

let space = CGColorSpace(name: CGColorSpace.sRGB)!

func color(_ rgb: [CGFloat], _ alpha: CGFloat = 1) -> CGColor {
    CGColor(colorSpace: space, components: [rgb[0], rgb[1], rgb[2], alpha])!
}

/// The macOS rounded square: a superellipse rather than circular arcs, so the corners have no "kinks".
func squircle(center: CGFloat, half: CGFloat) -> CGPath {
    let path = CGMutablePath()
    let exponent: CGFloat = 5
    let steps = 720
    for step in 0...steps {
        let angle = CGFloat(step) / CGFloat(steps) * 2 * .pi
        let cosine = cos(angle), sine = sin(angle)
        let x = center + half * pow(abs(cosine), 2 / exponent) * (cosine < 0 ? -1 : 1)
        let y = center + half * pow(abs(sine), 2 / exponent) * (sine < 0 ? -1 : 1)
        if step == 0 { path.move(to: CGPoint(x: x, y: y)) } else { path.addLine(to: CGPoint(x: x, y: y)) }
    }
    path.closeSubpath()
    return path
}

/// Draws the icon in a 1024×1024-unit square; `scale` is how many points there are per unit
/// (shadows are specified in points and don't follow the scale by themselves).
func drawIcon(_ context: CGContext, palette: Palette, scale: CGFloat) {
    let plate = squircle(center: 512, half: 412)

    // Base plate with a soft shadow, like standard macOS icons.
    context.saveGState()
    context.setShadow(offset: CGSize(width: 0, height: -10 * scale), blur: 22 * scale,
                      color: CGColor(colorSpace: space, components: [0, 0, 0, 0.30]))
    context.addPath(plate)
    context.setFillColor(color(palette.bottom))
    context.fillPath()
    context.restoreGState()

    // Top-to-bottom fill and a light highlight near the top edge.
    context.saveGState()
    context.addPath(plate)
    context.clip()
    let fill = CGGradient(colorsSpace: space, colors: [color(palette.top), color(palette.bottom)] as CFArray,
                          locations: [0, 1])!
    context.drawLinearGradient(fill, start: CGPoint(x: 512, y: 100), end: CGPoint(x: 512, y: 924), options: [])
    let shine = CGGradient(colorsSpace: space,
                           colors: [color([1, 1, 1], 0.16), color([1, 1, 1], 0)] as CFArray, locations: [0, 1])!
    context.drawLinearGradient(shine, start: CGPoint(x: 512, y: 100), end: CGPoint(x: 512, y: 480), options: [])
    context.restoreGState()

    // The letter "K": a stem and two arms.
    context.saveGState()
    context.setShadow(offset: CGSize(width: 0, height: -8 * scale), blur: 16 * scale,
                      color: CGColor(colorSpace: space, components: [0, 0, 0, 0.22]))
    context.setStrokeColor(color(palette.glyph))
    context.setLineWidth(100)
    context.setLineCap(.round)
    context.setLineJoin(.round)
    context.beginTransparencyLayer(auxiliaryInfo: nil)
    context.move(to: CGPoint(x: 376, y: 286))
    context.addLine(to: CGPoint(x: 376, y: 738))
    context.move(to: CGPoint(x: 656, y: 286))
    context.addLine(to: CGPoint(x: 400, y: 512))
    context.addLine(to: CGPoint(x: 656, y: 738))
    context.strokePath()
    context.endTransparencyLayer()
    context.restoreGState()
}

func makeContext(width: Int, height: Int) -> CGContext {
    let context = CGContext(data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: 0,
                            space: space, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
    // Origin in the top-left corner: it's more natural for specifying points.
    context.translateBy(x: 0, y: CGFloat(height))
    context.scaleBy(x: 1, y: -1)
    context.setShouldAntialias(true)
    context.interpolationQuality = .high
    return context
}

func writePNG(_ context: CGContext, to url: URL) throws {
    guard let image = context.makeImage(),
          let destination = CGImageDestinationCreateWithURL(url as CFURL, UTType.png.identifier as CFString, 1, nil)
    else { throw CocoaError(.fileWriteUnknown) }
    CGImageDestinationAddImage(destination, image, nil)
    guard CGImageDestinationFinalize(destination) else { throw CocoaError(.fileWriteUnknown) }
}

func render(palette: Palette, pixels: Int, to url: URL) throws {
    let context = makeContext(width: pixels, height: pixels)
    let scale = CGFloat(pixels) / 1024
    context.scaleBy(x: scale, y: scale)
    drawIcon(context, palette: palette, scale: scale)
    try writePNG(context, to: url)
}

func fail(_ message: String) -> Never {
    FileHandle.standardError.write(Data((message + "\n").utf8))
    exit(1)
}

let arguments = Array(CommandLine.arguments.dropFirst())
let root = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent()

do {
    if arguments.first == "--sheet" {
        guard arguments.count == 2 else { fail("A file name is required: --sheet file.png") }
        let tile = 512
        let context = makeContext(width: tile * order.count, height: tile)
        let scale = CGFloat(tile) / 1024
        for (index, name) in order.enumerated() {
            context.saveGState()
            context.translateBy(x: CGFloat(index * tile), y: 0)
            context.scaleBy(x: scale, y: scale)
            drawIcon(context, palette: palettes[name]!, scale: scale)
            context.restoreGState()
        }
        try writePNG(context, to: URL(fileURLWithPath: arguments[1]))
        print("Palettes from left to right: \(order.joined(separator: ", "))")
        exit(0)
    }

    let name = arguments.first ?? defaultPalette
    guard let palette = palettes[name] else {
        fail("No palette “\(name)”. Available: \(order.joined(separator: ", "))")
    }
    let resources = root.appendingPathComponent("Resources")
    let iconset = FileManager.default.temporaryDirectory
        .appendingPathComponent("kettik-\(UUID().uuidString)").appendingPathComponent("AppIcon.iconset")
    try FileManager.default.createDirectory(at: iconset, withIntermediateDirectories: true)
    try FileManager.default.createDirectory(at: resources, withIntermediateDirectories: true)
    defer { try? FileManager.default.removeItem(at: iconset.deletingLastPathComponent()) }

    for points in [16, 32, 128, 256, 512] {
        try render(palette: palette, pixels: points, to: iconset.appendingPathComponent("icon_\(points)x\(points).png"))
        try render(palette: palette, pixels: points * 2,
                   to: iconset.appendingPathComponent("icon_\(points)x\(points)@2x.png"))
    }
    // A large picture next to the icon: for the README and website.
    try render(palette: palette, pixels: 1024, to: resources.appendingPathComponent("AppIcon.png"))

    let iconutil = Process()
    iconutil.executableURL = URL(fileURLWithPath: "/usr/bin/iconutil")
    let output = resources.appendingPathComponent("AppIcon.icns")
    iconutil.arguments = ["-c", "icns", iconset.path, "-o", output.path]
    try iconutil.run()
    iconutil.waitUntilExit()
    guard iconutil.terminationStatus == 0 else { fail("iconutil exited with code \(iconutil.terminationStatus)") }
    print("Done: \(output.path) (palette \(name))")
} catch {
    fail("Could not build the icon: \(error.localizedDescription)")
}
