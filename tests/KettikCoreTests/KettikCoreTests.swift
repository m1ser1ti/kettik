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
        expectEqual(gptk.wineVersion(), "9.9", "название в скобках к версии не относится")
        expectEqual(gptk.versionSummary(wine: gptk.wineVersion()), "Wine 9.9, D3DMetal 3.0")

        expectNil(crossover.d3dMetalVersion)
        expectEqual(crossover.monoVersion, "10.0.0", "берётся самая новая версия, а не последняя по алфавиту")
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
        expectNil(env["SECRET_TOKEN"], "посторонние переменные не должны попадать в Wine")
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
                       "переопределение из профиля важнее графического")
        expectEqual(env["WINEDEBUG"], "+loaddll", "явная переменная профиля важнее wineDebug")
        expectEqual(env["CUSTOM"], "1")
    }

    @Test func testFrameLimitIgnoredWithoutDXVK() {
        let bottle = Bottle(name: "b", runtimeID: "gptk", graphics: .d3dmetal)
        let profile = GameProfile(name: "G", bottle: "b", executable: "x.exe", frameRateLimit: 60)
        let env = LaunchPlanner.environment(bottle: bottle, runtime: gptk, paths: paths, profile: profile, base: base)
        expectNil(env["DXVK_FRAME_RATE"])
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
        for bad in ["", "../etc", "a/b", "имя", "a b", ".", String(repeating: "a", count: 65)] {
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
        expectTrue(onTimeout.wait(timeout: 2), "onTimeout должен быть вызван")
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
        expectLess(Date().timeIntervalSince(started), 2, "нельзя ждать фоновые процессы Wine")
    }

    @Test func testUsesWorkingDirectory() throws {
        let box = try Sandbox()
        var plan = try makePlan(box, ["game.exe"])
        let dir = box.root.appendingPathComponent("game dir")
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        plan.workingDirectory = dir
        // Временный каталог macOS — символическая ссылка (/var → /private/var),
        // а `pwd -P` в процессе печатает настоящий путь, поэтому сравниваем с realpath.
        let resolved = try unwrap(realpath(dir.path, nil))
        defer { free(resolved) }
        let expected = String(cString: resolved)
        let stdout = try WineRunner().run(plan).stdout
        expectTrue(stdout.contains("cwd:\(expected)\n"), "ожидался \(expected), вывод: \(stdout)")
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
                       "при создании отключаются только Mono и Gecko")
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
                      "берётся самая новая версия Mono: \(calls)")
        let system32 = box.paths.prefix("net").appendingPathComponent("drive_c/windows/system32")
        expectEqual(box.read(system32.appendingPathComponent("d3d11.dll")), "dxvk64-d3d11",
                       "DXVK ставится и после подключения .NET")
    }

    @Test func testCreateWithoutMonoLeavesBottleUsable() throws {
        let box = try Sandbox()
        try box.addRuntime(.gptk, wineName: "wine64", d3dMetal: true)
        try box.manager.create(name: "plain", runtimeID: "gptk")
        expectFalse(box.manager.hasDotNet(name: "plain"))
        expectFalse(FileManager.default.fileExists(
            atPath: box.paths.bottleDirectory("plain").appendingPathComponent("msiexec.calls").path))
        expectFalse(try box.manager.addDotNet(name: "plain"), "в сборке нет Mono — подключать нечего")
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
                Issue.record("ожидалась initTimedOut, получено \(error)")
                return
            }
        }
        expectLess(Date().timeIntervalSince(started), 10, "создание не должно ждать зависший Wine")
        expectEqual(box.read(box.paths.bottleDirectory("stuck").appendingPathComponent("wineserver.calls")), "-k\n",
                    "сервер Wine останавливается, ожидание --wait пропускается")
        expectEqual(manager.bottles.list(), [], "зависшая бутылка не должна появиться в списке")
        expectFalse(FileManager.default.fileExists(atPath: box.paths.prefix("stuck").path),
                    "недоделанный prefix убирается")
        let logs = try FileManager.default.contentsOfDirectory(atPath: box.paths.logs("stuck").path)
        expectTrue(logs.contains { $0.hasPrefix("init-") }, "лог неудачной попытки остаётся")

        // То же имя можно использовать снова, уже с исправной сборкой.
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
                Issue.record("ожидалась runtimePathTooLong, получено \(error)")
                return
            }
        }
        expectFalse(manager.bottles.exists("b"))
        expectFalse(FileManager.default.fileExists(atPath: box.paths.bottleDirectory("b").path),
                    "проверка пути идёт до создания каталога бутылки")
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
        expectFalse(manager.bottles.exists("a"), "неудачная проверка не должна оставлять каталог")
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
        expectTrue(FileManager.default.fileExists(atPath: box.paths.home.path), "удаление не выходит за каталог бутылки")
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
        expectEqual(box.read(dll.appendingPathExtension("orig")), "builtin", "повторная установка не затирает исходную DLL")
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
        expectTrue(found[0].root.path.hasPrefix(own.tools.path), "своя копия важнее копии Heroic")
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

        // После копирования сборки находятся и запускаются без каталога Heroic.
        let own = RuntimeLocator(toolsDirectory: destination)
        expectEqual(own.discover().map(\.id), ["gptk", "crossover"])
        expectEqual(own.runtime(id: "gptk")?.supportedGraphics, [.d3dmetal])
        expectNotNil(own.dxvkDirectory())
        let manager = BottleManager(paths: heroic.paths, locator: own)
        try manager.create(name: "b", runtimeID: "crossover")
        expectTrue(try manager.exec(bottle: "b", command: ["x.exe"]).stdout.contains("args:x.exe"))

        let second = try RuntimeImporter.importAll(from: heroic.tools, to: destination)
        expectEqual(second.map(\.copied), [false, false, false], "повторный импорт ничего не перезаписывает")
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

        expectTrue(report.contains("Система: macOS 27.3.0, Apple M4, 16 ГБ"))
        expectTrue(report.contains("Бутылка: b (gptk, d3dmetal)"))
        expectTrue(report.contains("Файл: ~/Games/game.exe"))
        expectTrue(report.contains("HUD вкл, ESync выкл, MSync выкл, лимит FPS 60"))
        expectTrue(report.contains("Переопределения DLL: d3d11=n"))
        expectTrue(report.contains("Найденные проблемы: Игре не хватает библиотеки"))
        expectTrue(report.contains("Конец лога (run-20261112-010203.log):"))
        expectTrue(report.contains("loading ~/Games/data"))
        expectTrue(report.contains("Переменные окружения: API_TOKEN"))
        expectFalse(report.contains("super-secret"), "значения переменных не должны попадать в отчёт")
        expectFalse(report.contains(home), "домашний каталог должен быть заменён на ~")
    }

    @Test func testReportForMissingBottleAndLog() throws {
        let box = try Sandbox()
        let report = box.manager.report(for: GameProfile(name: "G", bottle: "gone", executable: "C:\\g.exe"))
        expectTrue(report.contains("Бутылка: gone — не найдена"))
        expectTrue(report.contains("Сборка Wine: не найдена"))
        expectTrue(report.contains("Конец лога (лога нет):\n(пусто)"))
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
        expectTrue(tail.hasPrefix("line "), "обрезка не должна оставлять кусок строки: \(tail.prefix(20))")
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
        // Эти строки есть в логе исправного запуска CrossOver + DXVK.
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
    INFO  Wine 8.0.1, Windows 6.2 сборка 9200, 64-разрядный процесс
    PASS  .NET (Wine Mono): C:\\windows\\Microsoft.NET\\Framework64\\
    FAIL  TreeSetNamedSecurityInfoW: функции нет в advapi32.dll
    PASS  Служба: регистрация (CreateService)
    PASS  Служба: запуск (StartService)
    RESULT FAIL (провалено проверок: 1)
    """

    @Test func testParsesProbeOutput() {
        let report = CompatibilityProbe.parse(healthy)
        expectTrue(report.completed)
        expectEqual(report.wineVersion, "8.0.1")
        expectEqual(report.lines.count, 5)
        expectEqual(report.failures.map(\.text), ["TreeSetNamedSecurityInfoW: функции нет в advapi32.dll"])
        expectFalse(report.passed)
        expectEqual(report.advice.count, 1)
        expectTrue(report.advice[0].contains("Epic Online Services"), report.advice[0])
    }

    @Test func testCleanProbeHasNoAdvice() {
        let report = CompatibilityProbe.parse("INFO  Wine 10.0\nPASS  .NET (Wine Mono): x\nRESULT PASS (провалено проверок: 0)\n")
        expectTrue(report.passed)
        expectEqual(report.advice, [])
    }

    @Test func testAdviceForEachKnownFailure() {
        let report = CompatibilityProbe.parse("""
        INFO  Wine 11.17, Windows 6.2
        FAIL  .NET (Wine Mono): ключ InstallRoot не найден
        FAIL  Служба: запуск (StartService): ошибка 2
        FAIL  Служба: перешла в RUNNING: состояние 1
        RESULT FAIL (провалено проверок: 3)
        """)
        expectEqual(report.advice.count, 3, "две строки про службы дают один совет: \(report.advice)")
        expectTrue(report.advice[0].contains("kettik bottle dotnet"))
        expectTrue(report.advice[1].contains("службы"))
        expectTrue(report.advice[2].contains("Wine 11"), "известная проблема Wine 11 сообщается по версии")
    }

    @Test func testUnfinishedProbeIsReported() {
        let report = CompatibilityProbe.parse("args:probe.exe\nprefix:/p\n")
        expectFalse(report.completed)
        expectFalse(report.passed)
        expectEqual(report.advice.count, 1)
        expectTrue(report.advice[0].contains("не дал результата"))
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
        expectEqual(locate(["KETTIK_PROBE": "/no/such/probe.exe"]), inApp.path, "несуществующий путь пропускается")
    }

    @Test func testProbeRunsInsideBottle() throws {
        let box = try Sandbox()
        try box.addRuntime(.gptk, wineName: "wine64", d3dMetal: true)
        try box.manager.create(name: "b", runtimeID: "gptk")
        let exe = box.root.appendingPathComponent("api_probe.exe")
        try box.write("MZ", to: exe)
        // Поддельный Wine зонд не выполняет, поэтому итога нет — это тоже должно разбираться без сбоя.
        let report = try box.manager.probe(bottle: "b", executable: exe)
        expectFalse(report.completed)
        expectThrows(try box.manager.probe(bottle: "none", executable: exe))
    }
}
