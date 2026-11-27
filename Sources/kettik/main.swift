import Foundation
import KettikCore

let usage = """
kettik — run Windows programs on a Mac through Wine

  kettik runtimes                                   detected Wine builds
  kettik runtimes import                            copy builds from Heroic into Kettik's own folder
  kettik report <profile>                           report on the last launch for troubleshooting
  kettik inspect <file.exe>                         detect the game's DirectX, bitness and engine
                                                    and suggest a bottle
  kettik bottle list                                list bottles
  kettik bottle create <name> [--runtime ID] [--graphics d3dmetal|dxvk|wined3d]
  kettik bottle dotnet <name>                       add .NET (Wine Mono) to an older bottle
  kettik bottle install <name> vcrun2022            download from Microsoft and silently install
                                                    Visual C++ 2015–2022 (about 40 MB)
  kettik bottle delete <name> --yes                 delete a bottle with everything in it
  kettik profile list                               list game profiles
  kettik profile add <name> --bottle <bottle> --exe <path> [--hud] [--no-esync] [--msync]
                           [--fps N] [--arg X]... [--env K=V]... [--override dll=n,b]...
  kettik profile delete <name>
  kettik run <profile> [--timeout sec]              launch a game from its profile
  kettik exec <bottle> [--timeout sec] [--override dll=mode]... <exe> [arguments...]
  kettik doctor <bottle>                            check that .NET, services and the Windows
                                                    functions launcher installers need work in the bottle
  kettik bench <bottle> [--runs N] [--esync] [--msync] [--async] [--hud] [--debug X] [--env K=V]...
                         [--override dll=mode]... [--label text] [--cooldown sec]
                         [--wait-cool sec] [-- parameters]
                                                    measure performance: FPS, worst frames, frame time,
                                                    CPU, memory, GPU, heat
  kettik kill <bottle>                              stop all processes in a bottle

Data lives in $KETTIK_HOME or in ~/Library/Application Support/Kettik.
Everything after “--” is passed to the program as is.
"""

func fail(_ message: String, code: Int32 = 1) -> Never {
    FileHandle.standardError.write(Data("Error: \(message)\n".utf8))
    exit(code)
}

// Options are parsed only up to the “--” separator; everything after it is program arguments.
var args = Array(CommandLine.arguments.dropFirst())
var passthrough: [String] = []
if let separator = args.firstIndex(of: "--") {
    passthrough = Array(args[(separator + 1)...])
    args = Array(args[..<separator])
}

func option(_ name: String) -> String? {
    guard let i = args.firstIndex(of: name) else { return nil }
    guard i + 1 < args.count else { fail("\(name) needs a value") }
    let value = args[i + 1]
    args.removeSubrange(i...(i + 1))
    return value
}

func options(_ name: String) -> [String] {
    var values: [String] = []
    while let value = option(name) { values.append(value) }
    return values
}

func flag(_ name: String) -> Bool {
    guard let i = args.firstIndex(of: name) else { return false }
    args.remove(at: i)
    return true
}

func positional(_ what: String) -> String {
    guard !args.isEmpty else { fail("missing: \(what)\n\n\(usage)", code: 2) }
    return args.removeFirst()
}

func keyValues(_ items: [String], option: String) -> [String: String] {
    var result: [String: String] = [:]
    for item in items {
        guard let eq = item.firstIndex(of: "=") else { fail("\(option) expects key=value, got “\(item)”") }
        result[String(item[..<eq])] = String(item[item.index(after: eq)...])
    }
    return result
}

func timeoutOption() -> TimeInterval? {
    guard let raw = option("--timeout") else { return nil }
    guard let seconds = TimeInterval(raw), seconds > 0 else { fail("--timeout expects a number of seconds") }
    return seconds
}

func report(_ result: RunResult) -> Never {
    print(result.stdout, terminator: result.stdout.hasSuffix("\n") || result.stdout.isEmpty ? "" : "\n")
    let status = result.timedOut ? "stopped after timeout" : "exit code \(result.exitCode)"
    FileHandle.standardError.write(Data("[\(status), log: \(result.logFile.path)]\n".utf8))
    exit(result.timedOut ? 124 : result.exitCode)
}

let manager = BottleManager()
do {
    let upgraded = manager.enableESyncInExistingProfiles()
    if !upgraded.isEmpty {
        FileHandle.standardError.write(Data("ESync enabled in profiles: \(upgraded.joined(separator: ", "))\n".utf8))
    }
}

do {
    switch positional("command") {
    case "runtimes":
        if args.first == "import" {
            let source = RuntimeLocator.heroicToolsDirectory
            let destination = RuntimeLocator.ownToolsDirectory
            FileHandle.standardError.write(Data("Copying builds from \(source.path)\nto \(destination.path) (several gigabytes)…\n".utf8))
            let items = try RuntimeImporter.importAll(from: source, to: destination)
            if items.isEmpty { fail("no Wine builds in \(source.path)") }
            for item in items { print("\(item.copied ? "copied " : "present") \(item.name)") }
            break
        }
        let found = manager.locator.discover()
        if found.isEmpty {
            fail("no Wine builds found in:\n" + manager.locator.toolsDirectories.map(\.path).joined(separator: "\n"))
        }
        for r in found {
            let graphics = r.supportedGraphics.map(\.rawValue).joined(separator: ", ")
            let own = r.root.path.hasPrefix(RuntimeLocator.ownToolsDirectory.path) ? "own copy" : "from Heroic"
            let versions = r.versionSummary(wine: r.wineVersion())
            let sync = [r.syncSupport.esync ? "ESync" : nil, r.syncSupport.msync ? "MSync" : nil].compactMap { $0 }
            print("\(r.id.padding(toLength: 10, withPad: " ", startingAt: 0)) \(r.kind.displayName)"
                  + (versions.isEmpty ? "" : " — \(versions)") + "; graphics: \(graphics); "
                  + "accelerators: \(sync.isEmpty ? "none" : sync.joined(separator: ", ")); \(own)")
        }
        print("DXVK: \(manager.locator.dxvkDirectory()?.lastPathComponent ?? "not found")")

    case "report":
        let profile = try manager.profiles.find(positional("profile name"))
        print(manager.report(for: profile))

    case "inspect":
        let file = URL(fileURLWithPath: positional("path to .exe"))
        guard let info = GameInspector.inspect(executable: file) else {
            fail("\(file.path) is not a Windows program or can't be read")
        }
        print("Game: \(info.summary)")
        if info.apis.count > 1 { print("All detected APIs: \(info.apis.map(\.displayName).joined(separator: ", "))") }
        if !info.evidence.isEmpty { print("Found in: \(info.evidence.joined(separator: ", "))") }
        let bottles = manager.bottles.list()
        if let best = GameInspector.recommendedBottle(for: info, among: bottles) {
            print("Suggested bottle: \(best.name) (\(best.graphics.displayName))")
        } else if let api = info.primaryAPI, api.preferredGraphics.isEmpty {
            print("\(api.displayName) goes through WineD3D in any bottle: any bottle will do")
        } else if info.primaryAPI != nil {
            print("No suitable bottle: \(info.primaryAPI!.preferredGraphics.map(\.displayName).joined(separator: " or ")) graphics needed")
        }

    case "bottle":
        switch positional("bottle subcommand") {
        case "list":
            for b in manager.bottles.list() {
                let extras = WindowsComponent.all.filter { manager.isInstalled($0, bottle: b.name) }.map(\.id)
                print("\(b.name.padding(toLength: 20, withPad: " ", startingAt: 0)) \(b.runtimeID), \(b.graphics.rawValue)"
                      + (extras.isEmpty ? "" : "; installed: \(extras.joined(separator: ", "))"))
            }
        case "create":
            let runtime = option("--runtime") ?? "gptk"
            let graphicsRaw = option("--graphics")
            var graphics: GraphicsBackend?
            if let graphicsRaw {
                guard let parsed = GraphicsBackend(rawValue: graphicsRaw) else { fail("unknown graphics “\(graphicsRaw)”") }
                graphics = parsed
            }
            let name = positional("bottle name")
            FileHandle.standardError.write(Data("Creating bottle “\(name)”, this takes about 30 seconds…\n".utf8))
            let bottle = try manager.create(name: name, runtimeID: runtime, graphics: graphics)
            print("Done: \(bottle.name) (\(bottle.runtimeID), \(bottle.graphics.rawValue)) in \(manager.paths.bottleDirectory(name).path)")
            print(manager.hasDotNet(name: name)
                ? ".NET (Wine Mono) enabled"
                : ".NET not enabled: .NET-based installers may not work in this bottle")
        case "dotnet":
            let name = positional("bottle name")
            guard try manager.addDotNet(name: name) else { fail("could not add .NET to bottle “\(name)”") }
            print(".NET (Wine Mono) enabled in bottle “\(name)”")
        case "install":
            let name = positional("bottle name")
            let id = positional("component (\(WindowsComponent.all.map(\.id).joined(separator: ", ")))")
            guard let component = WindowsComponent.find(id) else { throw ComponentError.unknown(id) }
            if manager.isInstalled(component, bottle: name) {
                print("\(component.displayName) is already installed in bottle “\(name)”")
                break
            }
            try manager.install(component, bottle: name) { FileHandle.standardError.write(Data(($0 + "\n").utf8)) }
            print("\(component.displayName) installed into bottle “\(name)”")
        case "delete":
            let confirmed = flag("--yes")
            let name = positional("bottle name")
            guard confirmed else {
                fail("deletion can't be undone and erases everything installed in the bottle. Repeat with --yes")
            }
            try manager.delete(name: name)
            print("Bottle “\(name)” deleted")
        case let other:
            fail("unknown bottle subcommand “\(other)”", code: 2)
        }

    case "profile":
        switch positional("profile subcommand") {
        case "list":
            for p in manager.profiles.list() {
                print("\(p.name.padding(toLength: 24, withPad: " ", startingAt: 0)) bottle \(p.bottle), \(p.executable)")
            }
        case "add":
            guard let bottle = option("--bottle") else { fail("--bottle is required") }
            guard let exe = option("--exe") else { fail("--exe is required") }
            var fps: Int?
            if let raw = option("--fps") {
                guard let parsed = Int(raw), parsed > 0 else { fail("--fps expects a whole number") }
                fps = parsed
            }
            // ESync turns on by itself if the bottle's build supports it; “--no-esync” disables it.
            let support = (try? manager.bottles.load(bottle))
                .flatMap { manager.locator.runtime(id: $0.runtimeID) }?.syncSupport ?? .none
            let wantESync = flag("--esync"), noESync = flag("--no-esync")
            var profile = GameProfile(
                name: "", bottle: bottle, executable: exe,
                arguments: options("--arg") + passthrough,
                metalHUD: flag("--hud"), esync: wantESync || (support.esync && !noESync), msync: flag("--msync"),
                frameRateLimit: fps,
                dllOverrides: keyValues(options("--override"), option: "--override"),
                environment: keyValues(options("--env"), option: "--env"))
            profile.name = positional("profile name")
            _ = try manager.bottles.load(bottle)
            if (try? manager.profiles.find(profile.name)) != nil { fail("profile “\(profile.name)” already exists") }
            try manager.profiles.save(profile)
            print("Profile “\(profile.name)” saved"
                  + (profile.esync || profile.msync
                     ? " (\(SyncMode(esync: profile.esync, msync: profile.msync).displayName) enabled)" : ""))
        case "delete":
            let profile = try manager.profiles.find(positional("profile name"))
            try manager.profiles.delete(profile.id)
            print("Profile “\(profile.name)” deleted")
        case let other:
            fail("unknown profile subcommand “\(other)”", code: 2)
        }

    case "run":
        let timeout = timeoutOption()
        var profile = try manager.profiles.find(positional("profile name"))
        profile.arguments += passthrough
        report(try manager.run(profile: profile, timeout: timeout))

    case "exec":
        let timeout = timeoutOption()
        let overrides = keyValues(options("--override"), option: "--override")
        let bottle = positional("bottle name")
        let command = args + passthrough
        guard !command.isEmpty else { fail("no program given") }
        report(try manager.exec(bottle: bottle, command: command, timeout: timeout, overrides: overrides))

    case "doctor":
        let name = positional("bottle name")
        guard let probe = CompatibilityProbe.locate() else {
            fail("api_probe.exe not found: build it with “bash scripts/build_tests.sh” or set KETTIK_PROBE")
        }
        let bottle = try manager.bottles.load(name)
        if let runtime = manager.locator.runtime(id: bottle.runtimeID) {
            print("Build: \(runtime.kind.displayName) — \(runtime.versionSummary(wine: runtime.wineVersion()))")
        }
        print("Graphics: \(bottle.graphics.displayName)")
        if let runtime = manager.locator.runtime(id: bottle.runtimeID) {
            let support = runtime.syncSupport
            let list = [support.esync ? "ESync" : nil, support.msync ? "MSync" : nil].compactMap { $0 }
            print("Sync accelerators: " + (list.isEmpty ? "the build supports neither ESync nor MSync" : list.joined(separator: ", "))
                  + (manager.lastSyncMode(bottle: name).map { "; last launch: \($0.displayName)" } ?? ""))
        }
        let result = try manager.probe(bottle: name, executable: probe)
        for line in result.lines where line.status != .info {
            print("\(line.status == .pass ? "works      " : "BROKEN     ") \(line.text)")
        }
        if result.advice.isEmpty {
            print("\nNo problems found: .NET, Windows services and the required system functions are in place.")
        } else {
            print("\nWhat this means:")
            for item in result.advice { print("- \(item)") }
        }
        if !result.passed && result.advice.isEmpty { exit(1) }
        if !result.completed { exit(1) }

    case "bench":
        let runs = option("--runs").flatMap { Int($0) } ?? 3
        let cooldown = option("--cooldown").flatMap { Double($0) } ?? 5
        let label = option("--label") ?? ""
        let waitCool = option("--wait-cool").flatMap { Double($0) }
        let debug = option("--debug")
        let esync = flag("--esync"), msync = flag("--msync"), hud = flag("--hud")
        let asyncShaders = flag("--async")
        let environment = keyValues(options("--env"), option: "--env")
        let overrides = keyValues(options("--override"), option: "--override")
        let name = positional("bottle name")
        guard let exe = CompatibilityProbe.locate(name: "bench_test.exe", environmentKey: "KETTIK_BENCH") else {
            fail("bench_test.exe not found: build it with “bash scripts/build_tests.sh” or set KETTIK_BENCH")
        }
        let bottle = try manager.bottles.load(name)
        let runtime = manager.locator.runtime(id: bottle.runtimeID)
        let versions = runtime.map { $0.versionSummary(wine: $0.wineVersion()) } ?? ""
        // Fixed id: benchmarks share one shader cache instead of a new folder per run.
        // Background shaders are off by default so results stay comparable with earlier ones.
        let profile = GameProfile(
            id: UUID(uuidString: "00000000-0000-0000-0000-0000000be5c0")!,
            name: "bench", bottle: name, executable: exe.path, arguments: args + passthrough,
            metalHUD: hud, esync: esync, msync: msync, dxvkAsync: asyncShaders, dllOverrides: overrides,
            environment: environment, wineDebug: debug)
        func note(_ text: String) { FileHandle.standardError.write(Data((text + "\n").utf8)) }
        note("Benchmark: bottle \(name) (\(bottle.runtimeID), \(bottle.graphics.rawValue)), \(versions)")
        note("Settings: ESync \(esync ? "on" : "off"), MSync \(msync ? "on" : "off")"
             + (debug.map { ", WINEDEBUG=\($0)" } ?? "")
             + (environment.isEmpty ? "" : ", " + environment.keys.sorted().map { "\($0)=\(environment[$0]!)" }.joined(separator: " "))
             + (profile.arguments.isEmpty ? "" : "; parameters: " + profile.arguments.joined(separator: " ")))
        func format(_ value: Double?, _ digits: Int = 1) -> String {
            value.map { String(format: "%.\(digits)f", $0) } ?? "—"
        }
        // Heat from earlier work lowers the result, so the series starts with a cooled-down chassis.
        if let limit = waitCool {
            let started = Date()
            while ProcessInfo.processInfo.thermalState != .nominal, Date().timeIntervalSince(started) < limit {
                Thread.sleep(forTimeInterval: 5)
            }
            let waited = Int(Date().timeIntervalSince(started))
            if ProcessInfo.processInfo.thermalState != .nominal {
                note("the chassis didn't cool down in \(waited) s, measuring while warm")
            } else if waited > 0 {
                note("waited \(waited) s to cool down")
            }
        }
        let summary = try manager.bench(profile: profile, runs: runs, cooldown: cooldown) { index, run in
            guard let run else { return note("run \(index): did not finish") }
            note("run \(index): \(format(run.number("avg_fps"))) FPS, 1% low \(format(run.number("low1_fps"))), "
                 + "work \(format(run.number("work_ms_avg"), 2)) ms, present \(format(run.number("present_ms_avg"), 2)) ms")
        }
        guard !summary.runs.isEmpty else { fail("no run finished, see the logs of bottle “\(name)”") }

        let rows: [(String, String, Int)] = [
            ("Average FPS", "avg_fps", 1), ("1% low frames, FPS", "low1_fps", 1),
            ("0.1% low frames, FPS", "low01_fps", 1), ("Frame, median, ms", "frame_ms_p50", 2),
            ("Frame, 99th percentile, ms", "frame_ms_p99", 2), ("CPU work per frame, ms", "work_ms_avg", 2),
            ("Present wait per frame, ms", "present_ms_avg", 2), ("FPS without present wait", "work_fps", 1),
            ("Stutters (frame > 2.5× median)", "stutters", 0), ("Time to first frame, ms", "startup_ms", 0),
        ]
        print("Metric".padding(toLength: 34, withPad: " ", startingAt: 0) + "    mean     min     max   spread")
        for (title, key, digits) in rows {
            guard let stat = summary.stat(key) else { continue }
            let cells = [stat.mean, stat.min, stat.max].map { format($0, digits).leftPadded(8) }.joined()
            print(title.padding(toLength: 34, withPad: " ", startingAt: 0) + cells
                  + String(format: "%7.1f %%", stat.spreadPercent))
        }
        let cpu = BenchStat(summary.usage.map(\.cpuCores)), memory = BenchStat(summary.usage.map(\.memoryPeakMB))
        let gpu = BenchStat(summary.usage.compactMap(\.gpuAveragePercent))
        print("CPU: \(format(cpu?.mean, 2)) cores; Wine memory up to \(format(memory?.max, 0)) MB; "
              + "GPU \(gpu.map { format($0.mean, 0) + " %" } ?? "no data"); heat: \(summary.thermalWorst)"
              + (summary.usage.compactMap(\.memoryPressureWorst).max().map { $0 > 1 ? "; memory pressure, level \($0)" : "" } ?? ""))
        if summary.failedRuns > 0 { print("Runs that didn't finish: \(summary.failedRuns)") }
        if let fps = summary.stat("avg_fps"), fps.spreadPercent > 5, summary.runs.count > 1 {
            print("Warning: spread above 5 %, these measurements can't be compared with other configurations.")
        }

        // Each series is appended as a JSON line to the shared benchmark journal.
        let record: [String: Any] = [
            "date": ISO8601DateFormatter().string(from: Date()), "label": label, "bottle": name,
            "runtime": bottle.runtimeID, "graphics": bottle.graphics.rawValue, "versions": versions,
            "settings": ["esync": esync, "msync": msync, "hud": hud, "wineDebug": debug ?? "",
                         "environment": environment, "overrides": overrides] as [String: Any],
            "arguments": profile.arguments, "failedRuns": summary.failedRuns,
            "runs": summary.runs.map(\.values),
            "usage": summary.usage.map { [
                "cpuCores": $0.cpuCores, "memoryPeakMB": $0.memoryPeakMB, "gpuAveragePercent": $0.gpuAveragePercent ?? -1,
                "gpuPeakPercent": $0.gpuPeakPercent ?? -1, "thermalWorst": $0.thermalWorst,
                "memoryPressureWorst": $0.memoryPressureWorst ?? -1, "samples": $0.samples,
            ] as [String: Any] },
        ]
        let journal = manager.paths.home.appendingPathComponent("benchmarks/results.jsonl")
        try FileManager.default.createDirectory(at: journal.deletingLastPathComponent(), withIntermediateDirectories: true)
        var line = try JSONSerialization.data(withJSONObject: record, options: [.sortedKeys])
        line.append(0x0A)
        if let handle = try? FileHandle(forWritingTo: journal) {
            defer { try? handle.close() }
            try handle.seekToEnd()
            try handle.write(contentsOf: line)
        } else {
            try line.write(to: journal)
        }
        note("Written to \(journal.path)")

    case "kill":
        let name = positional("bottle name")
        try manager.kill(name: name)
        print("Processes of bottle “\(name)” stopped")

    case "help", "--help", "-h":
        print(usage)

    case let other:
        fail("unknown command “\(other)”\n\n\(usage)", code: 2)
    }
} catch {
    fail(error.localizedDescription)
}

extension String {
    /// Pads the string with spaces on the left to `width`.
    func leftPadded(_ width: Int) -> String {
        count >= width ? self : String(repeating: " ", count: width - count) + self
    }
}
