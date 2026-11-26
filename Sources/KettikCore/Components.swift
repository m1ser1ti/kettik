import CryptoKit
import Foundation

/// Разрядность установщика и библиотек, которые он ставит.
public enum Architecture: String, Sendable, CaseIterable {
    case x86, x64
}

/// Библиотеки Windows от Microsoft, которые ставятся в бутылку официальным установщиком.
///
/// Установщик скачивается только с сайта Microsoft и только по HTTPS. Контрольная сумма берётся
/// из адреса, на который перенаправляет короткая ссылка Microsoft: в нём есть SHA-256 файла.
public struct WindowsComponent: Sendable, Equatable {
    public struct Installer: Sendable, Equatable {
        public let architecture: Architecture
        /// Постоянная ссылка Microsoft на последнюю версию установщика.
        public let url: URL
        public let fileName: String
        public let arguments: [String]

        /// Те же ключи, но в режиме восстановления.
        public var repairArguments: [String] { arguments.map { $0 == "/install" ? "/repair" : $0 } }
    }

    public let id: String
    public let displayName: String
    public let installers: [Installer]
    /// Библиотеки, которые после установки должны загружаться из установленных файлов, а не из Wine.
    public let overrides: [String]
    /// Библиотека, по которой видно, что компонент установлен.
    public let markerDLL: String
    /// Коды выхода, означающие успех: 3010 — «нужна перезагрузка», 1638 — «уже стоит более новая версия».
    public let successCodes: Set<Int32>
    /// Примерный объём скачивания для подсказки в интерфейсе.
    public let downloadSizeMB: Int

    /// Код выхода процесса Wine означает успех. До macOS доходят только младшие 8 бит кода
    /// Windows: 3010 приходит как 194, 1638 — как 102.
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
        // Тот же набор, что переключает winetricks. ucrtbase не трогается: родной ломает Wine.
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
            return "Неизвестный компонент «\(id)». Есть: \(WindowsComponent.all.map(\.id).joined(separator: ", "))"
        case .downloadFailed(let reason): return "Не удалось скачать установщик: \(reason)"
        case .untrustedSource(let url):
            return "Ссылка привела не на сайт Microsoft (\(url)), скачивание отменено"
        case .noChecksum(let url):
            return "В адресе \(url) нет контрольной суммы, проверить файл нельзя, установка отменена"
        case .checksumMismatch(let file):
            return "Контрольная сумма \(file) не совпала с указанной Microsoft, файл удалён"
        case .notWindowsProgram(let file): return "\(file) — не программа Windows, файл удалён"
        case .installerFailed(let name, let code, let log):
            return "Установщик \(name) завершился с кодом \(code). Лог: \(log)"
        case .installerTimedOut(let name, let log):
            return "Установщик \(name) не завершился за отведённое время и остановлен. Лог: \(log)"
        case .notInstalled(let name, let log):
            return "Установщик \(name) отработал, но библиотеки в бутылке не появились. Логи: \(log)"
        }
    }
}

/// Скачивает установщики компонентов в кеш Kettik и проверяет их.
public struct ComponentDownloader: Sendable {
    /// Скачивает `url` во временный файл. Возвращает файл и адрес, с которого он в итоге получен
    /// (после всех перенаправлений).
    public typealias Fetch = @Sendable (URL) throws -> (file: URL, finalURL: URL)

    /// Откуда разрешено получать установщики.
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

    /// Установщик из кеша, если он там есть и его сумма совпадает с записанной при скачивании.
    public func cached(_ installer: WindowsComponent.Installer, component: WindowsComponent) -> URL? {
        let target = cacheFile(for: installer, component: component)
        guard let recorded = try? String(contentsOf: target.appendingPathExtension("sha256"), encoding: .utf8),
              let actual = try? Self.sha256(of: target),
              actual == recorded.trimmingCharacters(in: .whitespacesAndNewlines),
              PEImports.read(target) != nil else { return nil }
        return target
    }

    /// Готовый к запуску установщик: из кеша, если он там есть и цел, иначе скачанный и проверенный.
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
        // Установщики Microsoft — 32-битные программы для обеих разрядностей, поэтому проверяется
        // только то, что это программа Windows.
        guard PEImports.read(downloaded) != nil else {
            throw ComponentError.notWindowsProgram(file: installer.fileName)
        }
        try fm.createDirectory(at: directory, withIntermediateDirectories: true)
        try? fm.removeItem(at: target)
        try fm.moveItem(at: downloaded, to: target)
        try expected.write(to: hashFile, atomically: true, encoding: .utf8)
        return target
    }

    /// Контрольная сумма из адреса Microsoft вида `…/download/pr/<id>/<SHA-256>/VC_redist.x64.exe`.
    /// Адрес должен вести на сайт Microsoft по HTTPS.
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

    /// Скачивание через URLSession. Ответ, отличный от 200, считается ошибкой.
    public static let urlSessionFetch: Fetch = { url in
        let semaphore = DispatchSemaphore(value: 0)
        let outcome = Locked<Result<(URL, URL), Error>?>(nil)
        let task = URLSession.shared.downloadTask(with: url) { temporary, response, error in
            defer { semaphore.signal() }
            func failed(_ reason: String) { outcome.withValue { $0 = .failure(ComponentError.downloadFailed(reason)) } }
            if let error { return failed(error.localizedDescription) }
            guard let temporary, let http = response as? HTTPURLResponse, let finalURL = http.url else {
                return failed("пустой ответ сервера")
            }
            guard http.statusCode == 200 else { return failed("сервер ответил \(http.statusCode)") }
            // Временный файл URLSession удаляет сразу после выхода из обработчика.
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
        case nil: throw ComponentError.downloadFailed("загрузка не завершилась")
        }
    }
}

/// Проверки файлов бутылки.
public enum WinePrefixFiles {
    /// Суффикс резервной копии заглушки Wine, на место которой встала настоящая библиотека.
    public static let stubBackupSuffix = ".wine-stub"

    /// Переименовывает заглушки Wine (`x.dll` → `x.dll.wine-stub`). Настоящие библиотеки не трогает.
    /// - Returns: исходные пути отодвинутых заглушек.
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

    /// Возвращает заглушки, вместо которых установщик ничего не положил.
    static func restoreStubs(_ files: [URL]) {
        let fm = FileManager.default
        for file in files where !fm.fileExists(atPath: file.path) {
            try? fm.moveItem(at: URL(fileURLWithPath: file.path + stubBackupSuffix), to: file)
        }
    }

    /// Бутылка 64-битная: в ней есть каталог для 32-битных библиотек.
    public static func is64Bit(_ prefix: URL) -> Bool {
        FileManager.default.fileExists(atPath: prefix.appendingPathComponent("drive_c/windows/syswow64").path)
    }

    /// Каталог системных библиотек нужной разрядности.
    public static func systemDirectory(_ prefix: URL, _ architecture: Architecture) -> URL {
        let windows = prefix.appendingPathComponent("drive_c/windows")
        if architecture == .x86, is64Bit(prefix) { return windows.appendingPathComponent("syswow64") }
        return windows.appendingPathComponent("system32")
    }

    /// Wine кладёт в системные каталоги заглушки своих библиотек с пометкой в заголовке.
    /// Настоящая библиотека от установщика такой пометки не имеет.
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
    /// Каталог для скачанных установщиков.
    var downloadsDirectory: URL { paths.home.appendingPathComponent("downloads") }

    /// Установщики компонента, которые нужны этой бутылке: в 64-битную ставятся обе разрядности.
    func installers(of component: WindowsComponent, prefix: URL) -> [WindowsComponent.Installer] {
        let is64 = WinePrefixFiles.is64Bit(prefix)
        return component.installers.filter { $0.architecture == .x86 || is64 }
    }

    /// Установлен ли компонент в бутылку (настоящие библиотеки во всех нужных разрядностях).
    func isInstalled(_ component: WindowsComponent, bottle name: String) -> Bool {
        let prefix = paths.prefix(name)
        let needed = installers(of: component, prefix: prefix)
        return !needed.isEmpty && needed.allSatisfy {
            WinePrefixFiles.isNativeLibrary(
                WinePrefixFiles.systemDirectory(prefix, $0.architecture).appendingPathComponent(component.markerDLL))
        }
    }

    /// Скачивает установщики (или берёт из кеша), тихо запускает их в бутылке и переключает
    /// библиотеки компонента на установленные.
    /// - Parameter progress: короткие сообщения о ходе установки.
    func install(_ component: WindowsComponent, bottle name: String, downloader: ComponentDownloader? = nil,
                 progress: ((String) -> Void)? = nil) throws {
        let bottle = try bottles.load(name)
        let runtime = try runtime(for: bottle)
        let prefix = paths.prefix(name)
        let downloader = downloader ?? ComponentDownloader(cache: downloadsDirectory)
        // Установщику графика не нужна: запуск идёт без переопределений DXVK.
        var plain = bottle
        plain.graphics = .wined3d

        func run(_ command: [String], logPrefix: String, timeout: TimeInterval) throws -> (RunResult, URL) {
            let plan = LaunchPlanner.plan(command: command, bottle: plain, runtime: runtime, paths: paths,
                                          logPrefix: logPrefix)
            let result = try runner.run(settleSyncMode(plan, runtime: runtime, prefix: prefix), timeout: timeout,
                                        onTimeout: { runner.wineserver(["-k"], runtime: runtime, prefix: prefix) })
            return (result, plan.logFile)
        }

        // Заглушки Wine помечены версией, которая бывает выше, чем у Microsoft (в Wine 11 у msvcp140 это
        // 14.50 против 14.44), и тогда установщик молча оставляет заглушку. Поэтому на время установки
        // заглушки отодвигаются, а те, вместо которых ничего не встало, возвращаются на место.
        let needed = installers(of: component, prefix: prefix)
        let directories = needed.map { WinePrefixFiles.systemDirectory(prefix, $0.architecture) }
        let movedStubs = try WinePrefixFiles.moveWineStubsAside(component.overrides.map { $0 + ".dll" },
                                                                in: directories)
        defer { WinePrefixFiles.restoreStubs(movedStubs) }

        for installer in needed {
            progress?(downloader.cached(installer, component: component) != nil
                ? "Беру \(installer.fileName) из кеша…" : "Скачиваю \(installer.fileName) с сайта Microsoft…")
            let file = try downloader.file(for: installer, component: component)
            let marker = WinePrefixFiles.systemDirectory(prefix, installer.architecture)
                .appendingPathComponent(component.markerDLL)
            // Если пакет уже числится установленным (например, после прерванной попытки), `/install`
            // ничего не делает. Тогда запускается восстановление: оно раскладывает файлы заново.
            for (mode, arguments) in [("install", installer.arguments), ("repair", installer.repairArguments)] {
                if mode == "repair" && WinePrefixFiles.isNativeLibrary(marker) { break }
                progress?(mode == "install"
                    ? "Устанавливаю \(installer.fileName) в бутылку «\(name)»…"
                    : "Восстанавливаю файлы \(installer.fileName) в бутылке «\(name)»…")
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

        progress?("Переключаю библиотеки на установленные…")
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

    /// Файл реестра: библиотеки сначала берутся установленные (native), а при их отсутствии — из Wine.
    static func overridesRegistry(_ dlls: [String]) -> String {
        var lines = ["REGEDIT4", "", "[HKEY_CURRENT_USER\\Software\\Wine\\DllOverrides]"]
        lines += dlls.map { "\"\($0)\"=\"native,builtin\"" }
        return lines.joined(separator: "\r\n") + "\r\n"
    }
}
