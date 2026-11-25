import Foundation

/// Полное описание одного запуска: что выполнить, с каким окружением и куда писать лог.
public struct LaunchPlan: Equatable, Sendable {
    public var executable: URL
    public var arguments: [String]
    public var environment: [String: String]
    public var workingDirectory: URL?
    public var logFile: URL
    /// Примечание лаунчера, которое пишется первой строкой лога (например, что настройки изменены).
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

/// Собирает окружение и аргументы запуска. Не трогает диск и не запускает процессы.
public enum LaunchPlanner {
    /// Переменные родительского процесса, которые передаются в Wine. Остальные отбрасываются,
    /// чтобы запуск не зависел от того, откуда стартовал лаунчер.
    public static let passthroughKeys = ["PATH", "HOME", "USER", "LANG", "LC_ALL", "TMPDIR"]

    public static let defaultWineDebug = "fixme-all"

    /// Переопределения DLL, которые требует графический бэкенд.
    public static func graphicsOverrides(_ graphics: GraphicsBackend) -> [String: String] {
        switch graphics {
        case .dxvk: return ["d3d11": "n,b", "d3d10core": "n,b"]
        case .d3dmetal, .wined3d: return [:]
        }
    }

    /// Превращает словарь в значение `WINEDLLOVERRIDES`, например `d3d10core=n,b;d3d11=n,b`.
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
                // Без этих путей DXVK пишет кеш шейдеров и свои логи в папку игры.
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

    /// Путь macOS так, как его видит Windows-программа под Wine: диск Z: — корень файловой системы Mac.
    public static func windowsPath(_ url: URL) -> String {
        "Z:" + url.path.replacingOccurrences(of: "/", with: "\\")
    }

    static func logFile(paths: AppPaths, bottle: String, prefix: String, now: Date) -> URL {
        let f = DateFormatter()
        f.locale = Locale(identifier: "en_US_POSIX")
        f.dateFormat = "yyyyMMdd-HHmmss"
        return paths.logs(bottle).appendingPathComponent("\(prefix)-\(f.string(from: now)).log")
    }

    /// Рабочий каталог: заданный явно, иначе каталог .exe, если это существующий путь macOS.
    /// Многие игры ищут свои файлы относительно текущего каталога.
    static func workingDirectory(executable: String, explicit: String?) -> URL? {
        if let explicit, !explicit.isEmpty { return URL(fileURLWithPath: explicit) }
        guard executable.hasPrefix("/"), FileManager.default.fileExists(atPath: executable) else { return nil }
        return URL(fileURLWithPath: executable).deletingLastPathComponent()
    }

    /// План запуска игры по профилю.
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

    /// План запуска произвольной команды в бутылке без профиля (например, `wineboot` или `cmd`).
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
