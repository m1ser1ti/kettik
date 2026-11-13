import Foundation

/// Способ, которым DirectX превращается в графику macOS.
public enum GraphicsBackend: String, Codable, CaseIterable, Sendable {
    /// Apple D3DMetal из Game Porting Toolkit: DX11 и DX12 → Metal.
    case d3dmetal
    /// DXVK: DX10/11 → Vulkan → MoltenVK → Metal.
    case dxvk
    /// Встроенный в Wine wined3d. На macOS Direct3D 11 через него не работает.
    case wined3d

    public var displayName: String {
        switch self {
        case .d3dmetal: return "D3DMetal (DX11/DX12)"
        case .dxvk: return "DXVK (DX10/DX11)"
        case .wined3d: return "wined3d (только старые игры)"
        }
    }
}

public enum RuntimeKind: String, Codable, CaseIterable, Sendable {
    case gptk, crossover, staging

    public var displayName: String {
        switch self {
        case .gptk: return "Game Porting Toolkit"
        case .crossover: return "Wine CrossOver"
        case .staging: return "Wine Staging"
        }
    }
}

/// Одна сборка Wine на диске. `root` — каталог, в котором лежат `bin/` и `lib/`.
public struct Runtime: Equatable, Identifiable, Sendable {
    public let kind: RuntimeKind
    public let root: URL

    public init(kind: RuntimeKind, root: URL) {
        self.kind = kind
        self.root = root
    }

    public var id: String { kind.rawValue }

    public var wineBinary: URL {
        let bin = root.appendingPathComponent("bin")
        let wine = bin.appendingPathComponent("wine")
        let wine64 = bin.appendingPathComponent("wine64")
        let fm = FileManager.default
        // В сборке GPTK есть только wine64.
        if kind == .gptk, fm.isExecutableFile(atPath: wine64.path) { return wine64 }
        return fm.isExecutableFile(atPath: wine.path) ? wine : wine64
    }

    public var wineserver: URL {
        root.appendingPathComponent("bin").appendingPathComponent("wineserver")
    }

    public var hasD3DMetal: Bool {
        FileManager.default.fileExists(
            atPath: root.appendingPathComponent("lib/external/D3DMetal.framework").path)
    }

    /// Бэкенды, проверенные тестом `tests/gfx_test.c` для этой сборки. Первый — по умолчанию.
    public var supportedGraphics: [GraphicsBackend] {
        switch kind {
        case .gptk: return hasD3DMetal ? [.d3dmetal] : [.wined3d]
        case .crossover, .staging: return [.dxvk, .wined3d]
        }
    }

    public var defaultGraphics: GraphicsBackend { supportedGraphics[0] }
}

/// Какие ускорители синхронизации потоков встроены в сборку. Определяется по самим файлам Wine:
/// сборка с поддержкой читает переменную `WINEESYNC` или `WINEMSYNC`, и это имя есть в её коде.
public struct SyncSupport: Equatable, Sendable {
    public let esync: Bool
    public let msync: Bool

    public init(esync: Bool, msync: Bool) {
        self.esync = esync
        self.msync = msync
    }

    public static let none = SyncSupport(esync: false, msync: false)
}

private final class SyncSupportCache: @unchecked Sendable {
    static let shared = SyncSupportCache()
    private let lock = NSLock()
    private var known: [String: SyncSupport] = [:]

    func support(for root: URL) -> SyncSupport {
        lock.lock()
        defer { lock.unlock() }
        if let cached = known[root.path] { return cached }
        var esync = false, msync = false
        for relative in ["bin/wineserver", "lib/wine/x86_64-unix/ntdll.so"] {
            guard let data = try? Data(contentsOf: root.appendingPathComponent(relative), options: .mappedIfSafe)
            else { continue }
            if data.range(of: Data("WINEESYNC".utf8)) != nil { esync = true }
            if data.range(of: Data("WINEMSYNC".utf8)) != nil { msync = true }
        }
        let result = SyncSupport(esync: esync, msync: msync)
        known[root.path] = result
        return result
    }
}

public extension Runtime {
    /// Поддержка ESync и MSync этой сборкой. Результат запоминается на время работы программы.
    var syncSupport: SyncSupport { SyncSupportCache.shared.support(for: root) }
}

/// Версии составных частей сборки. Название сборки и строка `wine --version` о них не говорят:
/// Wine в Game Porting Toolkit 3 называет себя «Game Porting Toolkit 1.1».
public extension Runtime {
    /// Версия D3DMetal из описания фреймворка, например «3.0».
    var d3dMetalVersion: String? {
        let framework = root.appendingPathComponent("lib/external/D3DMetal.framework")
        for relative in ["Versions/A/Resources/Info.plist", "Resources/Info.plist"] {
            guard let data = try? Data(contentsOf: framework.appendingPathComponent(relative)),
                  let plist = try? PropertyListSerialization.propertyList(from: data, format: nil) as? [String: Any],
                  let version = plist["CFBundleShortVersionString"] as? String, !version.isEmpty
            else { continue }
            return version
        }
        return nil
    }

    /// Самая новая версия Wine Mono внутри сборки, например «9.0.0».
    var monoVersion: String? {
        let names = (try? FileManager.default.contentsOfDirectory(
            atPath: root.appendingPathComponent("share/wine/mono").path)) ?? []
        return names.filter { $0.hasPrefix("wine-mono-") }
            .map { String($0.dropFirst("wine-mono-".count)) }
            .max { $0.compare($1, options: .numeric) == .orderedAscending }
    }

    /// Версия Wine, например «8.0.1». Запускает `wine --version`, поэтому занимает до секунды.
    func wineVersion(timeout: TimeInterval = 10) -> String? {
        let process = Process()
        let pipe = Pipe()
        process.executableURL = wineBinary
        process.arguments = ["--version"]
        process.environment = ["PATH": "/usr/bin:/bin"]
        process.standardOutput = pipe
        process.standardError = FileHandle.nullDevice
        guard (try? process.run()) != nil else { return nil }
        let killer = DispatchWorkItem { if process.isRunning { process.terminate() } }
        DispatchQueue.global().asyncAfter(deadline: .now() + timeout, execute: killer)
        let data = pipe.fileHandleForReading.readDataToEndOfFile()
        process.waitUntilExit()
        killer.cancel()
        return Self.parseWineVersion(String(decoding: data, as: UTF8.self))
    }

    /// «wine-7.7 (Game Porting Toolkit 1.1)» → «7.7».
    static func parseWineVersion(_ output: String) -> String? {
        guard let line = output.split(whereSeparator: \.isNewline).first(where: { $0.hasPrefix("wine-") }) else { return nil }
        let version = line.dropFirst("wine-".count).prefix { !$0.isWhitespace }
        return version.isEmpty ? nil : String(version)
    }

    /// «Wine 7.7, D3DMetal 3.0, Mono 7.4.1». Части, которых нет в сборке, пропускаются.
    /// - Parameter wine: версия Wine, если её уже узнали через `wineVersion()`.
    func versionSummary(wine: String? = nil) -> String {
        var parts: [String] = []
        if let wine { parts.append("Wine \(wine)") }
        if let d3dMetalVersion { parts.append("D3DMetal \(d3dMetalVersion)") }
        if let monoVersion { parts.append("Mono \(monoVersion)") }
        return parts.joined(separator: ", ")
    }
}

/// Ищет сборки Wine и DXVK в каталогах инструментов. Каталоги просматриваются по порядку:
/// сначала собственный каталог приложения, затем данные Heroic. Раскладка внутри одинаковая.
public struct RuntimeLocator: Sendable {
    public let toolsDirectories: [URL]

    public init(toolsDirectories: [URL] = RuntimeLocator.defaultDirectories) {
        self.toolsDirectories = toolsDirectories
    }

    public init(toolsDirectory: URL) {
        self.init(toolsDirectories: [toolsDirectory])
    }

    /// Собственный каталог сборок: не зависит от того, установлен ли Heroic.
    public static var ownToolsDirectory: URL {
        AppPaths.defaultHome.appendingPathComponent("runtimes")
    }

    public static var heroicToolsDirectory: URL {
        FileManager.default.homeDirectoryForCurrentUser
            .appendingPathComponent("Library/Application Support/heroic/tools")
    }

    public static var defaultDirectories: [URL] { [ownToolsDirectory, heroicToolsDirectory] }

    // Сборка Wine-Staging-macOS-latest-DXMT намеренно не включена: её winemac.so не экспортирует
    // функции, нужные DXMT, и Direct3D-программы в ней падают при создании окна.
    public static let knownRoots: [(RuntimeKind, String)] = [
        (.gptk, "game-porting-toolkit/Game-Porting-Toolkit-latest/Contents/Resources/wine"),
        (.crossover, "wine/Wine-Crossover-latest/Contents/Resources/wine"),
        (.staging, "wine/Wine-Staging-macOS-latest/Contents/Resources/wine"),
    ]

    static func runtime(_ kind: RuntimeKind, relative: String, in directory: URL) -> Runtime? {
        let runtime = Runtime(kind: kind, root: directory.appendingPathComponent(relative))
        let fm = FileManager.default
        guard fm.isExecutableFile(atPath: runtime.wineBinary.path),
              fm.isExecutableFile(atPath: runtime.wineserver.path) else { return nil }
        return runtime
    }

    /// Найденные сборки, по одной каждого вида: берётся первая по порядку каталогов.
    public func discover() -> [Runtime] {
        Self.knownRoots.compactMap { kind, relative in
            toolsDirectories.lazy.compactMap { Self.runtime(kind, relative: relative, in: $0) }.first
        }
    }

    public func runtime(id: String) -> Runtime? {
        discover().first { $0.id == id }
    }

    static func dxvkDirectory(in directory: URL) -> URL? {
        let base = directory.appendingPathComponent("dxvk-macOS")
        let fm = FileManager.default
        guard let entries = try? fm.contentsOfDirectory(atPath: base.path) else { return nil }
        return entries.sorted().reversed()
            .map { base.appendingPathComponent($0) }
            .first { fm.fileExists(atPath: $0.appendingPathComponent("x64/d3d11.dll").path) }
    }

    /// Каталог DXVK с подкаталогами `x64/` и `x32/`.
    public func dxvkDirectory() -> URL? {
        toolsDirectories.lazy.compactMap { Self.dxvkDirectory(in: $0) }.first
    }
}

/// Копирует сборки Wine и DXVK в собственный каталог приложения, чтобы запуск игр
/// не зависел от данных Heroic.
public enum RuntimeImporter {
    public struct Item: Equatable, Sendable {
        public let name: String
        /// `false`, если в каталоге назначения это уже было и копирование пропущено.
        public let copied: Bool
    }

    /// Каталог сборки целиком: первые два компонента относительного пути,
    /// например `wine/Wine-Crossover-latest`.
    static func bundlePath(_ relative: String) -> String {
        relative.split(separator: "/").prefix(2).joined(separator: "/")
    }

    @discardableResult
    public static func importAll(from source: URL, to destination: URL) throws -> [Item] {
        let fm = FileManager.default
        var relatives: [String] = []
        for (kind, relative) in RuntimeLocator.knownRoots
        where RuntimeLocator.runtime(kind, relative: relative, in: source) != nil {
            relatives.append(bundlePath(relative))
        }
        if let dxvk = RuntimeLocator.dxvkDirectory(in: source) {
            relatives.append("dxvk-macOS/\(dxvk.lastPathComponent)")
        }

        var items: [Item] = []
        for relative in relatives {
            let target = destination.appendingPathComponent(relative)
            if fm.fileExists(atPath: target.path) {
                items.append(Item(name: relative, copied: false))
                continue
            }
            try fm.createDirectory(at: target.deletingLastPathComponent(), withIntermediateDirectories: true)
            // Копируем во временное имя и переименовываем, чтобы прерванное копирование
            // не оставило наполовину готовую сборку, которую локатор примет за рабочую.
            let partial = target.deletingLastPathComponent()
                .appendingPathComponent(".partial-\(target.lastPathComponent)")
            try? fm.removeItem(at: partial)
            try fm.copyItem(at: source.appendingPathComponent(relative).resolvingSymlinksInPath(), to: partial)
            try fm.moveItem(at: partial, to: target)
            items.append(Item(name: relative, copied: true))
        }
        return items
    }
}
