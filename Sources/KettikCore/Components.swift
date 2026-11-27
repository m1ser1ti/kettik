import CryptoKit
import Foundation

/// Architecture of an installer and of the libraries it installs.
public enum Architecture: String, Sendable, CaseIterable {
    case x86, x64
}

/// Microsoft Windows libraries installed into a bottle with the official installer.
///
/// The installer is downloaded only from Microsoft and only over HTTPS. The checksum is taken
/// from the address Microsoft's short link redirects to: it contains the file's SHA-256.
public struct WindowsComponent: Sendable, Equatable {
    public struct Installer: Sendable, Equatable {
        public let architecture: Architecture
        /// Microsoft's permanent link to the latest version of the installer.
        public let url: URL
        public let fileName: String
        public let arguments: [String]

        /// The same switches, but in repair mode.
        public var repairArguments: [String] { arguments.map { $0 == "/install" ? "/repair" : $0 } }
    }

    public let id: String
    public let displayName: String
    public let installers: [Installer]
    /// Libraries that must load from the installed files rather than from Wine after installation.
    public let overrides: [String]
    /// Library that shows the component is installed.
    public let markerDLL: String
    /// Exit codes meaning success: 3010 is "restart required", 1638 is "a newer version is already installed".
    public let successCodes: Set<Int32>
    /// Approximate download size for the UI hint.
    public let downloadSizeMB: Int

    /// Whether a Wine process exit code means success. Only the low 8 bits of the Windows code reach
    /// macOS: 3010 arrives as 194, 1638 as 102.
    public func isSuccess(exitCode: Int32) -> Bool {
        successCodes.contains { $0 & 0xFF == exitCode & 0xFF }
    }

    public static let vcrun2022 = WindowsComponent(
        id: "vcrun2022",
        displayName: "Visual C++ 2015–2022",
        installers: [
            Installer(architecture: .x86, url: URL(string: "https://aka.ms/vs/17/release/vc_redist.x86.exe")!,
                      fileName: "VC_redist.x86.exe", arguments: ["/install", "/quiet", "/norestart"]),
            Installer(architecture: .x64, url: URL(string: "https://aka.ms/vs/17/release/vc_redist.x64.exe")!,
                      fileName: "VC_redist.x64.exe", arguments: ["/install", "/quiet", "/norestart"]),
        ],
        // The same set winetricks switches. ucrtbase is left alone: the native one breaks Wine.
        overrides: ["concrt140", "msvcp140", "msvcp140_1", "msvcp140_2", "msvcp140_atomic_wait",
                    "msvcp140_codecvt_ids", "vcamp140", "vccorlib140", "vcomp140", "vcruntime140",
                    "vcruntime140_1"],
        markerDLL: "msvcp140.dll",
        successCodes: [0, 3010, 1638],
        downloadSizeMB: 40)

    public static let all: [WindowsComponent] = [.vcrun2022]

    public static func find(_ id: String) -> WindowsComponent? {
        all.first { $0.id == id.lowercased() }
    }
}

public enum ComponentError: Error, Equatable, LocalizedError {
    case unknown(String)
    case downloadFailed(String)
    case untrustedSource(String)
    case noChecksum(String)
    case checksumMismatch(file: String)
    case notWindowsProgram(file: String)
    case installerFailed(name: String, exitCode: Int32, log: String)
    case installerTimedOut(name: String, log: String)
    case notInstalled(name: String, log: String)

    public var errorDescription: String? {
        switch self {
        case .unknown(let id):
            return "Unknown component “\(id)”. Available: \(WindowsComponent.all.map(\.id).joined(separator: ", "))"
        case .downloadFailed(let reason): return "Could not download the installer: \(reason)"
        case .untrustedSource(let url):
            return "The link did not lead to Microsoft (\(url)), download cancelled"
        case .noChecksum(let url):
            return "The address \(url) has no checksum, so the file can't be verified; installation cancelled"
        case .checksumMismatch(let file):
            return "The checksum of \(file) does not match the one published by Microsoft; the file was deleted"
        case .notWindowsProgram(let file): return "\(file) is not a Windows program; the file was deleted"
        case .installerFailed(let name, let code, let log):
            return "The \(name) installer exited with code \(code). Log: \(log)"
        case .installerTimedOut(let name, let log):
            return "The \(name) installer did not finish in time and was stopped. Log: \(log)"
        case .notInstalled(let name, let log):
            return "The \(name) installer ran, but the libraries did not appear in the bottle. Logs: \(log)"
        }
    }
}

/// Downloads component installers into Kettik's cache and verifies them.
public struct ComponentDownloader: Sendable {
    /// Downloads `url` into a temporary file. Returns the file and the address it was finally fetched from
    /// (after all redirects).
    public typealias Fetch = @Sendable (URL) throws -> (file: URL, finalURL: URL)

    /// Where installers may be downloaded from.
    public static let trustedHosts: Set<String> = ["download.visualstudio.microsoft.com"]

    public let cache: URL
    let fetch: Fetch

    public init(cache: URL, fetch: @escaping Fetch = ComponentDownloader.urlSessionFetch) {
        self.cache = cache
        self.fetch = fetch
    }

    func cacheFile(for installer: WindowsComponent.Installer, component: WindowsComponent) -> URL {
        cache.appendingPathComponent(component.id).appendingPathComponent(installer.fileName)
    }

    /// The installer from the cache, if it is there and its checksum matches the one recorded at download time.
    public func cached(_ installer: WindowsComponent.Installer, component: WindowsComponent) -> URL? {
        let target = cacheFile(for: installer, component: component)
        guard let recorded = try? String(contentsOf: target.appendingPathExtension("sha256"), encoding: .utf8),
              let actual = try? Self.sha256(of: target),
              actual == recorded.trimmingCharacters(in: .whitespacesAndNewlines),
              PEImports.read(target) != nil else { return nil }
        return target
    }

    /// An installer ready to run: from the cache if present and intact, otherwise downloaded and verified.
    public func file(for installer: WindowsComponent.Installer, component: WindowsComponent) throws -> URL {
        if let cached = cached(installer, component: component) { return cached }
        let fm = FileManager.default
        let target = cacheFile(for: installer, component: component)
        let directory = target.deletingLastPathComponent()
        let hashFile = target.appendingPathExtension("sha256")

        let (downloaded, finalURL) = try fetch(installer.url)
        defer { try? fm.removeItem(at: downloaded) }
        let expected = try Self.verifiedChecksum(finalURL)
        guard try Self.sha256(of: downloaded) == expected else {
            throw ComponentError.checksumMismatch(file: installer.fileName)
        }
        // Microsoft's installers are 32-bit programs for both architectures, so we only check
        // that this is a Windows program.
        guard PEImports.read(downloaded) != nil else {
            throw ComponentError.notWindowsProgram(file: installer.fileName)
        }
        try fm.createDirectory(at: directory, withIntermediateDirectories: true)
        try? fm.removeItem(at: target)
        try fm.moveItem(at: downloaded, to: target)
        try expected.write(to: hashFile, atomically: true, encoding: .utf8)
        return target
    }

    /// Checksum from a Microsoft address like `…/download/pr/<id>/<SHA-256>/VC_redist.x64.exe`.
    /// The address must point to Microsoft over HTTPS.
    public static func verifiedChecksum(_ url: URL) throws -> String {
        guard url.scheme == "https", let host = url.host?.lowercased(), trustedHosts.contains(host) else {
            throw ComponentError.untrustedSource(url.absoluteString)
        }
        let hex = CharacterSet(charactersIn: "0123456789abcdefABCDEF")
        guard let hash = url.pathComponents.first(where: {
            $0.count == 64 && $0.unicodeScalars.allSatisfy(hex.contains)
        }) else { throw ComponentError.noChecksum(url.absoluteString) }
        return hash.lowercased()
    }

    public static func sha256(of file: URL) throws -> String {
        let handle = try FileHandle(forReadingFrom: file)
        defer { try? handle.close() }
        var hasher = SHA256()
        while let chunk = try handle.read(upToCount: 1 << 20), !chunk.isEmpty { hasher.update(data: chunk) }
        return hasher.finalize().map { String(format: "%02x", $0) }.joined()
    }

    /// Download through URLSession. Any response other than 200 is an error.
    public static let urlSessionFetch: Fetch = { url in
        let semaphore = DispatchSemaphore(value: 0)
        let outcome = Locked<Result<(URL, URL), Error>?>(nil)
        let task = URLSession.shared.downloadTask(with: url) { temporary, response, error in
            defer { semaphore.signal() }
            func failed(_ reason: String) { outcome.withValue { $0 = .failure(ComponentError.downloadFailed(reason)) } }
            if let error { return failed(error.localizedDescription) }
            guard let temporary, let http = response as? HTTPURLResponse, let finalURL = http.url else {
                return failed("empty server response")
            }
            guard http.statusCode == 200 else { return failed("the server responded with \(http.statusCode)") }
            // URLSession deletes the temporary file as soon as the handler returns.
            let kept = FileManager.default.temporaryDirectory
                .appendingPathComponent("kettik-download-\(UUID().uuidString)")
            do {
                try FileManager.default.moveItem(at: temporary, to: kept)
                outcome.withValue { $0 = .success((kept, finalURL)) }
            } catch {
                failed(error.localizedDescription)
            }
        }
        task.resume()
        semaphore.wait()
        switch outcome.withValue({ $0 }) {
        case .success(let pair): return (file: pair.0, finalURL: pair.1)
        case .failure(let error): throw error
        case nil: throw ComponentError.downloadFailed("the download did not finish")
        }
    }
}

/// Checks of bottle files.
public enum WinePrefixFiles {
    /// Suffix of the backup copy of a Wine stub replaced by a real library.
    public static let stubBackupSuffix = ".wine-stub"

    /// Renames Wine stubs (`x.dll` → `x.dll.wine-stub`). Leaves real libraries alone.
    /// - Returns: original paths of the stubs moved aside.
    static func moveWineStubsAside(_ names: [String], in directories: [URL]) throws -> [URL] {
        let fm = FileManager.default
        var moved: [URL] = []
        for directory in directories {
            for name in names {
                let file = directory.appendingPathComponent(name)
                guard fm.fileExists(atPath: file.path), !isNativeLibrary(file) else { continue }
                let backup = URL(fileURLWithPath: file.path + stubBackupSuffix)
                try? fm.removeItem(at: backup)
                try fm.moveItem(at: file, to: backup)
                moved.append(file)
            }
        }
        return moved
    }

    /// Puts back the stubs that the installer did not replace.
    static func restoreStubs(_ files: [URL]) {
        let fm = FileManager.default
        for file in files where !fm.fileExists(atPath: file.path) {
            try? fm.moveItem(at: URL(fileURLWithPath: file.path + stubBackupSuffix), to: file)
        }
    }

    /// The bottle is 64-bit: it has a directory for 32-bit libraries.
    public static func is64Bit(_ prefix: URL) -> Bool {
        FileManager.default.fileExists(atPath: prefix.appendingPathComponent("drive_c/windows/syswow64").path)
    }

    /// System library directory for the given architecture.
    public static func systemDirectory(_ prefix: URL, _ architecture: Architecture) -> URL {
        let windows = prefix.appendingPathComponent("drive_c/windows")
        if architecture == .x86, is64Bit(prefix) { return windows.appendingPathComponent("syswow64") }
        return windows.appendingPathComponent("system32")
    }

    /// Wine puts stubs of its libraries into system directories, marked in the header.
    /// A real library from an installer has no such mark.
    public static func isNativeLibrary(_ file: URL) -> Bool {
        guard let handle = try? FileHandle(forReadingFrom: file) else { return false }
        defer { try? handle.close() }
        guard let header = try? handle.read(upToCount: 128), header.count >= 64,
              header[0] == 0x4D, header[1] == 0x5A else { return false }
        let text = String(decoding: header, as: UTF8.self)
        return !text.contains("Wine builtin DLL") && !text.contains("Wine placeholder DLL")
    }
}

public extension BottleManager {
    /// Directory for downloaded installers.
    var downloadsDirectory: URL { paths.home.appendingPathComponent("downloads") }

    /// Component installers this bottle needs: a 64-bit bottle gets both architectures.
    func installers(of component: WindowsComponent, prefix: URL) -> [WindowsComponent.Installer] {
        let is64 = WinePrefixFiles.is64Bit(prefix)
        return component.installers.filter { $0.architecture == .x86 || is64 }
    }

    /// Whether the component is installed in the bottle (real libraries for every needed architecture).
    func isInstalled(_ component: WindowsComponent, bottle name: String) -> Bool {
        let prefix = paths.prefix(name)
        let needed = installers(of: component, prefix: prefix)
        return !needed.isEmpty && needed.allSatisfy {
            WinePrefixFiles.isNativeLibrary(
                WinePrefixFiles.systemDirectory(prefix, $0.architecture).appendingPathComponent(component.markerDLL))
        }
    }

    /// Downloads the installers (or takes them from the cache), runs them silently in the bottle and switches
    /// the component's libraries to the installed ones.
    /// - Parameter progress: short progress messages.
    func install(_ component: WindowsComponent, bottle name: String, downloader: ComponentDownloader? = nil,
                 progress: ((String) -> Void)? = nil) throws {
        let bottle = try bottles.load(name)
        let runtime = try runtime(for: bottle)
        let prefix = paths.prefix(name)
        let downloader = downloader ?? ComponentDownloader(cache: downloadsDirectory)
        // The installer doesn't need graphics: it runs without DXVK overrides.
        var plain = bottle
        plain.graphics = .wined3d

        func run(_ command: [String], logPrefix: String, timeout: TimeInterval) throws -> (RunResult, URL) {
            let plan = LaunchPlanner.plan(command: command, bottle: plain, runtime: runtime, paths: paths,
                                          logPrefix: logPrefix)
            let result = try runner.run(settleSyncMode(plan, runtime: runtime, prefix: prefix), timeout: timeout,
                                        onTimeout: { runner.wineserver(["-k"], runtime: runtime, prefix: prefix) })
            return (result, plan.logFile)
        }

        // Wine stubs carry a version that can be higher than Microsoft's (in Wine 11 msvcp140 is
        // 14.50 versus 14.44), and then the installer silently keeps the stub. So during installation
        // the stubs are moved aside, and those not replaced by anything are put back.
        let needed = installers(of: component, prefix: prefix)
        let directories = needed.map { WinePrefixFiles.systemDirectory(prefix, $0.architecture) }
        let movedStubs = try WinePrefixFiles.moveWineStubsAside(component.overrides.map { $0 + ".dll" },
                                                                in: directories)
        defer { WinePrefixFiles.restoreStubs(movedStubs) }

        for installer in needed {
            progress?(downloader.cached(installer, component: component) != nil
                ? "Taking \(installer.fileName) from the cache…" : "Downloading \(installer.fileName) from Microsoft…")
            let file = try downloader.file(for: installer, component: component)
            let marker = WinePrefixFiles.systemDirectory(prefix, installer.architecture)
                .appendingPathComponent(component.markerDLL)
            // If the package is already registered as installed (e.g. after an interrupted attempt), `/install`
            // does nothing. Then repair runs: it lays the files out again.
            for (mode, arguments) in [("install", installer.arguments), ("repair", installer.repairArguments)] {
                if mode == "repair" && WinePrefixFiles.isNativeLibrary(marker) { break }
                progress?(mode == "install"
                    ? "Installing \(installer.fileName) into bottle “\(name)”…"
                    : "Repairing \(installer.fileName) files in bottle “\(name)”…")
                let (result, log) = try run([LaunchPlanner.windowsPath(file)] + arguments,
                                            logPrefix: component.id, timeout: 600)
                guard !result.timedOut else {
                    throw ComponentError.installerTimedOut(name: installer.fileName, log: log.path)
                }
                guard component.isSuccess(exitCode: result.exitCode) else {
                    throw ComponentError.installerFailed(name: installer.fileName, exitCode: result.exitCode,
                                                         log: log.path)
                }
            }
        }

        progress?("Switching libraries to the installed ones…")
        let regFile = paths.bottleDirectory(name).appendingPathComponent("\(component.id)-overrides.reg")
        try Self.overridesRegistry(component.overrides).write(to: regFile, atomically: true, encoding: .utf8)
        defer { try? FileManager.default.removeItem(at: regFile) }
        let (regResult, regLog) = try run(["reg", "import", LaunchPlanner.windowsPath(regFile)],
                                          logPrefix: "\(component.id)-reg", timeout: 120)
        guard regResult.exitCode == 0, !regResult.timedOut else {
            throw ComponentError.installerFailed(name: "reg import", exitCode: regResult.exitCode, log: regLog.path)
        }
        runner.wineserver(["--wait"], runtime: runtime, prefix: prefix)

        guard isInstalled(component, bottle: name) else {
            throw ComponentError.notInstalled(name: component.displayName, log: paths.logs(name).path)
        }
    }

    /// Registry file: installed (native) libraries load first, falling back to Wine's when absent.
    static func overridesRegistry(_ dlls: [String]) -> String {
        var lines = ["REGEDIT4", "", "[HKEY_CURRENT_USER\\Software\\Wine\\DllOverrides]"]
        lines += dlls.map { "\"\($0)\"=\"native,builtin\"" }
        return lines.joined(separator: "\r\n") + "\r\n"
    }
}
