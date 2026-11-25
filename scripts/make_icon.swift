// Рисует значок Kettik и собирает из него Resources/AppIcon.icns.
//
//     swift scripts/make_icon.swift                  значок в расцветке по умолчанию
//     swift scripts/make_icon.swift violet           другая расцветка: sky, violet, dark
//     swift scripts/make_icon.swift --sheet файл.png все расцветки рядом, для выбора
//
// Значок — буква «K» из трёх скруглённых штрихов на скруглённом квадрате. Всё рисуется
// в векторе отдельно для каждого размера, поэтому мелкие значки не размыты.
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
    // Небесно-голубой с золотом.
    "sky": Palette(top: [0.16, 0.76, 0.88], bottom: [0.00, 0.50, 0.72], glyph: [1.00, 0.82, 0.20]),
    // Сине-фиолетовый с белым.
    "violet": Palette(top: [0.38, 0.48, 1.00], bottom: [0.45, 0.20, 0.86], glyph: [1.00, 1.00, 1.00]),
    // Графит с мятным.
    "dark": Palette(top: [0.19, 0.20, 0.25], bottom: [0.07, 0.07, 0.10], glyph: [0.32, 0.92, 0.72]),
]
let defaultPalette = "sky"
let order = ["sky", "violet", "dark"]

let space = CGColorSpace(name: CGColorSpace.sRGB)!

func color(_ rgb: [CGFloat], _ alpha: CGFloat = 1) -> CGColor {
    CGColor(colorSpace: space, components: [rgb[0], rgb[1], rgb[2], alpha])!
}

/// Скруглённый квадрат macOS: суперэллипс, а не дуги окружности, поэтому углы без «переломов».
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

/// Рисует значок в квадрате 1024×1024 единиц; `scale` — сколько точек приходится на единицу
/// (тени задаются в точках и сами за масштабом не следуют).
func drawIcon(_ context: CGContext, palette: Palette, scale: CGFloat) {
    let plate = squircle(center: 512, half: 412)

    // Подложка с мягкой тенью, как у штатных значков macOS.
    context.saveGState()
    context.setShadow(offset: CGSize(width: 0, height: -10 * scale), blur: 22 * scale,
                      color: CGColor(colorSpace: space, components: [0, 0, 0, 0.30]))
    context.addPath(plate)
    context.setFillColor(color(palette.bottom))
    context.fillPath()
    context.restoreGState()

    // Заливка сверху вниз и лёгкий блик у верхнего края.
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

    // Буква «K»: стойка и две ветви.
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
    // Начало координат в левом верхнем углу: так привычнее задавать точки.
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
        guard arguments.count == 2 else { fail("Нужно имя файла: --sheet файл.png") }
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
        print("Расцветки слева направо: \(order.joined(separator: ", "))")
        exit(0)
    }

    let name = arguments.first ?? defaultPalette
    guard let palette = palettes[name] else {
        fail("Нет расцветки «\(name)». Есть: \(order.joined(separator: ", "))")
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
    // Крупная картинка рядом со значком: для README и сайта.
    try render(palette: palette, pixels: 1024, to: resources.appendingPathComponent("AppIcon.png"))

    let iconutil = Process()
    iconutil.executableURL = URL(fileURLWithPath: "/usr/bin/iconutil")
    let output = resources.appendingPathComponent("AppIcon.icns")
    iconutil.arguments = ["-c", "icns", iconset.path, "-o", output.path]
    try iconutil.run()
    iconutil.waitUntilExit()
    guard iconutil.terminationStatus == 0 else { fail("iconutil завершился с кодом \(iconutil.terminationStatus)") }
    print("Готово: \(output.path) (расцветка \(name))")
} catch {
    fail("Не удалось собрать значок: \(error.localizedDescription)")
}
