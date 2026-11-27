import KettikCore
import KettikTestSupport
import Foundation
import Testing
@testable import KettikUI

@MainActor
@Suite final class AppModelTests {
    // The Sandbox directory is removed when the object is released. Each test gets its own instance
    // of this class, which keeps the directory until the end of the test, even if the test doesn't use it.
    private var sandboxes: [Sandbox] = []

    /// Model with a fake Wine: gptk and crossover builds, DXVK, and a ready “main” bottle.
    func makeModel() async throws -> (AppModel, Sandbox) {
        let box = try Sandbox()
        sandboxes.append(box)
        try box.addRuntime(.gptk, wineName: "wine64", d3dMetal: true)
        try box.addRuntime(.crossover)
        try box.addDXVK()
        let model = AppModel(manager: box.manager)
        let created = await model.createBottle(name: "main", runtimeID: "gptk")
        expectTrue(created)
        return (model, box)
    }

    @Test func testStartsEmptyAndFindsRuntimes() throws {
        let box = try Sandbox()
        try box.addRuntime(.crossover)
        let model = AppModel(manager: box.manager)
        expectEqual(model.runtimes.map(\.id), ["crossover"])
        expectFalse(model.dxvkAvailable)
        expectEqual(model.graphicsOptions(for: model.runtimes[0]), [.wined3d], "without DXVK it must not be offered")
        expectEqual(model.bottles, [])
        expectEqual(model.profiles, [])
        expectNil(model.selection)
    }

    @Test func testInstallVisualCppMarksBottle() async throws {
        let (model, box) = try await makeModel()
        let installer = PEBuilder.make(is64Bit: false)
        let sample = box.root.appendingPathComponent("sample.exe")
        try installer.write(to: sample)
        let sum = try ComponentDownloader.sha256(of: sample)
        model.componentDownloader = ComponentDownloader(cache: box.root.appendingPathComponent("cache")) { url in
            let file = FileManager.default.temporaryDirectory.appendingPathComponent("fake-\(UUID().uuidString)")
            try installer.write(to: file)
            return (file, URL(string: "https://download.visualstudio.microsoft.com/download/pr/1/\(sum)/\(url.lastPathComponent)")!)
        }
        expectFalse(model.hasComponent(.vcrun2022, bottle: "main"))
        expectTrue(AppModel.installPrompt(.vcrun2022, bottle: "main").contains("from Microsoft"))

        let installed = await model.install(.vcrun2022, bottle: "main")
        expectTrue(installed, model.errorMessage ?? "")
        expectTrue(model.hasComponent(.vcrun2022, bottle: "main"))
        expectNil(model.busy)
        expectNil(model.errorMessage)
    }

    @Test func testInstallFailureIsShown() async throws {
        let (model, box) = try await makeModel()
        model.componentDownloader = ComponentDownloader(cache: box.root.appendingPathComponent("cache")) { _ in
            throw ComponentError.downloadFailed("no network")
        }
        let installed = await model.install(.vcrun2022, bottle: "main")
        expectFalse(installed)
        expectEqual(model.errorMessage, "Could not download the installer: no network")
        expectFalse(model.hasComponent(.vcrun2022, bottle: "main"))
        expectNil(model.busy)
    }

    @Test func testCreateBottleReportsErrors() async throws {
        let (model, _) = try await makeModel()
        expectEqual(model.bottles.map(\.name), ["main"])
        expectNil(model.busy)
        let duplicate = await model.createBottle(name: "main", runtimeID: "gptk")
        expectFalse(duplicate)
        expectEqual(model.errorMessage, "Bottle “main” already exists")
        model.errorMessage = nil
        let badName = await model.createBottle(name: "my bottle", runtimeID: "gptk")
        expectFalse(badName)
        expectNotNil(model.errorMessage)
        expectEqual(model.bottles.map(\.name), ["main"])
    }

    @Test func testAddGameValidatesAndSelects() async throws {
        let (model, _) = try await makeModel()
        expectNil(model.addGame(name: "  ", executable: "C:\\g.exe", bottle: "main"))
        expectNil(model.addGame(name: "Game", executable: "", bottle: "main"))
        expectNil(model.addGame(name: "Game", executable: "C:\\g.exe", bottle: "none"))
        expectEqual(model.profiles, [])

        model.errorMessage = nil
        let game = try unwrap(model.addGame(name: " Game ", executable: "C:\\g.exe", bottle: "main"))
        expectEqual(game.name, "Game")
        expectEqual(model.selection, game.id)
        expectNil(model.errorMessage)
        expectEqual(model.statusText(for: game.id), "Ready to play")

        expectNil(model.addGame(name: "game", executable: "C:\\other.exe", bottle: "main"))
        expectEqual(model.errorMessage, "A game named “game” already exists")
        expectEqual(model.profiles.count, 1)
    }

    @Test func testNewGameGetsESyncOnlyWhereRuntimeSupportsIt() async throws {
        let box = try Sandbox()
        sandboxes.append(box)
        try box.addRuntime(.gptk, wineName: "wine64", d3dMetal: true, sync: true)
        try box.addRuntime(.staging)
        try box.addDXVK()
        let model = AppModel(manager: box.manager)
        let fast = await model.createBottle(name: "fast", runtimeID: "gptk")
        let plain = await model.createBottle(name: "plain", runtimeID: "staging")
        expectTrue(fast && plain, model.errorMessage ?? "")

        expectEqual(model.syncSupport(forBottle: "fast"), SyncSupport(esync: true, msync: true))
        expectEqual(model.syncSupport(forBottle: "plain"), SyncSupport.none)
        expectEqual(model.syncSupport(forBottle: "missing"), SyncSupport.none)
        expectEqual(model.addGame(name: "A", executable: "a.exe", bottle: "fast")?.esync, true)
        expectEqual(model.addGame(name: "B", executable: "b.exe", bottle: "plain")?.esync, false)
        expectEqual(model.profiles.map(\.msync), [false, false], "MSync does not turn on by itself")
    }

    @Test func testOpeningAppEnablesESyncInOldProfiles() async throws {
        let box = try Sandbox()
        sandboxes.append(box)
        try box.addRuntime(.gptk, wineName: "wine64", d3dMetal: true, sync: true)
        try box.manager.create(name: "main", runtimeID: "gptk")
        try box.manager.profiles.save(GameProfile(name: "Old", bottle: "main", executable: "old.exe"))

        let model = AppModel(manager: box.manager)
        expectEqual(model.profiles.map(\.esync), [true], "an old profile gets ESync when the app opens")

        var game = try unwrap(model.profiles.first)
        game.esync = false
        model.update(game)
        expectEqual(AppModel(manager: box.manager).profiles.map(\.esync), [false],
                    "ESync turned off by hand does not come back on the next launch")
    }

    @Test func testUpdatePersistsAndIgnoresEmptyName() async throws {
        let (model, box) = try await makeModel()
        var game = try unwrap(model.addGame(name: "Game", executable: "C:\\g.exe", bottle: "main"))
        game.metalHUD = true
        game.arguments = ["-windowed"]
        model.update(game)
        expectEqual(try ProfileStore(paths: box.paths).find("Game"), game, "changes must reach the disk")

        var unnamed = game
        unnamed.name = " "
        model.update(unnamed)
        expectEqual(model.profile(game.id)?.name, "Game")
    }

    @Test func testLaunchRecordsResultAndLog() async throws {
        let (model, _) = try await makeModel()
        let game = try unwrap(model.addGame(name: "Game", executable: "C:\\g.exe", bottle: "main"))
        expectEqual(model.logTail(for: game.id), "")

        model.launch(game.id)
        expectTrue(model.running.contains(game.id))
        expectEqual(model.statusText(for: game.id), "Running")
        await model.waitForRun(game.id)

        expectFalse(model.running.contains(game.id))
        let summary = try unwrap(model.lastRun[game.id])
        expectEqual(summary.exitCode, 0)
        expectFalse(summary.stoppedByUser)
        expectEqual(model.statusText(for: game.id), "Finished without errors")
        expectEqual(model.logTail(for: game.id), "to-stderr\n")
        expectEqual(model.logFile(for: game.id), summary.logFile)
    }

    @Test func testFailedExitCodeIsShown() async throws {
        let (model, _) = try await makeModel()
        let game = try unwrap(model.addGame(name: "Broken", executable: "fail", bottle: "main"))
        model.launch(game.id)
        await model.waitForRun(game.id)
        expectEqual(model.lastRun[game.id]?.exitCode, 7)
        expectEqual(model.statusText(for: game.id), "Finished with code 7")
        expectEqual(model.logTail(for: game.id), "boom\n")
    }

    @Test func testStopEndsRunningGame() async throws {
        let (model, box) = try await makeModel()
        var game = try unwrap(model.addGame(name: "Long", executable: "sleep", bottle: "main"))
        game.arguments = ["30"]
        model.update(game)

        let started = Date()
        model.launch(game.id)
        model.stop(game.id)
        await model.waitForRun(game.id)

        expectLess(Date().timeIntervalSince(started), 10)
        expectEqual(model.lastRun[game.id]?.stoppedByUser, true)
        expectEqual(model.statusText(for: game.id), "Stopped")
        // Stopping also ends the bottle's other processes through wineserver -k.
        let calls = box.paths.bottleDirectory("main").appendingPathComponent("wineserver.calls")
        for _ in 0..<50 where !box.read(calls).contains("-k") {
            try await Task.sleep(for: .milliseconds(100))
        }
        expectTrue(box.read(calls).contains("-k"))
    }

    @Test func testCannotDeleteWhileRunning() async throws {
        let (model, _) = try await makeModel()
        var game = try unwrap(model.addGame(name: "Long", executable: "sleep", bottle: "main"))
        game.arguments = ["30"]
        model.update(game)
        model.launch(game.id)

        model.deleteGame(game.id)
        expectEqual(model.errorMessage, "Stop the game first")
        expectEqual(model.profiles.count, 1)
        model.errorMessage = nil
        let deleted = await model.deleteBottle("main")
        expectFalse(deleted)
        expectEqual(model.bottles.map(\.name), ["main"])

        model.stop(game.id)
        await model.waitForRun(game.id)
        model.deleteGame(game.id)
        expectEqual(model.profiles, [])
    }

    @Test func testLaunchWithMissingBottleShowsError() async throws {
        let (model, box) = try await makeModel()
        let game = try unwrap(model.addGame(name: "Game", executable: "C:\\g.exe", bottle: "main"))
        try FileManager.default.removeItem(at: box.paths.bottleDirectory("main"))
        model.reload()
        expectEqual(model.statusText(for: game.id), "Bottle “main” not found")
        model.launch(game.id)
        expectFalse(model.running.contains(game.id))
        expectEqual(model.errorMessage, "Bottle “main” not found")
    }

    @Test func testDeleteBottleRemovesItsGames() async throws {
        let (model, _) = try await makeModel()
        let second = await model.createBottle(name: "dx", runtimeID: "crossover")
        expectTrue(second)
        expectEqual(model.bottle(named: "dx")?.graphics, .dxvk)
        let kept = try unwrap(model.addGame(name: "Kept", executable: "a.exe", bottle: "dx"))
        _ = try unwrap(model.addGame(name: "Gone", executable: "b.exe", bottle: "main"))

        let deleted = await model.deleteBottle("main")
        expectTrue(deleted)
        expectEqual(model.bottles.map(\.name), ["dx"])
        expectEqual(model.profiles.map(\.name), ["Kept"])
        expectEqual(model.selection, kept.id)
        expectNil(model.busy)
    }
}

@Suite struct TextParsingTests {
    @Test func testKeyValueParse() {
        expectEqual(KeyValueText.parse("d3dcompiler_47=n,b; xinput1_3 = n\n\nbroken;=x; empty="),
                       ["d3dcompiler_47": "n,b", "xinput1_3": "n", "empty": ""])
        expectEqual(KeyValueText.parse(""), [:])
    }

    @Test func testEnvironmentKeepsSemicolonsInValues() {
        expectEqual(KeyValueText.parse("WINEPATH=C:\\a;C:\\b\nDXVK_HUD=fps", separators: .newlines),
                       ["WINEPATH": "C:\\a;C:\\b", "DXVK_HUD": "fps"])
    }

    @Test func testKeyValueRoundTrip() {
        let values = ["b": "2", "a": "n,b"]
        expectEqual(KeyValueText.format(values), "a=n,b; b=2")
        expectEqual(KeyValueText.parse(KeyValueText.format(values)), values)
        expectEqual(KeyValueText.parse(KeyValueText.format(values, separator: "\n"), separators: .newlines), values)
    }

    @Test func testArgumentSplit() {
        expectEqual(ArgumentText.split("-windowed  -w 1280"), ["-windowed", "-w", "1280"])
        expectEqual(ArgumentText.split("-game \"My Mod\" C:\\dir\\file.txt"), ["-game", "My Mod", "C:\\dir\\file.txt"])
        expectEqual(ArgumentText.split("  "), [])
        expectEqual(ArgumentText.split("-name \"\""), ["-name", ""])
    }

    @Test func testArgumentRoundTrip() {
        let arguments = ["-game", "My Mod", "", "C:\\dir\\file.txt"]
        expectEqual(ArgumentText.join(arguments), "-game \"My Mod\" \"\" C:\\dir\\file.txt")
        expectEqual(ArgumentText.split(ArgumentText.join(arguments)), arguments)
    }
}
