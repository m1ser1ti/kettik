import AppKit
import KettikCore
import KettikTestSupport
import SwiftUI
import Foundation
import Testing
@testable import KettikUI

/// Отрисовывает окна приложения в PNG, чтобы интерфейс можно было посмотреть без запуска приложения.
/// Картинка приблизительная: боковой список игр и часть цветов этим способом не передаются.
/// Она годится, чтобы проверить состав и расположение элементов, но не внешний вид.
/// Работает только при заданной переменной KETTIK_SNAPSHOT_DIR, в обычном прогоне тестов пропускается:
///   KETTIK_SNAPSHOT_DIR=build/snapshots bash scripts/test.sh --filter SnapshotTests
@MainActor
@Suite(.serialized, .enabled(if: !(ProcessInfo.processInfo.environment["KETTIK_SNAPSHOT_DIR"] ?? "").isEmpty,
                             "KETTIK_SNAPSHOT_DIR не задана"))
final class SnapshotTests {
    private var sandboxes: [Sandbox] = []

    func outputDirectory() throws -> URL {
        let url = URL(fileURLWithPath: ProcessInfo.processInfo.environment["KETTIK_SNAPSHOT_DIR"] ?? "")
        try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
        return url
    }

    func render<V: View>(_ view: V, size: CGSize, to file: URL) throws {
        _ = NSApplication.shared
        let hosting = NSHostingView(rootView: view.frame(width: size.width, height: size.height))
        let window = NSWindow(contentRect: CGRect(origin: .zero, size: size),
                              styleMask: [.titled, .fullSizeContentView], backing: .buffered, defer: false)
        window.appearance = NSAppearance(named: .aqua)
        window.backgroundColor = .windowBackgroundColor
        window.contentView = hosting
        hosting.wantsLayer = true
        window.orderBack(nil)
        // SwiftUI раскладывает и подгружает содержимое за несколько проходов цикла событий.
        for _ in 0..<8 {
            hosting.layoutSubtreeIfNeeded()
            RunLoop.current.run(until: Date().addingTimeInterval(0.15))
        }
        // Рисуем дерево слоёв целиком: cacheDisplay не захватывает текст и кнопки SwiftUI.
        let scale: CGFloat = 2
        let width = Int(size.width * scale), height = Int(size.height * scale)
        let context = try unwrap(CGContext(
            data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: 0,
            space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue))
        context.setFillColor(NSColor.windowBackgroundColor.usingColorSpace(.deviceRGB)?.cgColor ?? .white)
        context.fill(CGRect(x: 0, y: 0, width: width, height: height))
        context.scaleBy(x: scale, y: scale)
        // Слой окна SwiftUI перевёрнут относительно системы координат CoreGraphics.
        context.translateBy(x: 0, y: size.height)
        context.scaleBy(x: 1, y: -1)
        try unwrap(hosting.layer).render(in: context)
        let image = try unwrap(context.makeImage())
        let png = try unwrap(NSBitmapImageRep(cgImage: image).representation(using: .png, properties: [:]))
        try png.write(to: file)
        window.orderOut(nil)
    }

    func makeModel(withGames: Bool) async throws -> AppModel {
        let box = try Sandbox()
        sandboxes.append(box)
        try box.addRuntime(.gptk, wineName: "wine64", d3dMetal: true)
        try box.addRuntime(.crossover)
        try box.addDXVK()
        let model = AppModel(manager: box.manager)
        guard withGames else { return model }
        _ = await model.createBottle(name: "main", runtimeID: "gptk")
        _ = await model.createBottle(name: "dx", runtimeID: "crossover")
        _ = model.addGame(name: "Old Shooter", executable: "/Games/Old Shooter/shooter.exe", bottle: "dx")
        var game = try unwrap(model.addGame(name: "Graphics Test", executable: "fail", bottle: "main"))
        game.arguments = ["-windowed"]
        game.metalHUD = true
        model.update(game)
        model.launch(game.id)
        await model.waitForRun(game.id)
        model.selection = game.id
        return model
    }

    @Test func testMainWindowWithGames() async throws {
        let dir = try outputDirectory()
        let model = try await makeModel(withGames: true)
        try render(ContentView().environmentObject(model), size: CGSize(width: 960, height: 680),
                   to: dir.appendingPathComponent("main.png"))
    }

    @Test func testMainWindowEmpty() async throws {
        let dir = try outputDirectory()
        let model = try await makeModel(withGames: false)
        try render(ContentView().environmentObject(model), size: CGSize(width: 960, height: 680),
                   to: dir.appendingPathComponent("empty.png"))
    }

    @Test func testSheets() async throws {
        let dir = try outputDirectory()
        let model = try await makeModel(withGames: true)
        try render(BottlesSheet().environmentObject(model), size: CGSize(width: 520, height: 520),
                   to: dir.appendingPathComponent("bottles.png"))
        try render(AddGameSheet(showBottles: .constant(false)).environmentObject(model),
                   size: CGSize(width: 520, height: 300), to: dir.appendingPathComponent("add-game.png"))
    }
}
