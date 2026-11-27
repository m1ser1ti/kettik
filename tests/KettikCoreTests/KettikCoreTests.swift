import Foundation
import Testing
import KettikTestSupport
@testable import KettikCore

@Suite struct RuntimeLocatorTests {
    @Test func testDiscoversOnlyInstalledRuntimes() throws {
        let box = try Sandbox()
        expectEqual(box.locator.discover(), [])
        try box.addRuntime(.gptk, wineName: "wine64", d3dMetal: true)
        try box.addRuntime(.staging)
        expectEqual(box.locator.discover().map(\.id), ["gptk", "staging"])
        expectNil(box.locator.runtime(id: "crossover"))
    }

    @Test func testGPTKUsesWine64AndD3DMetal() throws {
        let box = try Sandbox()
        try box.addRuntime(.gptk, wineName: "wine64", d3dMetal: true)
        let gptk = try unwrap(box.locator.runtime(id: "gptk"))
        expectEqual(gptk.wineBinary.lastPathComponent, "wine64")
        expectEqual(gptk.supportedGraphics, [.d3dmetal])
    }

    @Test func testCrossoverDefaultsToDXVK() throws {
        let box = try Sandbox()
        try box.addRuntime(.crossover)
        let crossover = try unwrap(box.locator.runtime(id: "crossover"))
        expectEqual(crossover.wineBinary.lastPathComponent, "wine")
        expectEqual(crossover.defaultGraphics, .dxvk)
        expectEqual(crossover.supportedGraphics, [.dxvk, .wined3d])
    }

    @Test func testReportsComponentVersions() throws {
        let box = try Sandbox()
        try box.addRuntime(.gptk, wineName: "wine64", d3dMetal: true)
        try box.addRuntime(.crossover)
        try box.addMono(to: .crossover, version: "8.1.0")
        try box.addMono(to: .crossover, version: "10.0.0")
        let gptk = try unwrap(box.locator.runtime(id: "gptk"))
        let crossover = try unwrap(box.locator.runtime(id: "crossover"))

        expectEqual(gptk.d3dMetalVersion, "3.0")
        expectNil(gptk.monoVersion)
        expectEqual(gptk.wineVersion(), "9.9", "the name in parentheses is not part of the version")
        expectEqual(gptk.versionSummary(wine: gptk.wineVersion()), "Wine 9.9, D3DMetal 3.0")

        expectNil(crossover.d3dMetalVersion)
        expectEqual(crossover.monoVersion, "10.0.0", "the newest version is taken, not the last alphabetically")
        expectEqual(crossover.versionSummary(), "Mono 10.0.0")

        expectEqual(Runtime.parseWineVersion("wine-7.7 (Game Porting Toolkit 1.1)\n"), "7.7")
        expectEqual(Runtime.parseWineVersion("wine-11.21 (Staging)"), "11.21")
        expectNil(Runtime.parseWineVersion("command not found"))
    }

    @Test func testRuntimeWithoutWineserverIsIgnored() throws {
        let box = try Sandbox()
        let relative = RuntimeLocator.knownRoots.first { $0.0 == .staging }!.1
        try box.write("#!/bin/sh", to: box.tools.appendingPathComponent(relative + "/bin/wine"), executable: true)
        expectEqual(box.locator.discover(), [])
    }

    @Test func testFindsNewestDXVK() throws {
        let box = try Sandbox()
        expectNil(box.locator.dxvkDirectory())
        try box.addDXVK(version: "dxvk-macOS-async-v1.10.3")
        try box.addDXVK(version: "dxvk-macOS-async-v1.09.0")
        try FileManager.default.createDirectory(
            at: box.tools.appendingPathComponent("dxvk-macOS/latest_dxvk-macOS"), withIntermediateDirectories: true)
        expectEqual(box.locator.dxvkDirectory()?.lastPathComponent, "dxvk-macOS-async-v1.10.3")
    }
}

@Suite struct LaunchPlannerTests {
    let paths = AppPaths(home: URL(fileURLWithPath: "/data/kettik"))
    let gptk = Runtime(kind: .gptk, root: URL(fileURLWithPath: "/tools/gptk"))
    let crossover = Runtime(kind: .crossover, root: URL(fileURLWithPath: "/tools/cx"))
    let base = ["PATH": "/usr/bin", "HOME": "/Users/u", "SECRET_TOKEN": "x", "LANG": "ru_RU.UTF-8"]

    @Test func testBaseEnvironment() {
        let bottle = Bottle(name: "main", runtimeID: "gptk", graphics: .d3dmetal)
        let env = LaunchPlanner.environment(bottle: bottle, runtime: gptk, paths: paths, base: base)
        expectEqual(env["WINEPREFIX"], "/data/kettik/bottles/main/prefix")
        expectEqual(env["WINESERVER"], "/tools/gptk/bin/wineserver")
        expectEqual(env["WINEDEBUG"], "fixme-all")
        expectEqual(env["PATH"], "/usr/bin")
        expectEqual(env["LANG"], "ru_RU.UTF-8")
        expectNil(env["SECRET_TOKEN"], "unrelated variables must not reach Wine")
        expectNil(env["WINEDLLOVERRIDES"])
        expectNil(env["MTL_HUD_ENABLED"])
    }

    @Test func testDXVKAddsNativeOverrides() {
        let bottle = Bottle(name: "b", runtimeID: "crossover", graphics: .dxvk)
        let env = LaunchPlanner.environment(bottle: bottle, runtime: crossover, paths: paths, base: base)
        expectEqual(env["WINEDLLOVERRIDES"], "d3d10core=n,b;d3d11=n,b")
    }

    @Test func testProfileSettings() {
        let bottle = Bottle(name: "b", runtimeID: "crossover", graphics: .dxvk)
        let profile = GameProfile(
            name: "Game", bottle: "b", executable: "C:\\game\\game.exe", arguments: ["-windowed"],
            metalHUD: true, esync: true, msync: true, frameRateLimit: 60,
            dllOverrides: ["d3dcompiler_47": "n,b", "d3d11": "b"],
            environment: ["WINEDEBUG": "+loaddll", "CUSTOM": "1"], wineDebug: "-all")
        let env = LaunchPlanner.environment(bottle: bottle, runtime: crossover, paths: paths, profile: profile, base: base)
        expectEqual(env["MTL_HUD_ENABLED"], "1")
        expectEqual(env["WINEESYNC"], "1")
        expectEqual(env["WINEMSYNC"], "1")
        expectEqual(env["DXVK_FRAME_RATE"], "60")
        expectEqual(env["WINEDLLOVERRIDES"], "d3d10core=n,b;d3d11=b;d3dcompiler_47=n,b",
                       "a profile override beats the graphics one")
        expectEqual(env["WINEDEBUG"], "+loaddll", "an explicit profile variable beats wineDebug")
        expectEqual(env["CUSTOM"], "1")
    }

    @Test func testFrameLimitIgnoredWithoutDXVK() {
        let bottle = Bottle(name: "b", runtimeID: "gptk", graphics: .d3dmetal)
        let profile = GameProfile(name: "G", bottle: "b", executable: "x.exe", frameRateLimit: 60)
        let env = LaunchPlanner.environment(bottle: bottle, runtime: gptk, paths: paths, profile: profile, base: base)
        expectNil(env["DXVK_FRAME_RATE"])
        expectNil(env["DXVK_ASYNC"])
        expectNil(env["DXVK_STATE_CACHE_PATH"])
    }

    @Test func testDXVKCacheAndLogsLiveInKettikFolder() throws {
        let bottle = Bottle(name: "b", runtimeID: "crossover", graphics: .dxvk)
        let id = try unwrap(UUID(uuidString: "0A0B0C0D-0000-0000-0000-000000000001"))
        let profile = GameProfile(id: id, name: "G", bottle: "b", executable: "x.exe")
        let env = LaunchPlanner.environment(bottle: bottle, runtime: crossover, paths: paths, profile: profile, base: base)
        expectEqual(env["DXVK_ASYNC"], "1")
        expectEqual(env["DXVK_STATE_CACHE_PATH"], "Z:\\data\\kettik\\shader-cache\\0a0b0c0d-0000-0000-0000-000000000001")
        expectEqual(env["DXVK_LOG_PATH"], "Z:\\data\\kettik\\bottles\\b\\logs")

        var quiet = profile
        quiet.dxvkAsync = false
        quiet.environment = ["DXVK_STATE_CACHE_PATH": "C:\\cache"]
        let custom = LaunchPlanner.environment(bottle: bottle, runtime: crossover, paths: paths, profile: quiet, base: base)
        expectNil(custom["DXVK_ASYNC"])
        expectEqual(custom["DXVK_STATE_CACHE_PATH"], "C:\\cache", "the profile variable wins")
    }

    @Test func testPlanForProfile() {
        let bottle = Bottle(name: "b", runtimeID: "crossover", graphics: .dxvk)
        let profile = GameProfile(name: "G", bottle: "b", executable: "C:\\g\\g.exe", arguments: ["-a", "b c"],
                                  workingDirectory: "/games/g")
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = .current
        let now = calendar.date(from: DateComponents(year: 2026, month: 11, day: 12, hour: 1, minute: 2, second: 3))!
        let plan = LaunchPlanner.plan(profile: profile, bottle: bottle, runtime: crossover, paths: paths, base: base, now: now)
        expectEqual(plan.arguments, ["C:\\g\\g.exe", "-a", "b c"])
        expectEqual(plan.workingDirectory?.path, "/games/g")
        expectEqual(plan.logFile.path, "/data/kettik/bottles/b/logs/run-20261112-010203.log")
    }

    @Test func testWorkingDirectoryDefaultsToExecutableFolder() throws {
        let box = try Sandbox()
        let exe = box.root.appendingPathComponent("My Game/game.exe")
        try box.write("MZ", to: exe)
        expectEqual(LaunchPlanner.workingDirectory(executable: exe.path, explicit: nil)?.path,
                       exe.deletingLastPathComponent().path)
        expectNil(LaunchPlanner.workingDirectory(executable: "C:\\windows\\notepad.exe", explicit: nil))
        expectNil(LaunchPlanner.workingDirectory(executable: "/no/such/file.exe", explicit: nil))
    }
}

@Suite struct StorageTests {
    @Test func testBottleNameValidation() {
        for good in ["main", "Game_1", "a-b", "X"] { expectNoThrow(try BottleName.validate(good)) }
        for bad in ["", "../etc", "a/b", "café", "a b", ".", String(repeating: "a", count: 65)] {
            expectThrows(try BottleName.validate(bad), bad)
        }
    }

    @Test func testBottleRoundTrip() throws {
        let box = try Sandbox()
        let store = BottleStore(paths: box.paths)
        expectEqual(store.list(), [])
        let created = Date(timeIntervalSince1970: 1_800_000_000)
        try store.save(Bottle(name: "zeta", runtimeID: "gptk", graphics: .d3dmetal, createdAt: created))
        try store.save(Bottle(name: "alpha", runtimeID: "crossover", graphics: .dxvk, createdAt: created))
        expectEqual(store.list().map(\.name), ["alpha", "zeta"])
        expectEqual(try store.load("zeta"), Bottle(name: "zeta", runtimeID: "gptk", graphics: .d3dmetal, createdAt: created))
        expectThrows(try store.load("nope")) { expectEqual($0 as? KettikError, .bottleNotFound("nope")) }
        expectThrows(try store.load("../x")) { expectEqual($0 as? KettikError, .invalidName("../x")) }
    }

    @Test func testProfileRoundTripAndLookup() throws {
        let box = try Sandbox()
        let store = ProfileStore(paths: box.paths)
        let profile = GameProfile(name: "Half-Life", bottle: "main", executable: "C:\\hl\\hl.exe",
                                  arguments: ["-console"], metalHUD: true, dllOverrides: ["d3d9": "n"])
        try store.save(profile)
        try store.save(GameProfile(name: "another", bottle: "main", executable: "a.exe"))
        expectEqual(store.list().map(\.name), ["another", "Half-Life"])
        expectEqual(try store.find("half-life"), profile)
        expectEqual(try store.find(profile.id.uuidString), profile)
        expectThrows(try store.find("missing"))
        try store.delete(profile.id)
        expectEqual(store.list().map(\.name), ["another"])
        expectThrows(try store.delete(profile.id))
    }

    @Test func testOldProfileFileWithoutNewFieldsStillLoads() throws {
        let json = #"{"name":"Old","bottle":"main","executable":"old.exe"}"#
        let profile = try JSONFiles.decoder.decode(GameProfile.self, from: Data(json.utf8))
        expectEqual(profile.name, "Old")
        expectEqual(profile.arguments, [])
        expectFalse(profile.metalHUD)
        expectEqual(profile.dllOverrides, [:])
        expectTrue(profile.dxvkAsync, "background shaders are on for old profiles too")
    }
}

@Suite struct WineRunnerTests {
    func makePlan(_ box: Sandbox, _ arguments: [String]) throws -> LaunchPlan {
        try box.addRuntime(.staging)
        let runtime = try unwrap(box.locator.runtime(id: "staging"))
        return LaunchPlan(executable: runtime.wineBinary, arguments: arguments,
                          environment: ["PATH": "/usr/bin:/bin", "WINEPREFIX": "/p"],
                          logFile: box.root.appendingPathComponent("logs/deep/run.log"))
    }

    @Test func testCapturesStdoutAndWritesStderrToLog() throws {
        let box = try Sandbox()
        let result = try WineRunner().run(try makePlan(box, ["game.exe", "-x"]))
        expectEqual(result.exitCode, 0)
        expectFalse(result.timedOut)
        expectTrue(result.stdout.contains("args:game.exe -x"), result.stdout)
        expectTrue(result.stdout.contains("prefix:/p"))
        expectFalse(result.stdout.contains("to-stderr"))
        expectEqual(box.read(result.logFile), "to-stderr\n")
        expectEqual(box.read(WineRunner.stdoutFile(for: result.logFile)), result.stdout)
    }

    @Test func testReportsExitCode() throws {
        let box = try Sandbox()
        let result = try WineRunner().run(try makePlan(box, ["fail"]))
        expectEqual(result.exitCode, 7)
        expectEqual(box.read(result.logFile), "boom\n")
    }

    @Test func testTimeoutStopsProcess() throws {
        let box = try Sandbox()
        let onTimeout = Flag()
        let started = Date()
        let result = try WineRunner().run(try makePlan(box, ["sleep", "30"]), timeout: 0.5,
                                          onTimeout: { onTimeout.raise() })
        expectTrue(result.timedOut)
        expectNotEqual(result.exitCode, 0)
        expectLess(Date().timeIntervalSince(started), 10)
        expectTrue(onTimeout.wait(timeout: 2), "onTimeout must be called")
    }

    @Test func testNoTimeoutFlagWhenProcessFinishesInTime() throws {
        let box = try Sandbox()
        let result = try WineRunner().run(try makePlan(box, ["game.exe"]), timeout: 30)
        expectFalse(result.timedOut)
        expectEqual(result.exitCode, 0)
    }

    @Test func testDoesNotHangWhenBackgroundProcessKeepsOutputOpen() throws {
        let box = try Sandbox()
        let started = Date()
        let result = try WineRunner().run(try makePlan(box, ["linger"]))
        expectEqual(result.stdout, "quick\n")
        expectLess(Date().timeIntervalSince(started), 2, "must not wait for background Wine processes")
    }

    @Test func testUsesWorkingDirectory() throws {
        let box = try Sandbox()
        var plan = try makePlan(box, ["game.exe"])
        let dir = box.root.appendingPathComponent("game dir")
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        plan.workingDirectory = dir
        // The macOS temporary directory is a symlink (/var → /private/var),
        // and `pwd -P` in the process prints the real path, so compare against realpath.
        let resolved = try unwrap(realpath(dir.path, nil))
        defer { free(resolved) }
        let expected = String(cString: resolved)
        let stdout = try WineRunner().run(plan).stdout
        expectTrue(stdout.contains("cwd:\(expected)\n"), "expected \(expected), output: \(stdout)")
    }

    @Test func testMissingExecutableThrows() throws {
        let box = try Sandbox()
        var plan = try makePlan(box, [])
        plan.executable = box.root.appendingPathComponent("no-such-wine")
        expectThrows(try WineRunner().run(plan))
    }
}

@Suite struct BottleManagerTests {
    @Test func testCreateWithDXVK() throws {
        let box = try Sandbox()
        try box.addRuntime(.crossover)
        try box.addDXVK()
        let bottle = try box.manager.create(name: "games", runtimeID: "crossover")
        expectEqual(bottle.graphics, .dxvk)
        expectEqual(try box.manager.bottles.load("games").runtimeID, "crossover")

        let system32 = box.paths.prefix("games").appendingPathComponent("drive_c/windows/system32")
        expectEqual(box.read(system32.appendingPathComponent("d3d11.dll")), "dxvk64-d3d11")
        expectEqual(box.read(system32.appendingPathComponent("d3d11.dll.orig")), "builtin\n")
        expectEqual(box.read(system32.appendingPathComponent("d3d10core.dll")), "dxvk64-d3d10core")
        let syswow64 = box.paths.prefix("games").appendingPathComponent("drive_c/windows/syswow64")
        expectEqual(box.read(syswow64.appendingPathComponent("d3d11.dll")), "dxvk32-d3d11")

        let logs = try FileManager.default.contentsOfDirectory(atPath: box.paths.logs("games").path)
        let initLog = try unwrap(logs.first { $0.hasPrefix("init-") && $0.hasSuffix(".log") })
        expectEqual(box.read(box.paths.logs("games").appendingPathComponent(initLog)),
                       "init-overrides=mscoree=;mshtml=\n",
                       "only Mono and Gecko are disabled during creation")
        expectEqual(box.read(box.paths.bottleDirectory("games").appendingPathComponent("wineserver.calls")), "--wait\n")
    }

    @Test func testCreateGPTKDefaultsToD3DMetal() throws {
        let box = try Sandbox()
        try box.addRuntime(.gptk, wineName: "wine64", d3dMetal: true)
        expectEqual(try box.manager.create(name: "g", runtimeID: "gptk").graphics, .d3dmetal)
    }

    @Test func testCreateInstallsDotNetFromRuntime() throws {
        let box = try Sandbox()
        try box.addRuntime(.crossover)
        try box.addDXVK()
        try box.addMono(to: .crossover, version: "8.1.0")
        try box.addMono(to: .crossover, version: "10.0.0")
        try box.manager.create(name: "net", runtimeID: "crossover")

        expectTrue(box.manager.hasDotNet(name: "net"))
        let calls = box.read(box.paths.bottleDirectory("net").appendingPathComponent("msiexec.calls"))
        expectTrue(calls.hasPrefix("msiexec /i Z:\\"), calls)
        expectTrue(calls.contains("\\wine-mono-10.0.0\\support\\winemono-support.msi /qn"),
                      "the newest Mono version is taken: \(calls)")
        let system32 = box.paths.prefix("net").appendingPathComponent("drive_c/windows/system32")
        expectEqual(box.read(system32.appendingPathComponent("d3d11.dll")), "dxvk64-d3d11",
                       "DXVK is installed after .NET as well")
    }

    @Test func testCreateWithoutMonoLeavesBottleUsable() throws {
        let box = try Sandbox()
        try box.addRuntime(.gptk, wineName: "wine64", d3dMetal: true)
        try box.manager.create(name: "plain", runtimeID: "gptk")
        expectFalse(box.manager.hasDotNet(name: "plain"))
        expectFalse(FileManager.default.fileExists(
            atPath: box.paths.bottleDirectory("plain").appendingPathComponent("msiexec.calls").path))
        expectFalse(try box.manager.addDotNet(name: "plain"), "the build has no Mono — nothing to add")
    }

    @Test func testAddDotNetToExistingBottle() throws {
        let box = try Sandbox()
        try box.addRuntime(.gptk, wineName: "wine64", d3dMetal: true)
        try box.manager.create(name: "old", runtimeID: "gptk")
        try box.addMono(to: .gptk, version: "7.4.1")
        expectTrue(try box.manager.addDotNet(name: "old"))
        expectTrue(box.manager.hasDotNet(name: "old"))
    }

    @Test func testCreateStopsWineWhenInitHangs() throws {
        let box = try Sandbox()
        try box.addRuntime(.staging, script: Sandbox.hangingWine)
        let manager = BottleManager(paths: box.paths, locator: box.locator, initTimeout: 0.5)
        let started = Date()
        expectThrows(try manager.create(name: "stuck", runtimeID: "staging", graphics: .wined3d)) { error in
            guard case .initTimedOut = error as? KettikError else {
                Issue.record("expected initTimedOut, got \(error)")
                return
            }
        }
        expectLess(Date().timeIntervalSince(started), 10, "creation must not wait for a hung Wine")
        expectEqual(box.read(box.paths.bottleDirectory("stuck").appendingPathComponent("wineserver.calls")), "-k\n",
                    "the Wine server is stopped and the --wait is skipped")
        expectEqual(manager.bottles.list(), [], "a hung bottle must not appear in the list")
        expectFalse(FileManager.default.fileExists(atPath: box.paths.prefix("stuck").path),
                    "the half-made prefix is removed")
        let logs = try FileManager.default.contentsOfDirectory(atPath: box.paths.logs("stuck").path)
        expectTrue(logs.contains { $0.hasPrefix("init-") }, "the log of the failed attempt is kept")

        // The same name can be used again, now with a working build.
        try box.addRuntime(.gptk, wineName: "wine64", d3dMetal: true)
        let retry = BottleManager(paths: box.paths, locator: box.locator)
        expectEqual(try retry.create(name: "stuck", runtimeID: "gptk").name, "stuck")
        expectThrows(try retry.create(name: "stuck", runtimeID: "gptk")) {
            expectEqual($0 as? KettikError, .bottleExists("stuck"))
        }
    }

    @Test func testCreateRejectsTooLongRuntimePath() throws {
        let box = try Sandbox()
        let deep = box.root.appendingPathComponent(String(repeating: "long-directory-name/", count: 12) + "tools")
        let relative = RuntimeLocator.knownRoots.first { $0.0 == .staging }!.1
        let root = deep.appendingPathComponent(relative)
        try box.write(Sandbox.fakeWine, to: root.appendingPathComponent("bin/wine"), executable: true)
        try box.write(Sandbox.fakeWineserver, to: root.appendingPathComponent("bin/wineserver"), executable: true)
        let manager = BottleManager(paths: box.paths, locator: RuntimeLocator(toolsDirectory: deep))
        expectThrows(try manager.create(name: "b", runtimeID: "staging", graphics: .wined3d)) { error in
            guard case .runtimePathTooLong = error as? KettikError else {
                Issue.record("expected runtimePathTooLong, got \(error)")
                return
            }
        }
        expectFalse(manager.bottles.exists("b"))
        expectFalse(FileManager.default.fileExists(atPath: box.paths.bottleDirectory("b").path),
                    "the path check happens before the bottle directory is created")
    }

    @Test func testCreateRejectsBadInput() throws {
        let box = try Sandbox()
        try box.addRuntime(.gptk, wineName: "wine64", d3dMetal: true)
        try box.addRuntime(.crossover)
        let manager = box.manager
        expectThrows(try manager.create(name: "../evil", runtimeID: "gptk")) {
            expectEqual($0 as? KettikError, .invalidName("../evil"))
        }
        expectThrows(try manager.create(name: "a", runtimeID: "staging")) {
            expectEqual($0 as? KettikError, .runtimeNotFound("staging"))
        }
        expectThrows(try manager.create(name: "a", runtimeID: "gptk", graphics: .dxvk)) {
            expectEqual($0 as? KettikError, .unsupportedGraphics(runtime: "gptk", graphics: .dxvk))
        }
        expectThrows(try manager.create(name: "a", runtimeID: "crossover")) {
            expectEqual($0 as? KettikError, .dxvkNotFound)
        }
        expectFalse(manager.bottles.exists("a"), "a failed check must not leave a directory behind")
        try manager.create(name: "a", runtimeID: "gptk")
        expectThrows(try manager.create(name: "a", runtimeID: "gptk")) {
            expectEqual($0 as? KettikError, .bottleExists("a"))
        }
    }

    @Test func testExecAndRunProfile() throws {
        let box = try Sandbox()
        try box.addRuntime(.crossover)
        try box.addDXVK()
        let manager = box.manager
        try manager.create(name: "b", runtimeID: "crossover")

        let exec = try manager.exec(bottle: "b", command: ["cmd", "/c", "ver"])
        expectTrue(exec.stdout.contains("args:cmd /c ver"))
        expectTrue(exec.stdout.contains("prefix:\(box.paths.prefix("b").path)"))
        expectTrue(exec.stdout.contains("overrides:d3d10core=n,b;d3d11=n,b"))

        let profile = GameProfile(name: "G", bottle: "b", executable: "C:\\g.exe", arguments: ["-w"],
                                  dllOverrides: ["xinput1_3": "n"])
        let run = try manager.run(profile: profile)
        expectTrue(run.stdout.contains("args:C:\\g.exe -w"))
        expectTrue(run.stdout.contains("overrides:d3d10core=n,b;d3d11=n,b;xinput1_3=n"))
        expectEqual(run.logFile.deletingLastPathComponent().path, box.paths.logs("b").path)

        expectThrows(try manager.exec(bottle: "none", command: ["x"])) {
            expectEqual($0 as? KettikError, .bottleNotFound("none"))
        }
    }

    @Test func testKillAndDelete() throws {
        let box = try Sandbox()
        try box.addRuntime(.gptk, wineName: "wine64", d3dMetal: true)
        let manager = box.manager
        try manager.create(name: "b", runtimeID: "gptk")
        try manager.kill(name: "b")
        expectEqual(box.read(box.paths.bottleDirectory("b").appendingPathComponent("wineserver.calls")), "--wait\n-k\n")
        try manager.delete(name: "b")
        expectFalse(manager.bottles.exists("b"))
        expectThrows(try manager.delete(name: "b")) { expectEqual($0 as? KettikError, .bottleNotFound("b")) }
        expectThrows(try manager.delete(name: "..")) { expectEqual($0 as? KettikError, .invalidName("..")) }
        expectTrue(FileManager.default.fileExists(atPath: box.paths.home.path), "deletion stays inside the bottle directory")
    }

    @Test func testDXVKInstallIsRepeatable() throws {
        let box = try Sandbox()
        try box.addDXVK()
        let prefix = box.root.appendingPathComponent("p")
        let dll = prefix.appendingPathComponent("drive_c/windows/system32/d3d11.dll")
        try box.write("builtin", to: dll)
        let dxvk = try unwrap(box.locator.dxvkDirectory())
        try DXVKInstaller.install(from: dxvk, intoPrefix: prefix)
        try DXVKInstaller.install(from: dxvk, intoPrefix: prefix)
        expectEqual(box.read(dll), "dxvk64-d3d11")
        expectEqual(box.read(dll.appendingPathExtension("orig")), "builtin", "reinstalling doesn't overwrite the original DLL")
        expectThrows(try DXVKInstaller.install(from: dxvk, intoPrefix: box.root.appendingPathComponent("empty")))
    }

    @Test func testPrepareExposesLogFileBeforeRun() throws {
        let box = try Sandbox()
        try box.addRuntime(.gptk, wineName: "wine64", d3dMetal: true)
        let manager = box.manager
        try manager.create(name: "b", runtimeID: "gptk")
        let prepared = try manager.prepare(profile: GameProfile(name: "G", bottle: "b", executable: "C:\\g.exe"))
        expectEqual(prepared.prefix.path, box.paths.prefix("b").path)
        expectFalse(FileManager.default.fileExists(atPath: prepared.plan.logFile.path))
        let result = try manager.run(prepared)
        expectEqual(result.logFile, prepared.plan.logFile)
        expectTrue(FileManager.default.fileExists(atPath: prepared.plan.logFile.path))
        expectThrows(try manager.prepare(profile: GameProfile(name: "G", bottle: "gone", executable: "x")))
    }
}

@Suite struct RuntimeImportTests {
    @Test func testOwnDirectoryWinsOverHeroic() throws {
        let heroic = try Sandbox()
        let own = try Sandbox()
        try heroic.addRuntime(.crossover)
        try heroic.addRuntime(.staging)
        try heroic.addDXVK()
        try own.addRuntime(.crossover)
        let locator = RuntimeLocator(toolsDirectories: [own.tools, heroic.tools])
        let found = locator.discover()
        expectEqual(found.map(\.id), ["crossover", "staging"])
        expectTrue(found[0].root.path.hasPrefix(own.tools.path), "the own copy beats Heroic's")
        expectTrue(found[1].root.path.hasPrefix(heroic.tools.path))
        expectTrue(try unwrap(locator.dxvkDirectory()).path.hasPrefix(heroic.tools.path))
    }

    @Test func testImportCopiesRuntimesAndDXVK() throws {
        let heroic = try Sandbox()
        let destination = heroic.root.appendingPathComponent("own-runtimes")
        try heroic.addRuntime(.gptk, wineName: "wine64", d3dMetal: true)
        try heroic.addRuntime(.crossover)
        try heroic.addDXVK()

        let first = try RuntimeImporter.importAll(from: heroic.tools, to: destination)
        expectEqual(first.map(\.name), [
            "game-porting-toolkit/Game-Porting-Toolkit-latest", "wine/Wine-Crossover-latest",
            "dxvk-macOS/dxvk-macOS-async-v1.10.3",
        ])
        expectTrue(first.allSatisfy(\.copied))

        // After copying, builds are found and launched without the Heroic directory.
        let own = RuntimeLocator(toolsDirectory: destination)
        expectEqual(own.discover().map(\.id), ["gptk", "crossover"])
        expectEqual(own.runtime(id: "gptk")?.supportedGraphics, [.d3dmetal])
        expectNotNil(own.dxvkDirectory())
        let manager = BottleManager(paths: heroic.paths, locator: own)
        try manager.create(name: "b", runtimeID: "crossover")
        expectTrue(try manager.exec(bottle: "b", command: ["x.exe"]).stdout.contains("args:x.exe"))

        let second = try RuntimeImporter.importAll(from: heroic.tools, to: destination)
        expectEqual(second.map(\.copied), [false, false, false], "a repeated import overwrites nothing")
        expectEqual(try RuntimeImporter.importAll(from: heroic.root.appendingPathComponent("none"), to: destination), [])
    }
}

@Suite struct DiagnosticReportTests {
    @Test func testReportContents() throws {
        let box = try Sandbox()
        try box.addRuntime(.gptk, wineName: "wine64", d3dMetal: true)
        let manager = box.manager
        try manager.create(name: "b", runtimeID: "gptk")
        let home = box.root.path
        let profile = GameProfile(
            name: "Game", bottle: "b", executable: "\(home)/Games/game.exe", arguments: ["-w"],
            metalHUD: true, frameRateLimit: 60, dllOverrides: ["d3d11": "n"],
            environment: ["API_TOKEN": "super-secret"])
        let log = box.paths.logs("b").appendingPathComponent("run-20261112-010203.log")
        try box.write("loading \(home)/Games/data\n0024:err:module:import_dll Library X.dll not found\n", to: log)

        let report = DiagnosticReport.make(
            profile: profile, bottle: try manager.bottles.load("b"), runtime: manager.locator.runtime(id: "gptk"),
            logFile: log, system: SystemInfo(osVersion: "27.3.0", chip: "Apple M4", memoryGB: 16), home: home)

        expectTrue(report.contains("System: macOS 27.3.0, Apple M4, 16 GB"))
        expectTrue(report.contains("Bottle: b (gptk, d3dmetal)"))
        expectTrue(report.contains("File: ~/Games/game.exe"))
        expectTrue(report.contains("HUD on, ESync off, MSync off, FPS limit 60, DXVK background shaders on"))
        expectTrue(report.contains("DLL overrides: d3d11=n"))
        expectTrue(report.contains("Problems found: The game is missing libraries: X.dll"))
        expectTrue(report.contains("End of log (run-20261112-010203.log):"))
        expectTrue(report.contains("loading ~/Games/data"))
        expectTrue(report.contains("Environment variables: API_TOKEN"))
        expectFalse(report.contains("super-secret"), "variable values must not end up in the report")
        expectFalse(report.contains(home), "the home directory must be replaced with ~")
    }

    @Test func testReportForMissingBottleAndLog() throws {
        let box = try Sandbox()
        let report = box.manager.report(for: GameProfile(name: "G", bottle: "gone", executable: "C:\\g.exe"))
        expectTrue(report.contains("Bottle: gone — not found"))
        expectTrue(report.contains("Wine build: not found"))
        expectTrue(report.contains("End of log (no log):\n(empty)"))
        expectFalse(SystemInfo.current.chip.isEmpty)
    }
}

@Suite struct DiagnosticsTests {
    @Test func testTailReturnsWholeSmallFile() throws {
        let box = try Sandbox()
        let file = box.root.appendingPathComponent("a.log")
        try box.write("one\ntwo\n", to: file)
        expectEqual(LogReader.tail(file), "one\ntwo\n")
        expectEqual(LogReader.tail(box.root.appendingPathComponent("missing.log")), "")
    }

    @Test func testTailCutsAtLineBoundary() throws {
        let box = try Sandbox()
        let file = box.root.appendingPathComponent("big.log")
        let lines = (1...1000).map { "line \($0)" }.joined(separator: "\n") + "\n"
        try box.write(lines, to: file)
        let tail = LogReader.tail(file, maxBytes: 100)
        expectLessOrEqual(tail.utf8.count, 100)
        expectTrue(tail.hasSuffix("line 1000\n"))
        expectTrue(tail.hasPrefix("line "), "trimming must not leave a partial line: \(tail.prefix(20))")
    }

    @Test func testLatestLogPicksNewestByName() throws {
        let box = try Sandbox()
        let dir = box.root.appendingPathComponent("logs")
        expectNil(LogReader.latestLog(in: dir))
        for name in ["run-20261111-230000.log", "run-20261112-010000.log", "run-20261112-010000.out",
                     "exec-20261112-020000.log", "init-20261110-000000.log"] {
            try box.write("", to: dir.appendingPathComponent(name))
        }
        expectEqual(LogReader.latestLog(in: dir)?.lastPathComponent, "run-20261112-010000.log")
        expectEqual(LogReader.latestLog(in: dir, prefix: "exec")?.lastPathComponent, "exec-20261112-020000.log")
    }

    @Test func testDiagnosesKnownProblems() {
        expectEqual(LogDiagnostics.diagnose("info: all good\n"), [])
        expectEqual(LogDiagnostics.diagnose("0024:err:module:import_dll Library MSVCP140.dll not found").map(\.id),
                       ["missing-dll"])
        expectEqual(LogDiagnostics.diagnose("Launching EasyAntiCheat...\nwine: Unhandled page fault").map(\.id),
                       ["anticheat", "crash"])
        expectEqual(LogDiagnostics.diagnose("err:   Failed to create metal view, it seems like").map(\.id),
                       ["d3d-device"])
        expectEqual(LogDiagnostics.diagnose("test:4:21: E5005: Function \"sin\" is not defined.").map(\.id), ["hlsl"])
    }

    @Test func testWorkingDXVKLogIsNotFlagged() {
        // These lines appear in the log of a working CrossOver + DXVK launch.
        let log = """
        wineserver: using server-side synchronization.
        0024:err:winediag:wined3d_adapter_create Using the Vulkan renderer for d3d10/11 applications.
        warn:  D3D11CoreCreateDevice: Adapter is not a DXVK adapter
        info:  DXVK: v1.10.3-20230507-async (macOS)
        """
        expectEqual(LogDiagnostics.diagnose(log), [])
    }
}

@Suite struct CompatibilityProbeTests {
    let healthy = """
    INFO  Wine 8.0.1, Windows 6.2 build 9200, 64-bit process
    PASS  .NET (Wine Mono): C:\\windows\\Microsoft.NET\\Framework64\\
    FAIL  TreeSetNamedSecurityInfoW: function missing from advapi32.dll
    PASS  Service: registration (CreateService)
    PASS  Service: start (StartService)
    RESULT FAIL (failed checks: 1)
    """

    @Test func testParsesProbeOutput() {
        let report = CompatibilityProbe.parse(healthy)
        expectTrue(report.completed)
        expectEqual(report.wineVersion, "8.0.1")
        expectEqual(report.lines.count, 5)
        expectEqual(report.failures.map(\.text), ["TreeSetNamedSecurityInfoW: function missing from advapi32.dll"])
        expectFalse(report.passed)
        expectEqual(report.advice.count, 1)
        expectTrue(report.advice[0].contains("Epic Online Services"), report.advice[0])
    }

    @Test func testCleanProbeHasNoAdvice() {
        let report = CompatibilityProbe.parse("INFO  Wine 10.0\nPASS  .NET (Wine Mono): x\nRESULT PASS (failed checks: 0)\n")
        expectTrue(report.passed)
        expectEqual(report.advice, [])
    }

    @Test func testAdviceForEachKnownFailure() {
        let report = CompatibilityProbe.parse("""
        INFO  Wine 11.17, Windows 6.2
        FAIL  .NET (Wine Mono): InstallRoot key not found
        FAIL  Service: start (StartService): error 2
        FAIL  Service: reached RUNNING: state 1
        RESULT FAIL (failed checks: 3)
        """)
        expectEqual(report.advice.count, 3, "two service lines give one piece of advice: \(report.advice)")
        expectTrue(report.advice[0].contains("kettik bottle dotnet"))
        expectTrue(report.advice[1].contains("services"))
        expectTrue(report.advice[2].contains("Wine 11"), "the known Wine 11 problem is reported by version")
    }

    @Test func testUnfinishedProbeIsReported() {
        let report = CompatibilityProbe.parse("args:probe.exe\nprefix:/p\n")
        expectFalse(report.completed)
        expectFalse(report.passed)
        expectEqual(report.advice.count, 1)
        expectTrue(report.advice[0].contains("produced no result"))
    }

    @Test func testLocatePrefersExplicitPathThenAppResources() throws {
        let box = try Sandbox()
        let custom = box.root.appendingPathComponent("custom/probe.exe")
        let inApp = box.root.appendingPathComponent("Kettik.app/Contents/Resources/api_probe.exe")
        let inBuild = box.root.appendingPathComponent("project/build/api_probe.exe")
        let cli = box.root.appendingPathComponent("Kettik.app/Contents/MacOS/kettik-cli")
        let project = box.root.appendingPathComponent("project")
        func locate(_ env: [String: String] = [:]) -> String? {
            CompatibilityProbe.locate(environment: env, executable: cli, currentDirectory: project)?.path
        }
        expectNil(locate())
        try box.write("MZ", to: inBuild)
        expectEqual(locate(), inBuild.path)
        try box.write("MZ", to: inApp)
        expectEqual(locate(), inApp.path)
        try box.write("MZ", to: custom)
        expectEqual(locate(["KETTIK_PROBE": custom.path]), custom.path)
        expectEqual(locate(["KETTIK_PROBE": "/no/such/probe.exe"]), inApp.path, "a nonexistent path is skipped")
    }

    @Test func testProbeRunsInsideBottle() throws {
        let box = try Sandbox()
        try box.addRuntime(.gptk, wineName: "wine64", d3dMetal: true)
        try box.manager.create(name: "b", runtimeID: "gptk")
        let exe = box.root.appendingPathComponent("api_probe.exe")
        try box.write("MZ", to: exe)
        // The fake Wine doesn't run the probe, so there is no summary — this must parse without failing too.
        let report = try box.manager.probe(bottle: "b", executable: exe)
        expectFalse(report.completed)
        expectThrows(try box.manager.probe(bottle: "none", executable: exe))
    }
}

@Suite struct BenchmarkTests {
    @Test func testParsesBenchOutput() throws {
        let run = try unwrap(BenchmarkParser.parse("""
        INFO  Video adapter: AMD Compatibility Mode
        BENCH resolution=1280x720
        BENCH avg_fps=120.08
        BENCH low1_fps=71.46
        BENCH window_fps=120.0,119.5,118.0
        RESULT PASS
        """))
        expectEqual(run.values["resolution"], "1280x720")
        expectEqual(run.number("avg_fps"), 120.08)
        expectNil(run.number("resolution"), "a non-numeric value does not become a number")
        expectNil(run.number("missing"))
        expectEqual(run.windowFPS, [120.0, 119.5, 118.0])
    }

    @Test func testUnfinishedBenchIsRejected() {
        expectNil(BenchmarkParser.parse("BENCH avg_fps=100\n"), "without RESULT PASS the run doesn't count")
        expectNil(BenchmarkParser.parse("BENCH avg_fps=100\nFAIL  D3D11\nRESULT FAIL\n"))
        expectNil(BenchmarkParser.parse(""))
    }

    @Test func testStatistics() throws {
        let stat = try unwrap(BenchStat([50, 55, 45]))
        expectEqual(stat.mean, 50)
        expectEqual(stat.min, 45)
        expectEqual(stat.max, 55)
        expectEqual(stat.spreadPercent, 20)
        expectNil(BenchStat([]))
        expectEqual(BenchStat([0, 0])?.spreadPercent, 0, "a zero mean doesn't cause division by zero")
    }

    @Test func testParsesProcessList() {
        let prefix = "/Users/u/Library/Application Support/Kettik/runtimes/wine/X/Contents/Resources/wine"
        let output = """
          101   0:01.50  20480 \(prefix)/bin/wine64-preloader
          102  12:34.56 102400 \(prefix)/bin/wineserver
          103   1:02:03.00   512 /usr/sbin/cfprefsd
          104   0:07.10 150420 /Users/u/Desktop/Kettik/build/bench_test.exe
          105   0:00.06  13344 C:\\windows\\system32\\winedevice.exe
          bad line
        """
        let found = SystemSampler.parseProcesses(output, pathPrefixes: [prefix])
        expectEqual(found.map(\.pid), [101, 102], "paths with spaces are parsed, unrelated processes are dropped")
        // Wine 11 shows processes as the program path and as a Windows path.
        let wine11 = SystemSampler.parseProcesses(
            output, pathPrefixes: [prefix, "/Users/u/Desktop/Kettik/build/bench_test.exe", "C:\\"])
        expectEqual(wine11.map(\.pid), [101, 102, 104, 105])
        expectEqual(found[0].cpuSeconds, 1.5)
        expectEqual(found[0].memoryMB, 20)
        expectEqual(found[1].cpuSeconds, 754.56)
        expectEqual(found[1].memoryMB, 100)
    }

    @Test func testParsesCPUTimeFormats() {
        expectEqual(SystemSampler.parseCPUTime("0:01.23"), 1.23)
        expectEqual(SystemSampler.parseCPUTime("1:02:03.5"), 3723.5)
        expectEqual(SystemSampler.parseCPUTime("2-01:00:00"), 2 * 86400 + 3600)
        expectNil(SystemSampler.parseCPUTime("n/a"))
    }

    @Test func testParsesGPUUtilization() {
        let ioreg = #"  "PerformanceStatistics" = {"Tiler Utilization %"=78,"Device Utilization %"=64,"In use system memory"=534085632}"#
        expectEqual(SystemSampler.parseGPU(ioreg), 64)
        expectNil(SystemSampler.parseGPU("no such class"))
    }

    @Test func testThermalRanking() {
        expectTrue(SystemSampler.thermalRank("serious") > SystemSampler.thermalRank("fair"))
        expectEqual(SystemSampler.thermalRank("nominal"), 0)
        var cool = SystemUsage(), hot = SystemUsage()
        cool.thermalWorst = "fair"
        hot.thermalWorst = "serious"
        let summary = BenchSummary(runs: [], usage: [cool, hot, cool], failedRuns: 0)
        expectEqual(summary.thermalWorst, "serious")
    }

    @Test func testBenchRunsSeveralTimesWithProfileSettings() throws {
        let box = try Sandbox()
        try box.addRuntime(.gptk, wineName: "wine64", d3dMetal: true)
        try box.manager.create(name: "b", runtimeID: "gptk")
        let exe = box.root.appendingPathComponent("tools-bin/bench_test.exe")
        try box.write("MZ", to: exe)
        let profile = GameProfile(name: "bench", bottle: "b", executable: exe.path,
                                  arguments: ["--sync", "400"], esync: true)
        var reported: [Int] = []
        let summary = try box.manager.bench(profile: profile, runs: 2, cooldown: 0) { index, run in
            reported.append(index)
            expectNotNil(run)
        }
        expectEqual(reported, [1, 2])
        expectEqual(summary.runs.count, 2)
        expectEqual(summary.failedRuns, 0)
        expectEqual(summary.usage.count, 2)
        expectEqual(summary.stat("avg_fps")?.mean, 60.5)
        expectEqual(summary.stat("avg_fps")?.spreadPercent, 0)
        expectEqual(summary.runs[0].values["esync"], "1", "profile settings reach the launch")
        expectTrue(summary.runs[0].values["args"]?.hasSuffix("bench_test.exe --sync 400") == true)
        expectEqual(box.manager.profiles.list(), [], "the benchmark profile is not saved to disk")
    }

    @Test func testBenchCountsFailedRuns() throws {
        let box = try Sandbox()
        try box.addRuntime(.gptk, wineName: "wine64", d3dMetal: true)
        try box.manager.create(name: "b", runtimeID: "gptk")
        // A regular program doesn't print RESULT PASS, so the run counts as failed.
        let profile = GameProfile(name: "bench", bottle: "b", executable: "C:\\other.exe")
        let summary = try box.manager.bench(profile: profile, runs: 2, cooldown: 0)
        expectEqual(summary.runs, [])
        expectEqual(summary.failedRuns, 2)
        expectNil(summary.stat("avg_fps"))
    }
}

@Suite struct SyncModeTests {
    /// A profile that runs the fake benchmark: it prints which accelerators it received.
    func profile(_ box: Sandbox, esync: Bool = false, msync: Bool = false) throws -> GameProfile {
        let exe = box.root.appendingPathComponent("tools-bin/bench_test.exe")
        try box.write("MZ", to: exe)
        return GameProfile(name: "p", bottle: "b", executable: exe.path, esync: esync, msync: msync)
    }

    func received(_ result: RunResult) -> String {
        let run = BenchmarkParser.parse(result.stdout)
        return "esync=\(run?.values["esync"] ?? "?") msync=\(run?.values["msync"] ?? "?")"
    }

    @Test func testDetectsSyncSupportFromRuntimeFiles() throws {
        let box = try Sandbox()
        try box.addRuntime(.crossover, sync: true)
        try box.addRuntime(.staging)
        expectEqual(box.locator.runtime(id: "crossover")?.syncSupport, SyncSupport(esync: true, msync: true))
        expectEqual(box.locator.runtime(id: "staging")?.syncSupport, SyncSupport.none)
    }

    @Test func testModeDescriptionRoundTrip() {
        for mode in [SyncMode(esync: false, msync: false), SyncMode(esync: true, msync: false),
                     SyncMode(esync: false, msync: true), SyncMode(esync: true, msync: true)] {
            expectEqual(SyncMode(description: mode.description + "\n"), mode)
        }
        expectNil(SyncMode(description: "garbage"))
        expectEqual(SyncMode(esync: true, msync: false).displayName, "ESync")
    }

    @Test func testUnsupportedAcceleratorsDoNotCount() {
        let environment = ["WINEESYNC": "1", "WINEMSYNC": "1"]
        expectEqual(SyncMode(environment: environment, support: .none), SyncMode(esync: false, msync: false))
        expectEqual(SyncMode(environment: environment, support: SyncSupport(esync: true, msync: false)),
                    SyncMode(esync: true, msync: false))
        expectEqual(SyncMode(environment: [:], support: SyncSupport(esync: true, msync: true)),
                    SyncMode(esync: false, msync: false))
    }

    @Test func testRunRecordsModeAndSwitchesWhenServerIsGone() throws {
        let box = try Sandbox()
        try box.addRuntime(.crossover, sync: true)
        try box.addDXVK()
        let manager = box.manager
        try manager.create(name: "b", runtimeID: "crossover")
        expectNil(manager.lastSyncMode(bottle: "b"))

        expectEqual(received(try manager.run(profile: try profile(box, esync: true))), "esync=1 msync=")
        expectEqual(manager.lastSyncMode(bottle: "b"), SyncMode(esync: true, msync: false))

        // The server from the previous launch has already exited: the new mode applies as requested.
        let second = try manager.run(profile: try profile(box, msync: true))
        expectEqual(received(second), "esync= msync=1")
        expectEqual(manager.lastSyncMode(bottle: "b"), SyncMode(esync: false, msync: true))
        expectFalse(box.read(second.logFile).contains("Kettik:"), "without a conflict there is no note in the log")
        expectTrue(box.read(box.paths.bottleDirectory("b").appendingPathComponent("wineserver.calls"))
            .contains("--wait"), "before switching modes it checks that the previous server has exited")
    }

    @Test func testRunFollowsRunningServerInsteadOfFailing() throws {
        let box = try Sandbox()
        try box.addRuntime(.crossover, sync: true)
        try box.addDXVK()
        let manager = BottleManager(paths: box.paths, locator: box.locator, syncSettleTimeout: 0.4)
        try manager.create(name: "b", runtimeID: "crossover")
        expectEqual(received(try manager.run(profile: try profile(box, esync: true))), "esync=1 msync=")

        // Another program is "running" in the bottle: the server doesn't answer --wait.
        try box.write(Sandbox.busyWineserver, to: box.wineserverFile(.crossover), executable: true)
        let started = Date()
        let result = try manager.run(profile: try profile(box))
        expectLess(Date().timeIntervalSince(started), 5, "the wait is limited by syncSettleTimeout")
        expectEqual(received(result), "esync=1 msync=", "the launch uses the running server's mode")
        expectEqual(manager.lastSyncMode(bottle: "b"), SyncMode(esync: true, msync: false), "the recorded mode doesn't change")
        let log = box.read(result.logFile)
        expectTrue(log.hasPrefix("Kettik: a program is already running in this bottle in “ESync” mode"), log)

        // Utility commands without a profile adapt too, otherwise doctor and exec couldn't run next to a game.
        let exec = try manager.exec(bottle: "b", command: ["cmd", "/c", "ver"])
        expectTrue(box.read(exec.logFile).hasPrefix("Kettik:"))
    }

    @Test func testRuntimeWithoutSupportNeverWaits() throws {
        let box = try Sandbox()
        try box.addRuntime(.staging)
        try box.addDXVK()
        let manager = box.manager
        try manager.create(name: "b", runtimeID: "staging")
        _ = try manager.run(profile: try profile(box, esync: true))
        _ = try manager.run(profile: try profile(box))
        expectEqual(manager.lastSyncMode(bottle: "b"), SyncMode(esync: false, msync: false),
                    "a build without accelerators always runs in one mode")
        let calls = box.read(box.paths.bottleDirectory("b").appendingPathComponent("wineserver.calls"))
        expectEqual(calls, "--wait\n", "the only --wait call is left over from creating the bottle")
    }

    @Test func testExistingProfilesGetESyncOnce() throws {
        let box = try Sandbox()
        try box.addRuntime(.gptk, wineName: "wine64", d3dMetal: true, sync: true)
        try box.addRuntime(.staging)
        try box.addDXVK()
        let manager = box.manager
        try manager.create(name: "fast", runtimeID: "gptk")
        try manager.create(name: "plain", runtimeID: "staging")
        try manager.profiles.save(GameProfile(name: "Old", bottle: "fast", executable: "a.exe"))
        try manager.profiles.save(GameProfile(name: "OnStaging", bottle: "plain", executable: "b.exe"))
        try manager.profiles.save(GameProfile(name: "UsesMSync", bottle: "fast", executable: "c.exe", msync: true))
        try manager.profiles.save(GameProfile(name: "Orphan", bottle: "gone", executable: "d.exe"))

        expectEqual(manager.enableESyncInExistingProfiles(), ["Old"])
        expectEqual(try manager.profiles.find("Old").esync, true)
        expectEqual(try manager.profiles.find("OnStaging").esync, false, "a build without ESync is left alone")
        expectEqual(try manager.profiles.find("UsesMSync").esync, false, "a manually chosen MSync is left alone")
        expectEqual(try manager.profiles.find("Orphan").esync, false)

        // The user turned ESync off for a problematic game: it doesn't turn on again.
        var old = try manager.profiles.find("Old")
        old.esync = false
        try manager.profiles.save(old)
        expectEqual(manager.enableESyncInExistingProfiles(), [])
        expectEqual(try manager.profiles.find("Old").esync, false)
    }

    @Test func testDiagnosesSyncMismatchInLog() {
        let log = "0104:err:esync:esync_init Failed to open esync shared memory file; make sure no stale wineserver"
        expectEqual(LogDiagnostics.diagnose(log).map(\.id), ["sync-mismatch"])
    }
}

@Suite struct MissingLibraryTests {
    let log = """
    0024:err:module:import_dll Library MSVCP140.dll (which is needed by L"C:\\Game\\game.exe") not found
    0024:err:module:import_dll Library VCRUNTIME140_1.dll (which is needed by L"C:\\Game\\game.exe") not found
    0024:err:module:import_dll Library MSVCP140.dll (which is needed by L"C:\\Game\\engine.dll") not found
    0024:err:module:import_dll Library d3dx9_43.dll (which is needed by L"C:\\Game\\game.exe") not found
    0024:err:module:import_dll Library bink2w64.dll (which is needed by L"C:\\Game\\game.exe") not found
    """

    @Test func testNamesEachLibraryOnce() {
        expectEqual(LogDiagnostics.missingLibraryNames(log),
                    ["MSVCP140.dll", "VCRUNTIME140_1.dll", "d3dx9_43.dll", "bink2w64.dll"])
    }

    @Test func testExplainsWhereLibrariesComeFrom() throws {
        let found = try unwrap(LogDiagnostics.diagnose(log).first { $0.id == "missing-dll" })
        expectEqual(found.title, "The game is missing libraries: MSVCP140.dll, VCRUNTIME140_1.dll, d3dx9_43.dll, bink2w64.dll")
        let lines = found.advice.split(separator: "\n").map(String.init)
        expectEqual(lines.count, 3)
        expectTrue(lines[0].hasPrefix("MSVCP140.dll, VCRUNTIME140_1.dll — part of Visual C++ Redistributable 2015–2022"))
        expectTrue(lines[1].hasPrefix("d3dx9_43.dll — part of DirectX End-User Runtime"))
        expectTrue(lines[2].hasPrefix("bink2w64.dll — not a Windows system library"))
        expectTrue(lines[0].contains("the “Install Visual C++ 2015–2022” button"), lines[0])
        expectEqual(LogDiagnostics.neededComponents(log), [.vcrun2022])
        expectEqual(LogDiagnostics.neededComponents("err:module:import_dll Library d3dx9_43.dll"), [])
    }

    @Test func testKnownPackages() {
        expectEqual(LogDiagnostics.package(forLibrary: "msvcr100.dll"), "Visual C++ Redistributable 2010")
        expectEqual(LogDiagnostics.package(forLibrary: "XINPUT1_3.dll"), "DirectX End-User Runtime (June 2010)")
        expectEqual(LogDiagnostics.package(forLibrary: "xinput1_4.dll"), nil, "xinput1_4 ships with Wine itself")
        expectEqual(LogDiagnostics.package(forLibrary: "mscoree.dll"), ".NET (Wine Mono or .NET Framework)")
    }
}

@Suite struct GameInspectorTests {
    @Test func testReadsImportsOf64BitProgram() throws {
        let result = try unwrap(PEImports.parse(PEBuilder.make(imports: ["KERNEL32.dll", "d3d11.dll"],
                                                               delayImports: ["XINPUT1_3.dll"])))
        expectTrue(result.is64Bit)
        expectEqual(result.dlls, ["kernel32.dll", "d3d11.dll", "xinput1_3.dll"])
    }

    @Test func testReadsOldStyleDelayImportsOf32BitProgram() throws {
        let result = try unwrap(PEImports.parse(PEBuilder.make(is64Bit: false, imports: ["d3d9.dll"],
                                                               delayImports: ["d3d12.dll"], oldStyleDelay: true)))
        expectFalse(result.is64Bit)
        expectEqual(result.dlls, ["d3d9.dll", "d3d12.dll"])
    }

    @Test func testRejectsFilesThatAreNotPrograms() {
        expectNil(PEImports.parse(Data("#!/bin/sh\necho hi\n".utf8)))
        expectNil(PEImports.parse(Data([0x4D, 0x5A])))
        var broken = PEBuilder.make(imports: ["d3d11.dll"])
        broken[0x80] = 0  // break the "PE" signature
        expectNil(PEImports.parse(broken))
    }

    @Test func testUnityGameIsFoundThroughUnityPlayer() throws {
        let box = try Sandbox()
        let folder = box.root.appendingPathComponent("Games/Unity Game")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        try PEBuilder.make(imports: ["kernel32.dll", "UnityPlayer.dll"]).write(to: folder.appendingPathComponent("Game.exe"))
        try PEBuilder.make(imports: ["d3d11.dll", "d3d12.dll", "dxgi.dll"])
            .write(to: folder.appendingPathComponent("UnityPlayer.dll"))
        let info = try unwrap(GameInspector.inspect(executable: folder.appendingPathComponent("Game.exe")))
        expectEqual(info.apis, [.d3d12, .d3d11])
        expectEqual(info.engine, "Unity")
        expectEqual(info.evidence, ["UnityPlayer.dll"])
        expectEqual(info.summary, "DirectX 12, 64-bit, Unity")
    }

    @Test func testUnrealLauncherLeadsToRealProgram() throws {
        let box = try Sandbox()
        let folder = box.root.appendingPathComponent("Games/Shooter")
        let win64 = folder.appendingPathComponent("Shooter/Binaries/Win64")
        try FileManager.default.createDirectory(at: win64, withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: folder.appendingPathComponent("Engine"), withIntermediateDirectories: true)
        try PEBuilder.make(imports: ["kernel32.dll"]).write(to: folder.appendingPathComponent("Shooter.exe"))
        try PEBuilder.make(imports: ["d3d11.dll"]).write(to: win64.appendingPathComponent("Shooter-Win64-Shipping.exe"))
        let info = try unwrap(GameInspector.inspect(executable: folder.appendingPathComponent("Shooter.exe")))
        expectEqual(info.primaryAPI, .d3d11)
        expectEqual(info.engine, "Unreal Engine")
        expectEqual(info.evidence, ["Shooter/Binaries/Win64/Shooter-Win64-Shipping.exe"])
    }

    @Test func testRecommendsBottleByGraphics() {
        let bottles = [Bottle(name: "dx", runtimeID: "crossover", graphics: .dxvk),
                       Bottle(name: "other", runtimeID: "gptk", graphics: .d3dmetal),
                       Bottle(name: "main", runtimeID: "gptk", graphics: .d3dmetal)]
        func pick(_ api: GraphicsAPI, _ list: [Bottle] = bottles) -> String? {
            GameInspector.recommendedBottle(for: GameInspection(is64Bit: true, apis: [api], engine: nil, evidence: []),
                                            among: list)?.name
        }
        expectEqual(pick(.d3d12), "main", "among equals — main")
        expectEqual(pick(.d3d11), "main")
        expectEqual(pick(.d3d11, [bottles[0]]), "dx", "without D3DMetal, DX11 goes to DXVK")
        expectEqual(pick(.d3d10), "dx")
        expectNil(pick(.d3d12, [bottles[0]]), "DX12 can't be matched without D3DMetal")
        expectNil(pick(.d3d9), "DX9 goes through WineD3D in any bottle")
    }

    @Test func testRealTestProgramUsesDirectX11() throws {
        let exe = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
            .deletingLastPathComponent().appendingPathComponent("build/bench_test.exe")
        guard FileManager.default.fileExists(atPath: exe.path) else { return }  // built separately with mingw
        let info = try unwrap(GameInspector.inspect(executable: exe))
        expectEqual(info.primaryAPI, .d3d11)
        expectEqual(info.is64Bit, true)
    }
}

/// The component error thrown by the expression, or `nil` if it threw nothing.
func expectThrowsError<T>(_ body: @autoclosure () throws -> T) -> ComponentError? {
    do { _ = try body(); Issue.record("expected an error"); return nil } catch { return error as? ComponentError }
}

@Suite struct ComponentTests {
    static let hash = String(repeating: "ab", count: 32)

    /// Fake download: serves a Windows program and remembers how many times it was called.
    final class FakeServer: @unchecked Sendable {
        let lock = NSLock()
        var calls: [URL] = []
        let content: Data
        let finalURL: (URL) -> URL

        init(content: Data = PEBuilder.make(is64Bit: false), finalURL: @escaping (URL) -> URL) {
            self.content = content
            self.finalURL = finalURL
        }

        var fetch: ComponentDownloader.Fetch {
            { url in
                self.lock.lock()
                self.calls.append(url)
                self.lock.unlock()
                let file = FileManager.default.temporaryDirectory.appendingPathComponent("fake-\(UUID().uuidString)")
                try self.content.write(to: file)
                return (file, self.finalURL(url))
            }
        }

        /// An address like Microsoft's: the path contains the SHA-256 of the content.
        static func microsoft(for content: Data) -> (URL) -> URL {
            let file = FileManager.default.temporaryDirectory.appendingPathComponent("hash-\(UUID().uuidString)")
            try? content.write(to: file)
            let sum = (try? ComponentDownloader.sha256(of: file)) ?? ""
            try? FileManager.default.removeItem(at: file)
            return { URL(string: "https://download.visualstudio.microsoft.com/download/pr/1/\(sum.uppercased())/\($0.lastPathComponent)")! }
        }
    }

    @Test func testChecksumIsTakenOnlyFromMicrosoftAddress() throws {
        let good = URL(string: "https://download.visualstudio.microsoft.com/download/pr/x/\(Self.hash.uppercased())/VC_redist.x64.exe")!
        expectEqual(try ComponentDownloader.verifiedChecksum(good), Self.hash)
        expectThrows(try ComponentDownloader.verifiedChecksum(
            URL(string: "http://download.visualstudio.microsoft.com/download/pr/x/\(Self.hash)/a.exe")!), "HTTPS only")
        expectThrows(try ComponentDownloader.verifiedChecksum(
            URL(string: "https://example.com/download/pr/x/\(Self.hash)/a.exe")!), "Microsoft only")
        expectThrows(try ComponentDownloader.verifiedChecksum(
            URL(string: "https://download.visualstudio.microsoft.com/download/pr/x/a.exe")!), "no checksum, no install")
    }

    @Test func testDownloadIsVerifiedAndCached() throws {
        let box = try Sandbox()
        let content = PEBuilder.make(is64Bit: false)
        let server = FakeServer(content: content, finalURL: FakeServer.microsoft(for: content))
        let downloader = ComponentDownloader(cache: box.root.appendingPathComponent("cache"), fetch: server.fetch)
        let installer = WindowsComponent.vcrun2022.installers[1]

        let first = try downloader.file(for: installer, component: .vcrun2022)
        expectEqual(first.lastPathComponent, "VC_redist.x64.exe")
        expectEqual(try Data(contentsOf: first), content)
        let second = try downloader.file(for: installer, component: .vcrun2022)
        expectEqual(second, first)
        expectEqual(server.calls, [installer.url], "the second time it comes from the cache")

        // A damaged file in the cache is downloaded again.
        try Data("MZ broken".utf8).write(to: first)
        _ = try downloader.file(for: installer, component: .vcrun2022)
        expectEqual(server.calls.count, 2)
        expectEqual(try Data(contentsOf: first), content)
    }

    @Test func testWrongChecksumOrNotAProgramIsRejected() throws {
        let box = try Sandbox()
        let installer = WindowsComponent.vcrun2022.installers[0]
        let tampered = FakeServer(content: PEBuilder.make(is64Bit: false),
                                  finalURL: FakeServer.microsoft(for: Data("something else".utf8)))
        let cache = box.root.appendingPathComponent("cache")
        expectEqual(try? ComponentDownloader(cache: cache, fetch: tampered.fetch)
            .file(for: installer, component: .vcrun2022), nil)
        expectFalse(FileManager.default.fileExists(atPath: cache.appendingPathComponent("vcrun2022/VC_redist.x86.exe").path))

        let text = Data("not a program".utf8)
        let page = FakeServer(content: text, finalURL: FakeServer.microsoft(for: text))
        expectThrows(try ComponentDownloader(cache: cache, fetch: page.fetch).file(for: installer, component: .vcrun2022))
    }

    @Test func testInstallRunsBothInstallersAndSwitchesLibraries() throws {
        let box = try Sandbox()
        try box.addRuntime(.crossover)
        try box.addDXVK()
        try box.manager.create(name: "games", runtimeID: "crossover")
        expectFalse(box.manager.isInstalled(.vcrun2022, bottle: "games"))
        // Wine stubs as in a real bottle: the installer replaces one and not the other.
        let system32 = box.paths.prefix("games").appendingPathComponent("drive_c/windows/system32")
        try Self.wineStub.write(to: system32.appendingPathComponent("msvcp140.dll"))
        try Self.wineStub.write(to: system32.appendingPathComponent("vcamp140.dll"))

        let content = PEBuilder.make(is64Bit: false)
        let server = FakeServer(content: content, finalURL: FakeServer.microsoft(for: content))
        var steps: [String] = []
        try box.manager.install(.vcrun2022, bottle: "games",
                                downloader: ComponentDownloader(cache: box.root.appendingPathComponent("cache"),
                                                                fetch: server.fetch)) { steps.append($0) }
        expectTrue(box.manager.isInstalled(.vcrun2022, bottle: "games"))
        let bottleDir = box.paths.bottleDirectory("games")
        let calls = box.read(bottleDir.appendingPathComponent("installer.calls")).split(separator: "\n")
        expectEqual(calls.count, 2, "a 64-bit bottle gets both architectures")
        expectTrue(calls[0].hasSuffix("VC_redist.x86.exe /install /quiet /norestart"), String(calls[0]))
        expectTrue(calls[0].hasPrefix("Z:\\"), "the path is passed as a Windows path")
        expectTrue(box.read(bottleDir.appendingPathComponent("reg.calls")).hasPrefix("reg import Z:\\"))
        expectFalse(FileManager.default.fileExists(atPath: bottleDir.appendingPathComponent("vcrun2022-overrides.reg").path),
                    "the temporary registry file is removed")
        expectEqual(steps.count, 5)
        expectTrue(steps[0].hasPrefix("Downloading VC_redist.x86.exe"), steps[0])
        let fm = FileManager.default
        expectTrue(fm.fileExists(atPath: system32.appendingPathComponent("msvcp140.dll.wine-stub").path),
                   "the replaced stub is kept alongside")
        expectEqual(try Data(contentsOf: system32.appendingPathComponent("vcamp140.dll")), Self.wineStub,
                    "a stub not replaced by anything is put back")
        expectFalse(fm.fileExists(atPath: system32.appendingPathComponent("vcamp140.dll.wine-stub").path))
        let logs = try FileManager.default.contentsOfDirectory(atPath: box.paths.logs("games").path)
        expectTrue(logs.contains { $0.hasPrefix("vcrun2022-") }, "the installation has its own log")
    }

    @Test func testAlreadyRegisteredPackageIsRepaired() throws {
        let box = try Sandbox()
        try box.addRuntime(.crossover)
        try box.addDXVK()
        try box.manager.create(name: "games", runtimeID: "crossover")
        let bottleDir = box.paths.bottleDirectory("games")
        try box.write("", to: bottleDir.appendingPathComponent("installer.registered"))
        let content = PEBuilder.make(is64Bit: false)
        let server = FakeServer(content: content, finalURL: FakeServer.microsoft(for: content))
        try box.manager.install(.vcrun2022, bottle: "games",
                                downloader: ComponentDownloader(cache: box.root.appendingPathComponent("cache"),
                                                                fetch: server.fetch))
        expectTrue(box.manager.isInstalled(.vcrun2022, bottle: "games"))
        let calls = box.read(bottleDir.appendingPathComponent("installer.calls")).split(separator: "\n").map(String.init)
        expectEqual(calls.map { $0.split(separator: " ")[1] }, ["/install", "/repair", "/install", "/repair"])
    }

    @Test func testFailedInstallerIsReported() throws {
        let box = try Sandbox()
        try box.addRuntime(.crossover)
        try box.addDXVK()
        try box.manager.create(name: "games", runtimeID: "crossover")
        try box.write("1603", to: box.paths.bottleDirectory("games").appendingPathComponent("installer.exit"))
        try Self.wineStub.write(to: box.paths.prefix("games").appendingPathComponent("drive_c/windows/syswow64/msvcp140.dll"))
        let content = PEBuilder.make(is64Bit: false)
        let server = FakeServer(content: content, finalURL: FakeServer.microsoft(for: content))
        do {
            try box.manager.install(.vcrun2022, bottle: "games",
                                    downloader: ComponentDownloader(cache: box.root.appendingPathComponent("cache"),
                                                                    fetch: server.fetch))
            Issue.record("an installation with code 1603 must count as failed")
        } catch let error as ComponentError {
            guard case .installerFailed(let name, let code, _) = error else { Issue.record("\(error)"); return }
            expectEqual(name, "VC_redist.x86.exe")
            expectEqual(code, 1603 & 0xFF, "only the low 8 bits of the Windows code reach macOS")
        }
        expectFalse(box.manager.isInstalled(.vcrun2022, bottle: "games"))
        let stub = box.paths.prefix("games").appendingPathComponent("drive_c/windows/syswow64/msvcp140.dll")
        expectEqual(try Data(contentsOf: stub), Self.wineStub, "after a failure the Wine stub is in place")
    }

    @Test func testRebootAndNewerVersionCodesCountAsSuccess() throws {
        let vc = WindowsComponent.vcrun2022
        expectTrue(vc.isSuccess(exitCode: 0))
        expectTrue(vc.isSuccess(exitCode: 3010 & 0xFF), "3010 — restart required")
        expectTrue(vc.isSuccess(exitCode: 1638 & 0xFF), "1638 — a newer version is already installed")
        expectFalse(vc.isSuccess(exitCode: 1603 & 0xFF))
        expectFalse(vc.isSuccess(exitCode: 1))

        // The fake installer exits with code 3010: installation continues.
        let box = try Sandbox()
        try box.addRuntime(.crossover)
        try box.addDXVK()
        try box.manager.create(name: "games", runtimeID: "crossover")
        try box.write("3010", to: box.paths.bottleDirectory("games").appendingPathComponent("installer.exit"))
        let content = PEBuilder.make(is64Bit: false)
        let server = FakeServer(content: content, finalURL: FakeServer.microsoft(for: content))
        let downloader = ComponentDownloader(cache: box.root.appendingPathComponent("cache"), fetch: server.fetch)
        let error = try unwrap(expectThrowsError(try box.manager.install(.vcrun2022, bottle: "games", downloader: downloader)))
        guard case .notInstalled = error else { Issue.record("\(error)"); return }
        let calls = box.read(box.paths.bottleDirectory("games").appendingPathComponent("installer.calls"))
        expectEqual(calls.split(separator: "\n").count, 4, "after code 3010 installation continues: repair and the second architecture")
    }

    @Test func testRegistryFileFormat() {
        let text = BottleManager.overridesRegistry(["msvcp140", "vcruntime140"])
        expectEqual(text, "REGEDIT4\r\n\r\n[HKEY_CURRENT_USER\\Software\\Wine\\DllOverrides]\r\n"
                    + "\"msvcp140\"=\"native,builtin\"\r\n\"vcruntime140\"=\"native,builtin\"\r\n")
        expectFalse(WindowsComponent.vcrun2022.overrides.contains("ucrtbase"))
    }

    static let wineStub = Data("MZ".utf8) + Data(repeating: 0, count: 62)
        + Data("Wine builtin DLL".utf8) + Data(repeating: 0, count: 32)

    @Test func testWineStubIsNotNative() throws {
        let box = try Sandbox()
        let stub = box.root.appendingPathComponent("stub.dll")
        try Self.wineStub.write(to: stub)
        expectFalse(WinePrefixFiles.isNativeLibrary(stub))
        let real = box.root.appendingPathComponent("real.dll")
        try PEBuilder.make().write(to: real)
        expectTrue(WinePrefixFiles.isNativeLibrary(real))
        expectFalse(WinePrefixFiles.isNativeLibrary(box.root.appendingPathComponent("missing.dll")))
    }
}
