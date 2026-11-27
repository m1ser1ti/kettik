import Foundation

/// Full description of one launch: what to run, with which environment and where to write the log.
public struct LaunchPlan: Equatable, Sendable {
    public var executable: URL
    public var arguments: [String]
    public var environment: [String: String]
    public var workingDirectory: URL?
    public var logFile: URL
    /// Launcher note written as the first line of the log (for example, that settings were adjusted).
    public var preamble: String?

    public init(executable: URL, arguments: [String], environment: [String: String],
                workingDirectory: URL? = nil, logFile: URL, preamble: String? = nil) {
        self.executable = executable
        self.arguments = arguments
        self.environment = environment
        self.workingDirectory = workingDirectory
        self.logFile = logFile
        self.preamble = preamble
    }
}

/// Builds the launch environment and arguments. Does not touch the disk or start processes.
public enum LaunchPlanner {
    /// Parent-process variables passed through to Wine. Everything else is dropped
    /// so the launch does not depend on where the launcher was started from.
    public static let passthroughKeys = ["PATH", "HOME", "USER", "LANG", "LC_ALL", "TMPDIR"]

    public static let defaultWineDebug = "fixme-all"

    /// DLL overrides required by the graphics backend.
    public static func graphicsOverrides(_ graphics: GraphicsBackend) -> [String: String] {
        switch graphics {
        case .dxvk: return ["d3d11": "n,b", "d3d10core": "n,b"]
        case .d3dmetal, .wined3d: return [:]
        }
    }

    /// Turns a dictionary into a `WINEDLLOVERRIDES` value, e.g. `d3d10core=n,b;d3d11=n,b`.
    public static func dllOverridesString(_ overrides: [String: String]) -> String {
        overrides.keys.sorted().map { "\($0)=\(overrides[$0]!)" }.joined(separator: ";")
    }

    public static func environment(
        bottle: Bottle, runtime: Runtime, paths: AppPaths, profile: GameProfile? = nil,
        extraOverrides: [String: String] = [:], base: [String: String] = ProcessInfo.processInfo.environment
    ) -> [String: String] {
        var env: [String: String] = [:]
        for key in passthroughKeys {
            if let value = base[key] { env[key] = value }
        }
        env["WINEPREFIX"] = paths.prefix(bottle.name).path
        env["WINESERVER"] = runtime.wineserver.path
        env["WINEDEBUG"] = profile?.wineDebug ?? defaultWineDebug

        var overrides = graphicsOverrides(bottle.graphics)
        overrides.merge(extraOverrides) { _, new in new }
        if let profile {
            overrides.merge(profile.dllOverrides) { _, new in new }
            if profile.esync { env["WINEESYNC"] = "1" }
            if profile.msync { env["WINEMSYNC"] = "1" }
            if profile.metalHUD { env["MTL_HUD_ENABLED"] = "1" }
            if bottle.graphics == .dxvk {
                if let limit = profile.frameRateLimit, limit > 0 { env["DXVK_FRAME_RATE"] = String(limit) }
                if profile.dxvkAsync { env["DXVK_ASYNC"] = "1" }
                // Without these paths DXVK writes its shader cache and logs into the game folder.
                env["DXVK_STATE_CACHE_PATH"] = windowsPath(paths.shaderCache(profile.id))
                env["DXVK_LOG_PATH"] = windowsPath(paths.logs(bottle.name))
            }
        }
        if !overrides.isEmpty { env["WINEDLLOVERRIDES"] = dllOverridesString(overrides) }

        if let profile {
            env.merge(profile.environment) { _, new in new }
        }
        return env
    }

    /// A macOS path as a Windows program under Wine sees it: drive Z: is the root of the Mac file system.
    public static func windowsPath(_ url: URL) -> String {
        "Z:" + url.path.replacingOccurrences(of: "/", with: "\\")
    }

    static func logFile(paths: AppPaths, bottle: String, prefix: String, now: Date) -> URL {
        let f = DateFormatter()
        f.locale = Locale(identifier: "en_US_POSIX")
        f.dateFormat = "yyyyMMdd-HHmmss"
        return paths.logs(bottle).appendingPathComponent("\(prefix)-\(f.string(from: now)).log")
    }

    /// Working directory: the explicit one, otherwise the .exe's directory if it is an existing macOS path.
    /// Many games look for their files relative to the current directory.
    static func workingDirectory(executable: String, explicit: String?) -> URL? {
        if let explicit, !explicit.isEmpty { return URL(fileURLWithPath: explicit) }
        guard executable.hasPrefix("/"), FileManager.default.fileExists(atPath: executable) else { return nil }
        return URL(fileURLWithPath: executable).deletingLastPathComponent()
    }

    /// Launch plan for a game profile.
    public static func plan(
        profile: GameProfile, bottle: Bottle, runtime: Runtime, paths: AppPaths,
        base: [String: String] = ProcessInfo.processInfo.environment, now: Date = Date()
    ) -> LaunchPlan {
        LaunchPlan(
            executable: runtime.wineBinary,
            arguments: [profile.executable] + profile.arguments,
            environment: environment(bottle: bottle, runtime: runtime, paths: paths, profile: profile, base: base),
            workingDirectory: workingDirectory(executable: profile.executable, explicit: profile.workingDirectory),
            logFile: logFile(paths: paths, bottle: bottle.name, prefix: "run", now: now))
    }

    /// Launch plan for an arbitrary command in a bottle without a profile (e.g. `wineboot` or `cmd`).
    public static func plan(
        command: [String], bottle: Bottle, runtime: Runtime, paths: AppPaths,
        extraOverrides: [String: String] = [:], logPrefix: String = "exec",
        base: [String: String] = ProcessInfo.processInfo.environment, now: Date = Date()
    ) -> LaunchPlan {
        LaunchPlan(
            executable: runtime.wineBinary,
            arguments: command,
            environment: environment(bottle: bottle, runtime: runtime, paths: paths,
                                     extraOverrides: extraOverrides, base: base),
            workingDirectory: command.first.flatMap { workingDirectory(executable: $0, explicit: nil) },
            logFile: logFile(paths: paths, bottle: bottle.name, prefix: logPrefix, now: now))
    }
}
