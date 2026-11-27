import Foundation
import KettikCore
import KettikTestSupport
import Testing
@testable import KettikUI

/// End-to-end check on a real Wine: the same model calls the window buttons make
/// (“Create Bottle”, “Add Game”, “Play”, “Stop”).
/// Slow (about a minute) and opens windows on screen, so it is enabled separately:
///   bash scripts/build_tests.sh
///   KETTIK_REAL_WINE=1 bash scripts/test.sh --filter RealWineTests
/// Tests run one at a time: they open windows and share one screen.
@MainActor
@Suite(.serialized, .enabled(if: ProcessInfo.processInfo.environment["KETTIK_REAL_WINE"] == "1",
                             "KETTIK_REAL_WINE is not set"))
final class RealWineTests {
    private let home = URL(fileURLWithPath: NSTemporaryDirectory())
        .appendingPathComponent("kettik-real-\(UUID().uuidString)")

    deinit {
        // Stop everything that may be left in the test bottles and remove them.
        let manager = BottleManager(paths: AppPaths(home: home))
        for bottle in manager.bottles.list() { try? manager.kill(name: bottle.name) }
        try? FileManager.default.removeItem(at: home)
    }

    struct MissingPrerequisite: Error, CustomStringConvertible {
        let description: String
    }

    func gfxTest() throws -> String {
        // Tests/KettikUITests/RealWineTests.swift → the project root is three levels up.
        let root = URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
        let exe = root.appendingPathComponent("build/gfx_test.exe")
        guard FileManager.default.fileExists(atPath: exe.path) else {
            throw MissingPrerequisite(description: "no build/gfx_test.exe — run bash scripts/build_tests.sh first")
        }
        return exe.path
    }

    func runGraphicsTest(runtimeID: String, expectedGraphics: GraphicsBackend) async throws {
        let exe = try gfxTest()
        let model = AppModel(manager: BottleManager(paths: AppPaths(home: home)))
        guard model.runtimes.contains(where: { $0.id == runtimeID }) else {
            throw MissingPrerequisite(description: "build \(runtimeID) is not installed")
        }

        let created = await model.createBottle(name: "t-\(runtimeID)", runtimeID: runtimeID)
        expectTrue(created, model.errorMessage ?? "")
        expectEqual(model.bottle(named: "t-\(runtimeID)")?.graphics, expectedGraphics)

        var game = try unwrap(model.addGame(name: "gfx \(runtimeID)", executable: exe, bottle: "t-\(runtimeID)"))
        game.arguments = ["2"]
        model.update(game)

        model.launch(game.id)
        expectTrue(model.running.contains(game.id))
        await model.waitForRun(game.id)

        let summary = try unwrap(model.lastRun[game.id], model.errorMessage ?? "")
        let output = (try? String(contentsOf: WineRunner.stdoutFile(for: summary.logFile), encoding: .utf8)) ?? ""
        expectEqual(summary.exitCode, 0, output)
        expectTrue(output.contains("RESULT PASS"), output)
        expectTrue(output.contains("D3D11: frame rendered correctly"), output)
        expectEqual(model.statusText(for: game.id), "Finished without errors")
        expectEqual(LogDiagnostics.diagnose(model.logTail(for: game.id)), [],
                       "a successful launch should not show warnings")
    }

    @Test func testD3DMetalThroughModel() async throws {
        try await runGraphicsTest(runtimeID: "gptk", expectedGraphics: .d3dmetal)
    }

    @Test func testDXVKThroughModel() async throws {
        try await runGraphicsTest(runtimeID: "crossover", expectedGraphics: .dxvk)
    }

    @Test func testStopClosesRunningProgram() async throws {
        let model = AppModel(manager: BottleManager(paths: AppPaths(home: home)))
        guard model.runtimes.contains(where: { $0.id == "gptk" }) else {
            throw MissingPrerequisite(description: "the gptk build is not installed")
        }
        let created = await model.createBottle(name: "t-stop", runtimeID: "gptk")
        expectTrue(created, model.errorMessage ?? "")
        let game = try unwrap(model.addGame(name: "notepad", executable: "notepad", bottle: "t-stop"))

        model.launch(game.id)
        try await Task.sleep(for: .seconds(5))
        expectTrue(model.running.contains(game.id), "Notepad must stay open until it is stopped")

        let stopRequested = Date()
        model.stop(game.id)
        await model.waitForRun(game.id)
        expectLess(Date().timeIntervalSince(stopRequested), 15)
        expectEqual(model.lastRun[game.id]?.stoppedByUser, true)
        expectEqual(model.statusText(for: game.id), "Stopped")
    }
}
