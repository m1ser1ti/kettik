import Foundation

/// Result of checking a bottle with the `api_probe.exe` probe (source: `tests/api_probe.c`).
///
/// The probe is a small Windows program. It checks what launcher installers break on:
/// .NET, the `TreeSetNamedSecurityInfoW` function and the full Windows service lifecycle.
public struct ProbeReport: Equatable, Sendable {
    public enum Status: String, Sendable { case pass = "PASS", fail = "FAIL", info = "INFO" }

    public struct Line: Equatable, Sendable {
        public let status: Status
        public let text: String
    }

    public let lines: [Line]
    /// The probe ran to the end and printed a summary.
    public let completed: Bool
    /// Wine version reported by the probe, e.g. "11.17".
    public let wineVersion: String?

    public var failures: [Line] { lines.filter { $0.status == .fail } }
    public var passed: Bool { completed && failures.isEmpty }

    /// What these results mean for the user.
    public var advice: [String] {
        guard completed else {
            return ["The probe produced no result: Windows programs do not start in this bottle. Check the launch log."]
        }
        var result: [String] = []
        for line in failures {
            if line.text.hasPrefix(".NET") {
                result.append("The bottle has no .NET: .NET-based installers (such as the EA app) will crash. "
                              + "Fix it with “kettik bottle dotnet <name>”.")
            } else if line.text.hasPrefix("TreeSetNamedSecurityInfoW") {
                result.append("This Wine version lacks TreeSetNamedSecurityInfoW (added in Wine 10). "
                              + "The Epic Online Services installer will crash and Epic Games Launcher will not start.")
            } else if line.text.hasPrefix("Service") {
                result.append("Windows services do not work in this bottle: launchers with background services will not install.")
            }
        }
        if let major = wineVersion.flatMap({ Int($0.prefix { $0.isNumber }) }), major >= 11 {
            result.append("In Wine 11, installer steps written in .NET hang (checked on 11.17 and 11.21): "
                          + "installing Epic Games Launcher and the EA app never finishes.")
        }
        return Array(NSOrderedSet(array: result)) as? [String] ?? result
    }
}

public enum CompatibilityProbe {
    /// Parses the probe output: `PASS|FAIL|INFO  text` lines and the final `RESULT …` line.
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

    /// Finds a Kettik Windows test program: environment variable, app resources, the project's `build` directory.
    /// By default this is the `api_probe.exe` probe and the `KETTIK_PROBE` variable.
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
    /// Runs the probe in a bottle and parses its output.
    func probe(bottle name: String, executable: URL, timeout: TimeInterval = 120) throws -> ProbeReport {
        let result = try exec(bottle: name, command: [executable.path], timeout: timeout)
        return CompatibilityProbe.parse(result.stdout)
    }
}
