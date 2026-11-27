// Builds the Kettik icon from a ready-made picture (for example, from an image generator).
//
//     swift scripts/import_icon.swift picture.png [--inset 0.02] [--exponent 5]
//
// The picture is searched for a tile whose brightness clearly differs from the background. The tile is cut out,
// trimmed with its own superellipse mask (corners become transparent) and placed on the macOS icon grid
// (an 824 tile in 1024) with a soft shadow. Output: Resources/AppIcon.icns,
// Resources/AppIcon.png (1024) and a copy of the source as Resources/AppIcon-source.<extension>.
import CoreGraphics
import Foundation
import ImageIO
import UniformTypeIdentifiers

func fail(_ message: String) -> Never {
    FileHandle.standardError.write(Data((message + "\n").utf8))
    exit(1)
}

var arguments = Array(CommandLine.arguments.dropFirst())
func option(_ name: String, _ fallback: Double) -> Double {
    guard let index = arguments.firstIndex(of: name), index + 1 < arguments.count,
          let value = Double(arguments[index + 1]) else { return fallback }
    arguments.removeSubrange(index...index + 1)
    return value
}
// How far to inset into the detected tile so the background doesn't get into the mask: a fraction of the side.
let inset = option("--inset", 0.02)
// Corner shape: 5 matches macOS icons; lower is rounder.
let exponent = CGFloat(option("--exponent", 5))
guard let sourcePath = arguments.first else { fail("Specify a picture: swift scripts/import_icon.swift file.png") }
let sourceURL = URL(fileURLWithPath: sourcePath)
let root = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
let space = CGColorSpace(name: CGColorSpace.sRGB)!

guard let imageSource = CGImageSourceCreateWithURL(sourceURL as CFURL, nil),
      let source = CGImageSourceCreateImageAtIndex(imageSource, 0, nil) else { fail("Could not open \(sourcePath)") }

// Pixels in RGBA. The context is not flipped: the first buffer row is the top of the picture.
let width = source.width, height = source.height
var pixels = [UInt8](repeating: 0, count: width * height * 4)
pixels.withUnsafeMutableBytes { buffer in
    let reader = CGContext(data: buffer.baseAddress, width: width, height: height, bitsPerComponent: 8,
                           bytesPerRow: width * 4, space: space,
                           bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
    reader.draw(source, in: CGRect(x: 0, y: 0, width: width, height: height))
}
func brightness(_ x: Int, _ y: Int) -> Int {
    let i = (y * width + x) * 4
    return (Int(pixels[i]) + Int(pixels[i + 1]) + Int(pixels[i + 2])) / 3
}

// The background is taken from the picture's corners. The tile is everything that clearly differs from it.
let corners = [brightness(2, 2), brightness(width - 3, 2), brightness(2, height - 3), brightness(width - 3, height - 3)]
let background = corners.reduce(0, +) / corners.count
func isTile(_ x: Int, _ y: Int) -> Bool { abs(brightness(x, y) - background) > 110 }
// A row or column belongs to the tile if it has many such pixels (shadow and noise don't count).
let minimumRun = max(8, min(width, height) / 10)
let rows = (0..<height).filter { y in (0..<width).reduce(0) { $0 + (isTile($1, y) ? 1 : 0) } >= minimumRun }
let columns = (0..<width).filter { x in (0..<height).reduce(0) { $0 + (isTile(x, $1) ? 1 : 0) } >= minimumRun }
guard let top = rows.first, let bottom = rows.last, let left = columns.first, let right = columns.last else {
    fail("Could not find the tile: background and icon are too similar in brightness")
}
let side = Double(min(right - left, bottom - top) + 1)
let centerX = Double(left + right + 1) / 2, centerY = Double(top + bottom + 1) / 2
let cropSide = side * (1 - 2 * inset)
// CGImage.cropping uses a top-left origin, like the pixel buffer.
let crop = CGRect(x: centerX - cropSide / 2, y: centerY - cropSide / 2, width: cropSide, height: cropSide).integral
guard let tile = source.cropping(to: crop) else { fail("Could not cut out the tile") }
print("Tile: \(left),\(top)–\(right),\(bottom); cropped \(Int(crop.width))×\(Int(crop.height)); background brightness \(background)")

func squircle(center: CGFloat, half: CGFloat) -> CGPath {
    let path = CGMutablePath()
    let steps = 720
    for step in 0...steps {
        let angle = CGFloat(step) / CGFloat(steps) * 2 * .pi
        let c = cos(angle), s = sin(angle)
        let x = center + half * pow(abs(c), 2 / exponent) * (c < 0 ? -1 : 1)
        let y = center + half * pow(abs(s), 2 / exponent) * (s < 0 ? -1 : 1)
        if step == 0 { path.move(to: CGPoint(x: x, y: y)) } else { path.addLine(to: CGPoint(x: x, y: y)) }
    }
    path.closeSubpath()
    return path
}

func render(pixels size: Int, to url: URL) throws {
    let context = CGContext(data: nil, width: size, height: size, bitsPerComponent: 8, bytesPerRow: 0,
                            space: space, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
    context.interpolationQuality = .high
    let scale = CGFloat(size) / 1024
    context.scaleBy(x: scale, y: scale)
    let plate = squircle(center: 512, half: 412)
    // Shadow under the tile, like standard icons. The y axis points up here.
    context.saveGState()
    context.setShadow(offset: CGSize(width: 0, height: -10 * scale), blur: 22 * scale,
                      color: CGColor(colorSpace: space, components: [0, 0, 0, 0.35]))
    context.addPath(plate)
    context.setFillColor(CGColor(colorSpace: space, components: [0, 0, 0, 1])!)
    context.fillPath()
    context.restoreGState()
    context.saveGState()
    context.addPath(plate)
    context.clip()
    context.draw(tile, in: CGRect(x: 100, y: 100, width: 824, height: 824))
    context.restoreGState()
    guard let image = context.makeImage(),
          let destination = CGImageDestinationCreateWithURL(url as CFURL, UTType.png.identifier as CFString, 1, nil)
    else { throw CocoaError(.fileWriteUnknown) }
    CGImageDestinationAddImage(destination, image, nil)
    guard CGImageDestinationFinalize(destination) else { throw CocoaError(.fileWriteUnknown) }
}

do {
    let fm = FileManager.default
    let resources = root.appendingPathComponent("Resources")
    let iconset = fm.temporaryDirectory.appendingPathComponent("kettik-\(UUID().uuidString)")
        .appendingPathComponent("AppIcon.iconset")
    try fm.createDirectory(at: iconset, withIntermediateDirectories: true)
    defer { try? fm.removeItem(at: iconset.deletingLastPathComponent()) }
    for points in [16, 32, 128, 256, 512] {
        try render(pixels: points, to: iconset.appendingPathComponent("icon_\(points)x\(points).png"))
        try render(pixels: points * 2, to: iconset.appendingPathComponent("icon_\(points)x\(points)@2x.png"))
    }
    try render(pixels: 1024, to: resources.appendingPathComponent("AppIcon.png"))

    let copy = resources.appendingPathComponent("AppIcon-source.\(sourceURL.pathExtension.lowercased())")
    if copy.standardizedFileURL != sourceURL.standardizedFileURL {
        try? fm.removeItem(at: copy)
        try fm.copyItem(at: sourceURL, to: copy)
    }

    let iconutil = Process()
    iconutil.executableURL = URL(fileURLWithPath: "/usr/bin/iconutil")
    let output = resources.appendingPathComponent("AppIcon.icns")
    iconutil.arguments = ["-c", "icns", iconset.path, "-o", output.path]
    try iconutil.run()
    iconutil.waitUntilExit()
    guard iconutil.terminationStatus == 0 else { fail("iconutil exited with code \(iconutil.terminationStatus)") }
    print("Done: \(output.path)")
} catch {
    fail("Could not build the icon: \(error.localizedDescription)")
}
