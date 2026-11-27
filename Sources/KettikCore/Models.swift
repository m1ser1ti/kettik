import Foundation

/// A bottle is a separate Windows environment (Wine prefix) for one or more games.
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

/// Launch settings for one game.
public struct GameProfile: Codable, Equatable, Identifiable, Sendable {
    public var id: UUID
    public var name: String
    /// Name of the bottle the game runs in.
    public var bottle: String
    /// Path to the .exe: a macOS path or a Windows path inside the bottle (`C:\...`).
    public var executable: String
    public var arguments: [String]
    public var workingDirectory: String?
    /// Apple's FPS and load counter (MTL_HUD_ENABLED).
    public var metalHUD: Bool
    public var esync: Bool
    public var msync: Bool
    /// FPS limit. Works with DXVK only.
    public var frameRateLimit: Int?
    /// Compile DXVK shaders in the background (DXVK_ASYNC): less stutter when something new appears on screen,
    /// but a new object may be missing for a split second. Works with DXVK only.
    public var dxvkAsync: Bool
    /// DLL overrides, e.g. `["d3dcompiler_47": "n,b"]`.
    public var dllOverrides: [String: String]
    /// Extra environment variables; they override computed ones.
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

    // Optional fields are decoded with fallbacks so that old profile files
    // still open after new settings are added.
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
            return "Invalid name “\(n)”: only Latin letters, digits, hyphens and underscores are allowed"
        case .bottleExists(let n): return "Bottle “\(n)” already exists"
        case .bottleNotFound(let n): return "Bottle “\(n)” not found"
        case .runtimeNotFound(let r): return "Wine build “\(r)” not found"
        case .unsupportedGraphics(let r, let g):
            return "Build “\(r)” does not support \(g.rawValue) graphics"
        case .dxvkNotFound: return "DXVK not found in the tools directory"
        case .profileNotFound(let p): return "Profile “\(p)” not found"
        case .initFailed(let code, let log):
            return "Could not create the bottle (code \(code)), log: \(log)"
        case .initTimedOut(let log):
            return "Bottle creation did not finish in time, Wine was stopped. Log: \(log)"
        case .runtimePathTooLong(let path, let limit):
            return "The Wine build path is longer than \(limit) characters, which Wine cannot handle: \(path)"
        }
    }
}
