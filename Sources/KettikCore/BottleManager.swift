import Foundation

/// Копирует DLL из пакета DXVK в бутылку. Исходные файлы Wine сохраняются рядом как `*.orig`.
public enum DXVKInstaller {
    static let layout: [(source: String, destination: String)] = [
        ("x64", "drive_c/windows/system32"),
        ("x32", "drive_c/windows/syswow64"),
    ]
    static let dlls = ["d3d11.dll", "d3d10core.dll"]

    /// Возвращает список установленных файлов.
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

/// Поддержка .NET в бутылке через Wine Mono, который лежит внутри сборки Wine.
///
/// Сам Mono используется прямо из `share/wine/mono`, но без пакета поддержки в бутылке нет
/// ни каталога `Microsoft.NET`, ни ключей реестра, и установщики на .NET (например, EA app) падают.
public enum MonoSupport {
    /// Пакет `winemono-support.msi` самой новой версии Mono в сборке или `nil`, если Mono в ней нет.
    public static func installer(in runtime: Runtime) -> URL? {
        let monoRoot = runtime.root.appendingPathComponent("share/wine/mono")
        let versions = (try? FileManager.default.contentsOfDirectory(atPath: monoRoot.path)) ?? []
        return versions
            .filter { $0.hasPrefix("wine-mono-") }
            .sorted { $0.compare($1, options: .numeric) == .orderedDescending }
            .map { monoRoot.appendingPathComponent($0).appendingPathComponent("support/winemono-support.msi") }
            .first { FileManager.default.fileExists(atPath: $0.path) }
    }

    /// Путь macOS в виде, понятном Windows-программам: Wine показывает корень диска как `Z:`.
    public static func windowsPath(_ url: URL) -> String {
        "Z:" + url.path.replacingOccurrences(of: "/", with: "\\")
    }

    /// Установлен ли пакет поддержки в бутылку.
    public static func isInstalled(inPrefix prefix: URL) -> Bool {
        FileManager.default.fileExists(
            atPath: prefix.appendingPathComponent("drive_c/windows/Microsoft.NET").path)
    }
}

/// Запуск, для которого уже найдены бутылка и сборка Wine и вычислен план.
public struct PreparedLaunch: Equatable, Sendable {
    public let plan: LaunchPlan
    public let runtime: Runtime
    public let prefix: URL
}

/// Операции над бутылками: создание, удаление, запуск программ, остановка.
public struct BottleManager: Sendable {
    public let paths: AppPaths
    public let locator: RuntimeLocator
    public let runner: WineRunner
    /// Сколько секунд ждать инициализацию бутылки (`wineboot --init`).
    public let initTimeout: TimeInterval

    /// Windows-программы не открывают пути длиннее 260 символов. Wine при инициализации читает
    /// свой `share/wine/wine.inf` по полному пути и на более длинном зацикливается.
    public static let maxRuntimePathLength = 240

    public init(paths: AppPaths = AppPaths(), locator: RuntimeLocator = RuntimeLocator(),
                runner: WineRunner = WineRunner(), initTimeout: TimeInterval = 300) {
        self.paths = paths
        self.locator = locator
        self.runner = runner
        self.initTimeout = initTimeout
    }

    public var bottles: BottleStore { BottleStore(paths: paths) }
    public var profiles: ProfileStore { ProfileStore(paths: paths) }

    func runtime(for bottle: Bottle) throws -> Runtime {
        guard let runtime = locator.runtime(id: bottle.runtimeID) else {
            throw KettikError.runtimeNotFound(bottle.runtimeID)
        }
        return runtime
    }

    /// Создаёт бутылку: каталог, Wine prefix (`wineboot --init`), при необходимости DXVK.
    /// - Parameter graphics: `nil` — бэкенд по умолчанию для выбранной сборки.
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

        // mscoree и mshtml отключены на время инициализации, чтобы Wine не показывал окна
        // с предложением скачать Mono и Gecko. Графические переопределения здесь не нужны.
        var initBottle = bottle
        initBottle.graphics = .wined3d
        let plan = LaunchPlanner.plan(
            command: ["wineboot", "--init"], bottle: initBottle, runtime: runtime, paths: paths,
            extraOverrides: ["mscoree": "", "mshtml": ""], logPrefix: "init")
        // При таймауте останавливаем сервер Wine: иначе зависший wineboot остаётся работать,
        // а ожидание `--wait` ниже никогда не закончится.
        let prefix = paths.prefix(name)
        let result = try runner.run(plan, timeout: initTimeout, onTimeout: {
            runner.wineserver(["-k"], runtime: runtime, prefix: prefix)
        })
        // После неудачи недоделанный prefix убираем, а логи оставляем: по ним видно причину,
        // и то же имя можно использовать снова.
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

        // Сбой здесь не отменяет создание: бутылка годится для игр и без .NET.
        // Результат виден по `hasDotNet(name:)`.
        _ = try? installDotNet(bottle: initBottle, runtime: runtime)

        if let dxvk {
            try DXVKInstaller.install(from: dxvk, intoPrefix: paths.prefix(name))
        }
        try bottles.save(bottle)
        return bottle
    }

    /// Каталог остался от неудачного создания: в нём нет ни описания бутылки, ни prefix (только логи).
    func isFailedLeftover(_ name: String) -> Bool {
        let fm = FileManager.default
        return !fm.fileExists(atPath: paths.bottleFile(name).path) && !fm.fileExists(atPath: paths.prefix(name).path)
    }

    /// Ставит в бутылку пакет поддержки Wine Mono из её сборки Wine.
    /// - Returns: `false`, если в сборке нет Mono или установка не удалась.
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

    /// Есть ли в бутылке поддержка .NET (Wine Mono).
    public func hasDotNet(name: String) -> Bool {
        MonoSupport.isInstalled(inPrefix: paths.prefix(name))
    }

    /// Подключает .NET в уже существующей бутылке.
    @discardableResult
    public func addDotNet(name: String) throws -> Bool {
        let bottle = try bottles.load(name)
        var plain = bottle
        plain.graphics = .wined3d
        return try installDotNet(bottle: plain, runtime: try runtime(for: bottle))
    }

    /// Останавливает все процессы бутылки.
    public func kill(name: String) throws {
        let bottle = try bottles.load(name)
        runner.wineserver(["-k"], runtime: try runtime(for: bottle), prefix: paths.prefix(name))
    }

    /// Удаляет бутылку вместе со всем её содержимым (включая установленные в неё игры и сохранения).
    public func delete(name: String) throws {
        try BottleName.validate(name)
        guard bottles.exists(name) else { throw KettikError.bottleNotFound(name) }
        try? kill(name: name)
        try FileManager.default.removeItem(at: paths.bottleDirectory(name))
    }

    /// Готовит запуск игры: проверяет бутылку и сборку Wine, вычисляет план.
    /// План известен до старта, поэтому интерфейс может сразу показывать нужный лог.
    public func prepare(profile: GameProfile, now: Date = Date()) throws -> PreparedLaunch {
        let bottle = try bottles.load(profile.bottle)
        let runtime = try runtime(for: bottle)
        return PreparedLaunch(
            plan: LaunchPlanner.plan(profile: profile, bottle: bottle, runtime: runtime, paths: paths, now: now),
            runtime: runtime, prefix: paths.prefix(bottle.name))
    }

    /// Выполняет подготовленный запуск и ждёт завершения программы.
    public func run(_ launch: PreparedLaunch, timeout: TimeInterval? = nil,
                    onStart: ((Process) -> Void)? = nil) throws -> RunResult {
        try runner.run(launch.plan, timeout: timeout, onStart: onStart, onTimeout: {
            runner.wineserver(["-k"], runtime: launch.runtime, prefix: launch.prefix)
        })
    }

    /// Запускает игру по профилю и ждёт её завершения.
    public func run(profile: GameProfile, timeout: TimeInterval? = nil,
                    onStart: ((Process) -> Void)? = nil) throws -> RunResult {
        try run(try prepare(profile: profile), timeout: timeout, onStart: onStart)
    }

    /// Запускает произвольную команду в бутылке без профиля.
    /// - Parameter overrides: переопределения DLL только на этот запуск, например `["mscoree": ""]`,
    ///   чтобы установщик не использовал .NET.
    public func exec(bottle name: String, command: [String], timeout: TimeInterval? = nil,
                     overrides: [String: String] = [:]) throws -> RunResult {
        let bottle = try bottles.load(name)
        let runtime = try runtime(for: bottle)
        let plan = LaunchPlanner.plan(command: command, bottle: bottle, runtime: runtime, paths: paths,
                                      extraOverrides: overrides)
        let prefix = paths.prefix(bottle.name)
        return try runner.run(plan, timeout: timeout, onTimeout: {
            runner.wineserver(["-k"], runtime: runtime, prefix: prefix)
        })
    }
}
