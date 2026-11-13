import Foundation

/// Результат проверки бутылки зондом `api_probe.exe` (исходник: `tests/api_probe.c`).
///
/// Зонд — маленькая Windows-программа. Она проверяет то, на чём ломаются установщики лаунчеров:
/// .NET, функцию `TreeSetNamedSecurityInfoW` и полный цикл Windows-службы.
public struct ProbeReport: Equatable, Sendable {
    public enum Status: String, Sendable { case pass = "PASS", fail = "FAIL", info = "INFO" }

    public struct Line: Equatable, Sendable {
        public let status: Status
        public let text: String
    }

    public let lines: [Line]
    /// Зонд дошёл до конца и напечатал итог.
    public let completed: Bool
    /// Версия Wine, которую сообщил зонд, например «11.17».
    public let wineVersion: String?

    public var failures: [Line] { lines.filter { $0.status == .fail } }
    public var passed: Bool { completed && failures.isEmpty }

    /// Что эти результаты значат для пользователя.
    public var advice: [String] {
        guard completed else {
            return ["Зонд не дал результата: Windows-программы в этой бутылке не запускаются. Посмотри лог запуска."]
        }
        var result: [String] = []
        for line in failures {
            if line.text.hasPrefix(".NET") {
                result.append("В бутылке нет .NET: установщики на .NET (например, EA app) упадут. "
                              + "Исправляется командой «kettik bottle dotnet <имя>».")
            } else if line.text.hasPrefix("TreeSetNamedSecurityInfoW") {
                result.append("В этой версии Wine нет функции TreeSetNamedSecurityInfoW (она появилась в Wine 10). "
                              + "Установщик Epic Online Services упадёт, и Epic Games Launcher не запустится.")
            } else if line.text.hasPrefix("Служба") {
                result.append("Windows-службы в этой бутылке не работают: лаунчеры с фоновыми службами не установятся.")
            }
        }
        if let major = wineVersion.flatMap({ Int($0.prefix { $0.isNumber }) }), major >= 11 {
            result.append("В Wine 11 зависают шаги установщиков, написанные на .NET (проверено на 11.17 и 11.21): "
                          + "установка Epic Games Launcher и EA app не завершается.")
        }
        return Array(NSOrderedSet(array: result)) as? [String] ?? result
    }
}

public enum CompatibilityProbe {
    /// Разбирает вывод зонда: строки `PASS|FAIL|INFO  текст` и итоговую `RESULT …`.
    public static func parse(_ output: String) -> ProbeReport {
        var lines: [ProbeReport.Line] = []
        var completed = false
        var wine: String?
        for raw in output.split(whereSeparator: \.isNewline) {
            let line = raw.trimmingCharacters(in: .whitespaces)
            if line.hasPrefix("RESULT ") { completed = true; continue }
            guard let status = ProbeReport.Status(rawValue: String(line.prefix(4))) else { continue }
            let text = line.dropFirst(4).trimmingCharacters(in: .whitespaces)
            lines.append(.init(status: status, text: text))
            if status == .info, text.hasPrefix("Wine ") {
                let version = text.dropFirst("Wine ".count).prefix { $0.isNumber || $0 == "." }
                if !version.isEmpty { wine = String(version) }
            }
        }
        return ProbeReport(lines: lines, completed: completed, wineVersion: wine)
    }

    /// Ищет тестовую Windows-программу Kettik: переменная окружения, ресурсы приложения, каталог `build` проекта.
    /// По умолчанию это зонд `api_probe.exe` и переменная `KETTIK_PROBE`.
    public static func locate(
        name: String = "api_probe.exe", environmentKey: String = "KETTIK_PROBE",
        environment: [String: String] = ProcessInfo.processInfo.environment,
        executable: URL? = Bundle.main.executableURL,
        currentDirectory: URL = URL(fileURLWithPath: FileManager.default.currentDirectoryPath)
    ) -> URL? {
        var candidates: [URL] = []
        if let custom = environment[environmentKey], !custom.isEmpty { candidates.append(URL(fileURLWithPath: custom)) }
        if let executable {
            // Kettik.app/Contents/MacOS/kettik-cli → Kettik.app/Contents/Resources/api_probe.exe
            candidates.append(executable.deletingLastPathComponent().deletingLastPathComponent()
                .appendingPathComponent("Resources").appendingPathComponent(name))
        }
        candidates.append(currentDirectory.appendingPathComponent("build").appendingPathComponent(name))
        return candidates.first { FileManager.default.fileExists(atPath: $0.path) }
    }
}

public extension BottleManager {
    /// Запускает зонд в бутылке и разбирает его вывод.
    func probe(bottle name: String, executable: URL, timeout: TimeInterval = 120) throws -> ProbeReport {
        let result = try exec(bottle: name, command: [executable.path], timeout: timeout)
        return CompatibilityProbe.parse(result.stdout)
    }
}
