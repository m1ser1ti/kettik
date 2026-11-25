import Foundation

/// Графический интерфейс Windows, через который рисует игра.
public enum GraphicsAPI: String, CaseIterable, Comparable, Sendable {
    case opengl, vulkan, d3d8, d3d9, d3d10, d3d11, d3d12

    public var displayName: String {
        switch self {
        case .opengl: return "OpenGL"
        case .vulkan: return "Vulkan"
        case .d3d8: return "DirectX 8"
        case .d3d9: return "DirectX 9"
        case .d3d10: return "DirectX 10"
        case .d3d11: return "DirectX 11"
        case .d3d12: return "DirectX 12"
        }
    }

    /// Порядок «новизны»: если игра умеет несколько интерфейсов, обычно она выбирает самый новый.
    private var rank: Int { Self.allCases.firstIndex(of: self)! }
    public static func < (lhs: GraphicsAPI, rhs: GraphicsAPI) -> Bool { lhs.rank < rhs.rank }

    /// Какая библиотека Windows выдаёт этот интерфейс.
    static func from(dll: String) -> GraphicsAPI? {
        switch dll.lowercased() {
        case "d3d12.dll": return .d3d12
        case "d3d11.dll": return .d3d11
        case "d3d10.dll", "d3d10_1.dll", "d3d10core.dll": return .d3d10
        case "d3d9.dll": return .d3d9
        case "d3d8.dll": return .d3d8
        case "vulkan-1.dll": return .vulkan
        case "opengl32.dll": return .opengl
        default: return nil
        }
    }

    /// Какую графику бутылки лучше выбрать, по порядку предпочтения.
    /// Пусто — интерфейс в любой бутылке идёт через WineD3D, и выбор бутылки на графику не влияет.
    public var preferredGraphics: [GraphicsBackend] {
        switch self {
        case .d3d12: return [.d3dmetal]
        case .d3d11: return [.d3dmetal, .dxvk]
        case .d3d10: return [.dxvk, .d3dmetal]
        case .d3d9, .d3d8, .opengl, .vulkan: return []
        }
    }
}

/// Чтение таблицы импорта Windows-программы (формат PE): какие DLL она загружает при старте.
/// Читаются только заголовки и таблица импорта, а не весь файл, поэтому это быстро и для файлов в гигабайты.
public enum PEImports {
    public struct Result: Equatable, Sendable {
        public let is64Bit: Bool
        /// Имена DLL в нижнем регистре, включая отложенную загрузку (delay-load).
        public let dlls: [String]
    }

    /// `nil`, если это не Windows-программа или файл повреждён.
    public static func read(_ url: URL) -> Result? {
        guard let handle = try? FileHandle(forReadingFrom: url) else { return nil }
        defer { try? handle.close() }
        return parse { offset, count in
            guard offset >= 0, count > 0, (try? handle.seek(toOffset: UInt64(offset))) != nil else { return nil }
            return try? handle.read(upToCount: count)
        }
    }

    public static func parse(_ data: Data) -> Result? {
        parse { offset, count in
            guard offset >= 0, count > 0, offset < data.count else { return nil }
            return data.subdata(in: offset..<min(data.count, offset + count))
        }
    }

    /// `read(смещение, длина)` возвращает не больше `длина` байт с этого места файла.
    static func parse(read: (Int, Int) -> Data?) -> Result? {
        func bytes(_ offset: Int, _ count: Int) -> [UInt8]? {
            guard let data = read(offset, count), data.count == count else { return nil }
            return [UInt8](data)
        }
        func u16(_ b: [UInt8], _ o: Int) -> Int { Int(b[o]) | Int(b[o + 1]) << 8 }
        func u32(_ b: [UInt8], _ o: Int) -> Int { u16(b, o) | u16(b, o + 2) << 16 }
        func u64(_ b: [UInt8], _ o: Int) -> UInt64 { UInt64(u32(b, o)) | UInt64(u32(b, o + 4)) << 32 }

        guard let dos = bytes(0, 64), dos[0] == 0x4D, dos[1] == 0x5A else { return nil }  // «MZ»
        let peOffset = u32(dos, 0x3C)
        guard peOffset > 0, peOffset < 16 * 1024 * 1024,
              let coff = bytes(peOffset, 24), coff[0] == 0x50, coff[1] == 0x45, coff[2] == 0, coff[3] == 0  // «PE\0\0»
        else { return nil }
        let sectionCount = u16(coff, 6)
        let optionalSize = u16(coff, 20)
        let optionalOffset = peOffset + 24
        guard optionalSize >= 96, sectionCount > 0, sectionCount <= 96,
              let optional = bytes(optionalOffset, optionalSize) else { return nil }

        let is64Bit: Bool
        switch u16(optional, 0) {
        case 0x10B: is64Bit = false
        case 0x20B: is64Bit = true
        default: return nil
        }
        let imageBase = is64Bit ? u64(optional, 24) : UInt64(u32(optional, 28))
        let directoriesOffset = is64Bit ? 112 : 96
        let directoryCount = u32(optional, directoriesOffset - 4)
        func directory(_ index: Int) -> Int? {
            let o = directoriesOffset + index * 8
            guard index < directoryCount, o + 8 <= optional.count else { return nil }
            let rva = u32(optional, o)
            return rva == 0 ? nil : rva
        }

        guard let table = bytes(optionalOffset + optionalSize, sectionCount * 40) else { return nil }
        let sections = (0..<sectionCount).map { i -> (start: Int, size: Int, raw: Int) in
            let o = i * 40
            return (u32(table, o + 12), max(u32(table, o + 8), u32(table, o + 16)), u32(table, o + 20))
        }
        func fileOffset(_ rva: Int) -> Int? {
            sections.first { rva >= $0.start && rva < $0.start + $0.size }.map { $0.raw + rva - $0.start }
        }
        func name(at rva: Int) -> String? {
            guard let offset = fileOffset(rva), let data = read(offset, 260) else { return nil }
            let text = String(decoding: data.prefix { $0 != 0 }, as: UTF8.self)
            return text.isEmpty ? nil : text.lowercased()
        }

        var dlls: [String] = []
        // Обычный импорт: записи по 20 байт, имя DLL по смещению 12, конец — запись из нулей.
        if let start = directory(1).flatMap(fileOffset) {
            for index in 0..<1024 {
                guard let entry = bytes(start + index * 20, 20), entry.contains(where: { $0 != 0 }) else { break }
                if let dll = name(at: u32(entry, 12)) { dlls.append(dll) }
            }
        }
        // Отложенный импорт: записи по 32 байта, имя по смещению 4. В старом формате (бит 0 атрибутов
        // не установлен) там не смещение, а адрес в памяти, из которого нужно вычесть базу образа.
        if let start = directory(13).flatMap(fileOffset) {
            for index in 0..<1024 {
                guard let entry = bytes(start + index * 32, 32), entry.contains(where: { $0 != 0 }) else { break }
                var rva = u32(entry, 4)
                if u32(entry, 0) & 1 == 0, UInt64(rva) > imageBase { rva = Int(UInt64(rva) - imageBase) }
                if let dll = name(at: rva) { dlls.append(dll) }
            }
        }
        var seen = Set<String>()
        return Result(is64Bit: is64Bit, dlls: dlls.filter { seen.insert($0).inserted })
    }
}

/// Что удалось узнать об игре по её файлам, не запуская её.
public struct GameInspection: Equatable, Sendable {
    public var is64Bit: Bool?
    /// Найденные графические интерфейсы, от нового к старому.
    public var apis: [GraphicsAPI]
    /// Движок, если его видно по файлам: Unity или Unreal Engine.
    public var engine: String?
    /// Файлы, в которых нашёлся графический интерфейс (путь относительно папки игры).
    public var evidence: [String]

    public var primaryAPI: GraphicsAPI? { apis.first }

    /// Краткое описание для интерфейса, например «DirectX 11, 64-бит, Unity».
    public var summary: String {
        var parts: [String] = [primaryAPI?.displayName ?? "графика не определена"]
        if let is64Bit { parts.append(is64Bit ? "64-бит" : "32-бит") }
        if let engine { parts.append(engine) }
        return parts.joined(separator: ", ")
    }
}

public enum GameInspector {
    /// Смотрит импорт самой программы, а если графики там нет — библиотек рядом с ней и, для
    /// Unreal Engine, настоящей программы игры в `<Игра>/Binaries/Win64`. Многие игры загружают
    /// DirectX не напрямую, а через движок (UnityPlayer.dll) или запускают из маленькой «обёртки».
    public static func inspect(executable: URL, maxLibraries: Int = 40) -> GameInspection? {
        guard let main = PEImports.read(executable) else { return nil }
        let folder = executable.deletingLastPathComponent()
        var result = GameInspection(is64Bit: main.is64Bit, apis: [], engine: nil, evidence: [])
        var found = Set<GraphicsAPI>()

        func take(_ imports: PEImports.Result, file: URL) {
            let apis = imports.dlls.compactMap(GraphicsAPI.from(dll:))
            guard !apis.isEmpty else { return }
            found.formUnion(apis)
            result.evidence.append(relativePath(file, to: folder))
        }
        take(main, file: executable)

        let fm = FileManager.default
        let siblings = ((try? fm.contentsOfDirectory(at: folder, includingPropertiesForKeys: nil)) ?? [])
            .sorted { $0.lastPathComponent.lowercased() < $1.lastPathComponent.lowercased() }
        if main.dlls.contains("unityplayer.dll")
            || siblings.contains(where: { $0.lastPathComponent.lowercased() == "unityplayer.dll" }) {
            result.engine = "Unity"
        }

        if found.isEmpty {
            // Unreal Engine: рядом с «обёрткой» лежит папка Engine, а игра — в <Игра>/Binaries/Win64.
            let unrealBinaries = siblings.filter { url in
                (try? url.resourceValues(forKeys: [.isDirectoryKey]).isDirectory) == true
                    && url.lastPathComponent != "Engine"
                    && fm.fileExists(atPath: url.appendingPathComponent("Binaries/Win64").path)
            }
            if !unrealBinaries.isEmpty, siblings.contains(where: { $0.lastPathComponent == "Engine" }) {
                result.engine = "Unreal Engine"
            }
            for directory in unrealBinaries {
                let win64 = directory.appendingPathComponent("Binaries/Win64")
                let programs = ((try? fm.contentsOfDirectory(at: win64, includingPropertiesForKeys: nil)) ?? [])
                    .filter { $0.pathExtension.lowercased() == "exe" }.prefix(4)
                for program in programs {
                    if let imports = PEImports.read(program) { take(imports, file: program) }
                }
            }
        }
        if found.isEmpty {
            let libraries = siblings.filter { $0.pathExtension.lowercased() == "dll" }.prefix(maxLibraries)
            for library in libraries {
                if let imports = PEImports.read(library) { take(imports, file: library) }
            }
        }
        result.apis = found.sorted(by: >)
        return result
    }

    static func relativePath(_ file: URL, to folder: URL) -> String {
        let base = folder.standardizedFileURL.path + "/"
        let path = file.standardizedFileURL.path
        return path.hasPrefix(base) ? String(path.dropFirst(base.count)) : file.lastPathComponent
    }

    /// Какую из бутылок лучше выбрать для игры: первую по предпочтению графики.
    /// `nil` — подходящей нет или выбор на графику не влияет.
    public static func recommendedBottle(for inspection: GameInspection, among bottles: [Bottle]) -> Bottle? {
        guard let api = inspection.primaryAPI else { return nil }
        for graphics in api.preferredGraphics {
            // Среди равных предпочтительна бутылка main: её Kettik создаёт для игр по умолчанию.
            let candidates = bottles.filter { $0.graphics == graphics }
            if let best = candidates.first(where: { $0.name == "main" }) ?? candidates.first { return best }
        }
        return nil
    }
}
