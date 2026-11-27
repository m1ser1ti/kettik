import Foundation

/// Where the app keeps its data on disk.
public struct AppPaths: Equatable, Sendable {
    public let home: URL

    public init(home: URL = AppPaths.defaultHome) {
        self.home = home
    }

    /// `$KETTIK_HOME`, otherwise `~/Library/Application Support/Kettik`.
    public static var defaultHome: URL {
        if let custom = ProcessInfo.processInfo.environment["KETTIK_HOME"], !custom.isEmpty {
            return URL(fileURLWithPath: custom)
        }
        return FileManager.default.homeDirectoryForCurrentUser
            .appendingPathComponent("Library/Application Support/Kettik")
    }

    public var bottlesDirectory: URL { home.appendingPathComponent("bottles") }
    public var profilesDirectory: URL { home.appendingPathComponent("profiles") }

    public func bottleDirectory(_ name: String) -> URL { bottlesDirectory.appendingPathComponent(name) }
    public func prefix(_ name: String) -> URL { bottleDirectory(name).appendingPathComponent("prefix") }
    public func logs(_ name: String) -> URL { bottleDirectory(name).appendingPathComponent("logs") }
    public func bottleFile(_ name: String) -> URL { bottleDirectory(name).appendingPathComponent("bottle.json") }
    /// DXVK shader cache for one game. It belongs to the profile, not to the bottle or the game folder:
    /// game files stay untouched, and the cache survives recreating the bottle.
    public var shaderCacheDirectory: URL { home.appendingPathComponent("shader-cache") }
    public func shaderCache(_ profile: UUID) -> URL {
        shaderCacheDirectory.appendingPathComponent(profile.uuidString.lowercased())
    }
}

public enum BottleName {
    /// The name becomes a directory name, so only a safe set of characters is allowed.
    public static func validate(_ name: String) throws {
        let allowed = CharacterSet(charactersIn:
            "abcdefghijklmnopqrstuvwxyzABCDEFGHIJKLMNOPQRSTUVWXYZ0123456789-_")
        guard !name.isEmpty, name.count <= 64,
              name.unicodeScalars.allSatisfy(allowed.contains) else {
            throw KettikError.invalidName(name)
        }
    }
}

enum JSONFiles {
    static let encoder: JSONEncoder = {
        let e = JSONEncoder()
        e.outputFormatting = [.prettyPrinted, .sortedKeys]
        e.dateEncodingStrategy = .iso8601
        return e
    }()

    static let decoder: JSONDecoder = {
        let d = JSONDecoder()
        d.dateDecodingStrategy = .iso8601
        return d
    }()

    static func write<T: Encodable>(_ value: T, to url: URL) throws {
        try FileManager.default.createDirectory(
            at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        try encoder.encode(value).write(to: url, options: .atomic)
    }

    static func read<T: Decodable>(_ type: T.Type, from url: URL) throws -> T {
        try decoder.decode(type, from: Data(contentsOf: url))
    }
}

public struct BottleStore: Sendable {
    public let paths: AppPaths

    public init(paths: AppPaths = AppPaths()) {
        self.paths = paths
    }

    public func exists(_ name: String) -> Bool {
        FileManager.default.fileExists(atPath: paths.bottleDirectory(name).path)
    }

    public func load(_ name: String) throws -> Bottle {
        try BottleName.validate(name)
        guard FileManager.default.fileExists(atPath: paths.bottleFile(name).path) else {
            throw KettikError.bottleNotFound(name)
        }
        return try JSONFiles.read(Bottle.self, from: paths.bottleFile(name))
    }

    public func save(_ bottle: Bottle) throws {
        try BottleName.validate(bottle.name)
        try JSONFiles.write(bottle, to: paths.bottleFile(bottle.name))
    }

    public func list() -> [Bottle] {
        let names = (try? FileManager.default.contentsOfDirectory(atPath: paths.bottlesDirectory.path)) ?? []
        return names.sorted().compactMap { try? load($0) }
    }
}

public struct ProfileStore: Sendable {
    public let paths: AppPaths

    public init(paths: AppPaths = AppPaths()) {
        self.paths = paths
    }

    func file(_ id: UUID) -> URL {
        paths.profilesDirectory.appendingPathComponent("\(id.uuidString).json")
    }

    public func save(_ profile: GameProfile) throws {
        try JSONFiles.write(profile, to: file(profile.id))
    }

    public func list() -> [GameProfile] {
        let files = (try? FileManager.default.contentsOfDirectory(atPath: paths.profilesDirectory.path)) ?? []
        return files.filter { $0.hasSuffix(".json") }
            .compactMap { try? JSONFiles.read(GameProfile.self, from: paths.profilesDirectory.appendingPathComponent($0)) }
            .sorted { $0.name.localizedCaseInsensitiveCompare($1.name) == .orderedAscending }
    }

    /// Finds a profile by identifier or by name (case-insensitive).
    public func find(_ key: String) throws -> GameProfile {
        let all = list()
        if let uuid = UUID(uuidString: key), let byID = all.first(where: { $0.id == uuid }) { return byID }
        if let byName = all.first(where: { $0.name.caseInsensitiveCompare(key) == .orderedSame }) { return byName }
        throw KettikError.profileNotFound(key)
    }

    public func delete(_ id: UUID) throws {
        let url = file(id)
        guard FileManager.default.fileExists(atPath: url.path) else {
            throw KettikError.profileNotFound(id.uuidString)
        }
        try FileManager.default.removeItem(at: url)
    }
}
