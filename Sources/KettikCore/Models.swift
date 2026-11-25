import Foundation

/// Бутылка — отдельное Windows-окружение (Wine prefix) под одну или несколько игр.
public struct Bottle: Codable, Equatable, Identifiable, Sendable {
    public var name: String
    public var runtimeID: String
    public var graphics: GraphicsBackend
    public var createdAt: Date

    public init(name: String, runtimeID: String, graphics: GraphicsBackend, createdAt: Date = Date()) {
        self.name = name
        self.runtimeID = runtimeID
        self.graphics = graphics
        self.createdAt = createdAt
    }

    public var id: String { name }
}

/// Настройки запуска одной игры.
public struct GameProfile: Codable, Equatable, Identifiable, Sendable {
    public var id: UUID
    public var name: String
    /// Имя бутылки, в которой запускается игра.
    public var bottle: String
    /// Путь к .exe: путь macOS или Windows-путь внутри бутылки (`C:\...`).
    public var executable: String
    public var arguments: [String]
    public var workingDirectory: String?
    /// Счётчик FPS и нагрузки от Apple (MTL_HUD_ENABLED).
    public var metalHUD: Bool
    public var esync: Bool
    public var msync: Bool
    /// Ограничение FPS. Работает только с DXVK.
    public var frameRateLimit: Int?
    /// Компилировать шейдеры DXVK в фоне (DXVK_ASYNC): меньше рывков, когда в кадре появляется новое,
    /// зато новый объект может на долю секунды не нарисоваться. Работает только с DXVK.
    public var dxvkAsync: Bool
    /// Переопределения DLL, например `["d3dcompiler_47": "n,b"]`.
    public var dllOverrides: [String: String]
    /// Дополнительные переменные окружения; перекрывают вычисленные.
    public var environment: [String: String]
    public var wineDebug: String?

    public init(
        id: UUID = UUID(), name: String, bottle: String, executable: String,
        arguments: [String] = [], workingDirectory: String? = nil,
        metalHUD: Bool = false, esync: Bool = false, msync: Bool = false,
        frameRateLimit: Int? = nil, dxvkAsync: Bool = true, dllOverrides: [String: String] = [:],
        environment: [String: String] = [:], wineDebug: String? = nil
    ) {
        self.id = id
        self.name = name
        self.bottle = bottle
        self.executable = executable
        self.arguments = arguments
        self.workingDirectory = workingDirectory
        self.metalHUD = metalHUD
        self.esync = esync
        self.msync = msync
        self.frameRateLimit = frameRateLimit
        self.dxvkAsync = dxvkAsync
        self.dllOverrides = dllOverrides
        self.environment = environment
        self.wineDebug = wineDebug
    }

    // Необязательные поля читаются с запасными значениями, чтобы старые файлы профилей
    // открывались после добавления новых настроек.
    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        id = try c.decodeIfPresent(UUID.self, forKey: .id) ?? UUID()
        name = try c.decode(String.self, forKey: .name)
        bottle = try c.decode(String.self, forKey: .bottle)
        executable = try c.decode(String.self, forKey: .executable)
        arguments = try c.decodeIfPresent([String].self, forKey: .arguments) ?? []
        workingDirectory = try c.decodeIfPresent(String.self, forKey: .workingDirectory)
        metalHUD = try c.decodeIfPresent(Bool.self, forKey: .metalHUD) ?? false
        esync = try c.decodeIfPresent(Bool.self, forKey: .esync) ?? false
        msync = try c.decodeIfPresent(Bool.self, forKey: .msync) ?? false
        frameRateLimit = try c.decodeIfPresent(Int.self, forKey: .frameRateLimit)
        dxvkAsync = try c.decodeIfPresent(Bool.self, forKey: .dxvkAsync) ?? true
        dllOverrides = try c.decodeIfPresent([String: String].self, forKey: .dllOverrides) ?? [:]
        environment = try c.decodeIfPresent([String: String].self, forKey: .environment) ?? [:]
        wineDebug = try c.decodeIfPresent(String.self, forKey: .wineDebug)
    }
}

public enum KettikError: Error, Equatable, LocalizedError {
    case invalidName(String)
    case bottleExists(String)
    case bottleNotFound(String)
    case runtimeNotFound(String)
    case unsupportedGraphics(runtime: String, graphics: GraphicsBackend)
    case dxvkNotFound
    case profileNotFound(String)
    case initFailed(exitCode: Int32, log: String)
    case initTimedOut(log: String)
    case runtimePathTooLong(path: String, limit: Int)

    public var errorDescription: String? {
        switch self {
        case .invalidName(let n):
            return "Недопустимое имя «\(n)»: разрешены латинские буквы, цифры, дефис и подчёркивание"
        case .bottleExists(let n): return "Бутылка «\(n)» уже существует"
        case .bottleNotFound(let n): return "Бутылка «\(n)» не найдена"
        case .runtimeNotFound(let r): return "Сборка Wine «\(r)» не найдена"
        case .unsupportedGraphics(let r, let g):
            return "Сборка «\(r)» не поддерживает графику \(g.rawValue)"
        case .dxvkNotFound: return "DXVK не найден в каталоге инструментов"
        case .profileNotFound(let p): return "Профиль «\(p)» не найден"
        case .initFailed(let code, let log):
            return "Не удалось создать бутылку (код \(code)), лог: \(log)"
        case .initTimedOut(let log):
            return "Создание бутылки не завершилось за отведённое время, Wine остановлен. Лог: \(log)"
        case .runtimePathTooLong(let path, let limit):
            return "Путь к сборке Wine длиннее \(limit) символов, Wine с таким не работает: \(path)"
        }
    }
}
