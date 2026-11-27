import Foundation

/// Copies DLLs from the DXVK package into a bottle. The original Wine files are kept alongside as `*.orig`.
public enum DXVKInstaller {
    static let layout: [(source: String, destination: String)] = [
        ("x64", "drive_c/windows/system32"),
        ("x32", "drive_c/windows/syswow64"),
    ]
    static let dlls = ["d3d11.dll", "d3d10core.dll"]

    /// Returns the list of installed files.
    @discardableResult
    public static func install(from dxvk: URL, intoPrefix prefix: URL) throws -> [URL] {
        let fm = FileManager.default
        var installed: [URL] = []
        for (source, destination) in layout {
            let dstDir = prefix.appendingPathComponent(destination)
            guard fm.fileExists(atPath: dstDir.path) else { continue }
            for dll in dlls {
                let src = dxvk.appendingPathComponent(source).appendingPathComponent(dll)
                guard fm.fileExists(atPath: src.path) else { continue }
                let dst = dstDir.appendingPathComponent(dll)
                let backup = dstDir.appendingPathComponent(dll + ".orig")
                if fm.fileExists(atPath: dst.path) {
                    if fm.fileExists(atPath: backup.path) {
                        try fm.removeItem(at: dst)
                    } else {
                        try fm.moveItem(at: dst, to: backup)
                    }
                }
                try fm.copyItem(at: src, to: dst)
                installed.append(dst)
            }
        }
        guard !installed.isEmpty else { throw KettikError.dxvkNotFound }
        return installed
    }
}

/// .NET support in a bottle through Wine Mono, which ships inside the Wine build.
///
/// Mono itself is used straight from `share/wine/mono`, but without the support package the bottle has
/// neither a `Microsoft.NET` directory nor registry keys, and .NET-based installers (such as the EA app) crash.
public enum MonoSupport {
    /// The `winemono-support.msi` package of the newest Mono version in the build, or `nil` if the build has no Mono.
    public static func installer(in runtime: Runtime) -> URL? {
        let monoRoot = runtime.root.appendingPathComponent("share/wine/mono")
        let versions = (try? FileManager.default.contentsOfDirectory(atPath: monoRoot.path)) ?? []
        return versions
            .filter { $0.hasPrefix("wine-mono-") }
            .sorted { $0.compare($1, options: .numeric) == .orderedDescending }
            .map { monoRoot.appendingPathComponent($0).appendingPathComponent("support/winemono-support.msi") }
            .first { FileManager.default.fileExists(atPath: $0.path) }
    }

    /// A macOS path in a form Windows programs understand: Wine exposes the disk root as `Z:`.
    public static func windowsPath(_ url: URL) -> String {
        "Z:" + url.path.replacingOccurrences(of: "/", with: "\\")
    }

    /// Whether the support package is installed in the bottle.
    public static func isInstalled(inPrefix prefix: URL) -> Bool {
        FileManager.default.fileExists(
            atPath: prefix.appendingPathComponent("drive_c/windows/Microsoft.NET").path)
    }
}

/// The thread synchronization mode Wine is running with in a bottle.
///
/// All programs in a bottle are served by one Wine server, and the mode is chosen when it starts.
/// A program with a different mode does not start at all ("Failed to open esync shared memory file").
public struct SyncMode: Equatable, Sendable {
    public var esync: Bool
    public var msync: Bool

    public init(esync: Bool, msync: Bool) {
        self.esync = esync
        self.msync = msync
    }

    /// The mode that results from the launch environment on a given build. Unsupported
    /// accelerators don't count: Wine simply doesn't read such a variable.
    public init(environment: [String: String], support: SyncSupport) {
        esync = support.esync && environment["WINEESYNC"] == "1"
        msync = support.msync && environment["WINEMSYNC"] == "1"
    }

    public init?(description: String) {
        let text = description.trimmingCharacters(in: .whitespacesAndNewlines)
        guard let match = ["esync=0 msync=0", "esync=1 msync=0", "esync=0 msync=1", "esync=1 msync=1"]
            .firstIndex(of: text) else { return nil }
        esync = match == 1 || match == 3
        msync = match == 2 || match == 3
    }

    public var description: String { "esync=\(esync ? 1 : 0) msync=\(msync ? 1 : 0)" }

    public var displayName: String {
        switch (esync, msync) {
        case (false, false): return "no accelerators"
        case (true, false): return "ESync"
        case (false, true): return "MSync"
        case (true, true): return "ESync and MSync"
        }
    }

    func apply(to environment: inout [String: String]) {
        environment["WINEESYNC"] = esync ? "1" : nil
        environment["WINEMSYNC"] = msync ? "1" : nil
    }
}

/// A launch for which the bottle and Wine build have been found and the plan computed.
public struct PreparedLaunch: Equatable, Sendable {
    public let plan: LaunchPlan
    public let runtime: Runtime
    public let prefix: URL
}

/// Bottle operations: create, delete, run programs, stop.
public struct BottleManager: Sendable {
    public let paths: AppPaths
    public let locator: RuntimeLocator
    public let runner: WineRunner
    /// How many seconds to wait for bottle initialization (`wineboot --init`).
    public let initTimeout: TimeInterval
    /// How many seconds to wait for the Wine server of a previous launch with another sync mode to exit.
    public let syncSettleTimeout: TimeInterval

    /// Windows programs can't open paths longer than 260 characters. During initialization Wine reads
    /// its `share/wine/wine.inf` by full path and loops forever on a longer one.
    public static let maxRuntimePathLength = 240

    public init(paths: AppPaths = AppPaths(), locator: RuntimeLocator = RuntimeLocator(),
                runner: WineRunner = WineRunner(), initTimeout: TimeInterval = 300,
                syncSettleTimeout: TimeInterval = 8) {
        self.paths = paths
        self.locator = locator
        self.runner = runner
        self.initTimeout = initTimeout
        self.syncSettleTimeout = syncSettleTimeout
    }

    public var bottles: BottleStore { BottleStore(paths: paths) }
    public var profiles: ProfileStore { ProfileStore(paths: paths) }

    func runtime(for bottle: Bottle) throws -> Runtime {
        guard let runtime = locator.runtime(id: bottle.runtimeID) else {
            throw KettikError.runtimeNotFound(bottle.runtimeID)
        }
        return runtime
    }

    /// Creates a bottle: directory, Wine prefix (`wineboot --init`), DXVK if needed.
    /// - Parameter graphics: `nil` means the default backend for the chosen build.
    @discardableResult
    public func create(name: String, runtimeID: String, graphics: GraphicsBackend? = nil) throws -> Bottle {
        try BottleName.validate(name)
        guard !bottles.exists(name) || isFailedLeftover(name) else { throw KettikError.bottleExists(name) }
        guard let runtime = locator.runtime(id: runtimeID) else { throw KettikError.runtimeNotFound(runtimeID) }
        let longestRuntimePath = runtime.root.appendingPathComponent("share/wine/wine.inf").path
        guard longestRuntimePath.count <= Self.maxRuntimePathLength else {
            throw KettikError.runtimePathTooLong(path: runtime.root.path, limit: Self.maxRuntimePathLength)
        }
        let chosen = graphics ?? runtime.defaultGraphics
        guard runtime.supportedGraphics.contains(chosen) else {
            throw KettikError.unsupportedGraphics(runtime: runtimeID, graphics: chosen)
        }
        var dxvk: URL?
        if chosen == .dxvk {
            guard let found = locator.dxvkDirectory() else { throw KettikError.dxvkNotFound }
            dxvk = found
        }

        let bottle = Bottle(name: name, runtimeID: runtimeID, graphics: chosen)
        try FileManager.default.createDirectory(at: paths.bottleDirectory(name), withIntermediateDirectories: true)

        // mscoree and mshtml are disabled during initialization so that Wine doesn't show windows
        // offering to download Mono and Gecko. Graphics overrides aren't needed here.
        var initBottle = bottle
        initBottle.graphics = .wined3d
        let plan = LaunchPlanner.plan(
            command: ["wineboot", "--init"], bottle: initBottle, runtime: runtime, paths: paths,
            extraOverrides: ["mscoree": "", "mshtml": ""], logPrefix: "init")
        // On timeout stop the Wine server: otherwise a hung wineboot keeps running,
        // and the `--wait` below never finishes.
        let prefix = paths.prefix(name)
        let result = try runner.run(plan, timeout: initTimeout, onTimeout: {
            runner.wineserver(["-k"], runtime: runtime, prefix: prefix)
        })
        // After a failure remove the half-made prefix but keep the logs: they show the cause,
        // and the same name can be used again.
        guard !result.timedOut else {
            try? FileManager.default.removeItem(at: prefix)
            throw KettikError.initTimedOut(log: plan.logFile.path)
        }
        runner.wineserver(["--wait"], runtime: runtime, prefix: prefix)
        let registry = paths.prefix(name).appendingPathComponent("system.reg")
        guard result.exitCode == 0, FileManager.default.fileExists(atPath: registry.path) else {
            try? FileManager.default.removeItem(at: prefix)
            throw KettikError.initFailed(exitCode: result.exitCode, log: plan.logFile.path)
        }

        // A failure here doesn't cancel creation: the bottle works for games without .NET too.
        // The result is visible through `hasDotNet(name:)`.
        _ = try? installDotNet(bottle: initBottle, runtime: runtime)

        if let dxvk {
            try DXVKInstaller.install(from: dxvk, intoPrefix: paths.prefix(name))
        }
        try bottles.save(bottle)
        return bottle
    }

    /// The directory is left over from a failed creation: it has neither a bottle description nor a prefix (only logs).
    func isFailedLeftover(_ name: String) -> Bool {
        let fm = FileManager.default
        return !fm.fileExists(atPath: paths.bottleFile(name).path) && !fm.fileExists(atPath: paths.prefix(name).path)
    }

    /// Installs the Wine Mono support package from the bottle's Wine build.
    /// - Returns: `false` if the build has no Mono or the installation failed.
    @discardableResult
    func installDotNet(bottle: Bottle, runtime: Runtime) throws -> Bool {
        guard let installer = MonoSupport.installer(in: runtime) else { return false }
        let prefix = paths.prefix(bottle.name)
        let plan = LaunchPlanner.plan(
            command: ["msiexec", "/i", MonoSupport.windowsPath(installer), "/qn"],
            bottle: bottle, runtime: runtime, paths: paths, logPrefix: "dotnet")
        let result = try runner.run(plan, timeout: 180, onTimeout: {
            runner.wineserver(["-k"], runtime: runtime, prefix: prefix)
        })
        runner.wineserver(["--wait"], runtime: runtime, prefix: prefix)
        return result.exitCode == 0 && !result.timedOut && MonoSupport.isInstalled(inPrefix: prefix)
    }

    /// Whether the bottle has .NET support (Wine Mono).
    public func hasDotNet(name: String) -> Bool {
        MonoSupport.isInstalled(inPrefix: paths.prefix(name))
    }

    /// Adds .NET to an existing bottle.
    @discardableResult
    public func addDotNet(name: String) throws -> Bool {
        let bottle = try bottles.load(name)
        var plain = bottle
        plain.graphics = .wined3d
        return try installDotNet(bottle: plain, runtime: try runtime(for: bottle))
    }

    /// Stops all processes of the bottle.
    public func kill(name: String) throws {
        let bottle = try bottles.load(name)
        runner.wineserver(["-k"], runtime: try runtime(for: bottle), prefix: paths.prefix(name))
    }

    /// Deletes the bottle with all its contents (including games and saves installed into it).
    public func delete(name: String) throws {
        try BottleName.validate(name)
        guard bottles.exists(name) else { throw KettikError.bottleNotFound(name) }
        try? kill(name: name)
        try FileManager.default.removeItem(at: paths.bottleDirectory(name))
    }

    /// Prepares a game launch: checks the bottle and Wine build, computes the plan.
    /// The plan is known before start, so the UI can show the right log immediately.
    public func prepare(profile: GameProfile, now: Date = Date()) throws -> PreparedLaunch {
        let bottle = try bottles.load(profile.bottle)
        let runtime = try runtime(for: bottle)
        if bottle.graphics == .dxvk {
            // DXVK doesn't create the cache directory itself and simply doesn't save shaders without it.
            try FileManager.default.createDirectory(at: paths.shaderCache(profile.id), withIntermediateDirectories: true)
        }
        return PreparedLaunch(
            plan: LaunchPlanner.plan(profile: profile, bottle: bottle, runtime: runtime, paths: paths, now: now),
            runtime: runtime, prefix: paths.prefix(bottle.name))
    }

    /// Runs a prepared launch and waits for the program to finish.
    public func run(_ launch: PreparedLaunch, timeout: TimeInterval? = nil,
                    onStart: ((Process) -> Void)? = nil) throws -> RunResult {
        let plan = settleSyncMode(launch.plan, runtime: launch.runtime, prefix: launch.prefix)
        return try runner.run(plan, timeout: timeout, onStart: onStart, onTimeout: {
            runner.wineserver(["-k"], runtime: launch.runtime, prefix: launch.prefix)
        })
    }

    /// File recording the sync mode of the last launch in the bottle.
    func syncModeFile(prefix: URL) -> URL {
        prefix.deletingLastPathComponent().appendingPathComponent("sync-mode")
    }

    /// Sync mode of the last launch in the bottle, or `nil` if nothing has run in it yet.
    public func lastSyncMode(bottle name: String) -> SyncMode? {
        (try? String(contentsOf: syncModeFile(prefix: paths.prefix(name)), encoding: .utf8))
            .flatMap(SyncMode.init(description:))
    }

    /// Brings the launch's sync mode in line with what is already running in the bottle.
    ///
    /// If the previous launch used another mode, wait for its Wine server to exit (usually a couple of seconds).
    /// If the server is busy with another program, launch in its mode: otherwise Wine won't start at all.
    func settleSyncMode(_ plan: LaunchPlan, runtime: Runtime, prefix: URL) -> LaunchPlan {
        let requested = SyncMode(environment: plan.environment, support: runtime.syncSupport)
        let file = syncModeFile(prefix: prefix)
        let recorded = (try? String(contentsOf: file, encoding: .utf8)).flatMap(SyncMode.init(description:))
        func record(_ mode: SyncMode) { try? mode.description.write(to: file, atomically: true, encoding: .utf8) }

        guard let recorded, recorded != requested else {
            record(requested)
            return plan
        }
        if runner.wineserverExits(runtime: runtime, prefix: prefix, within: syncSettleTimeout) {
            record(requested)
            return plan
        }
        var adjusted = plan
        recorded.apply(to: &adjusted.environment)
        adjusted.preamble = "Kettik: a program is already running in this bottle in “\(recorded.displayName)” mode, "
            + "so this launch uses the same mode instead of “\(requested.displayName)”. "
            + "To change the mode, close the bottle's other programs."
        return adjusted
    }

    /// Launches a game from its profile and waits for it to finish.
    public func run(profile: GameProfile, timeout: TimeInterval? = nil,
                    onStart: ((Process) -> Void)? = nil) throws -> RunResult {
        try run(try prepare(profile: profile), timeout: timeout, onStart: onStart)
    }

    /// Runs an arbitrary command in a bottle without a profile.
    /// - Parameter overrides: DLL overrides for this launch only, e.g. `["mscoree": ""]`,
    ///   so an installer doesn't use .NET.
    public func exec(bottle name: String, command: [String], timeout: TimeInterval? = nil,
                     overrides: [String: String] = [:]) throws -> RunResult {
        let bottle = try bottles.load(name)
        let runtime = try runtime(for: bottle)
        let prefix = paths.prefix(bottle.name)
        let plan = settleSyncMode(
            LaunchPlanner.plan(command: command, bottle: bottle, runtime: runtime, paths: paths,
                               extraOverrides: overrides),
            runtime: runtime, prefix: prefix)
        return try runner.run(plan, timeout: timeout, onTimeout: {
            runner.wineserver(["-k"], runtime: runtime, prefix: prefix)
        })
    }
}

public extension BottleManager {
    /// Enables ESync once in profiles created before it was turned on automatically.
    ///
    /// Only touches profiles with neither ESync nor MSync whose bottle's Wine build supports ESync.
    /// A marker is set after the first call, so ESync that the user turns off later stays off.
    /// - Returns: names of the changed profiles.
    @discardableResult
    func enableESyncInExistingProfiles() -> [String] {
        let marker = paths.home.appendingPathComponent("migrations/esync-default")
        let fm = FileManager.default
        guard !fm.fileExists(atPath: marker.path) else { return [] }
        var changed: [String] = []
        for var profile in profiles.list() where !profile.esync && !profile.msync {
            guard let bottle = try? bottles.load(profile.bottle),
                  let runtime = locator.runtime(id: bottle.runtimeID), runtime.syncSupport.esync
            else { continue }
            profile.esync = true
            if (try? profiles.save(profile)) != nil { changed.append(profile.name) }
        }
        try? fm.createDirectory(at: marker.deletingLastPathComponent(), withIntermediateDirectories: true)
        try? Data().write(to: marker)
        return changed
    }
}
