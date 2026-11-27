import Foundation

public enum LogReader {
    /// Returns the end of a file: at most `maxBytes` bytes, trimmed to the start of a line.
    /// Wine logs can be hundreds of megabytes, so they can't be read whole.
    public static func tail(_ url: URL, maxBytes: Int = 64 * 1024) -> String {
        guard let handle = try? FileHandle(forReadingFrom: url) else { return "" }
        defer { try? handle.close() }
        let size = (try? handle.seekToEnd()) ?? 0
        let start = size > UInt64(maxBytes) ? size - UInt64(maxBytes) : 0
        try? handle.seek(toOffset: start)
        let data = (try? handle.readToEnd()) ?? Data()
        var text = String(decoding: data, as: UTF8.self)
        if start > 0, let newline = text.firstIndex(of: "\n") {
            text = String(text[text.index(after: newline)...])
        }
        return text
    }

    /// The newest log of a bottle with the given name prefix (`run`, `exec`, `init`).
    public static func latestLog(in directory: URL, prefix: String = "run") -> URL? {
        let names = (try? FileManager.default.contentsOfDirectory(atPath: directory.path)) ?? []
        // Names contain the date as yyyyMMdd-HHmmss, so sorting by name is sorting by time.
        return names.filter { $0.hasPrefix(prefix + "-") && $0.hasSuffix(".log") }.sorted().last
            .map { directory.appendingPathComponent($0) }
    }
}

/// Machine details for the report.
public struct SystemInfo: Equatable, Sendable {
    public var osVersion: String
    public var chip: String
    public var memoryGB: Int

    public init(osVersion: String, chip: String, memoryGB: Int) {
        self.osVersion = osVersion
        self.chip = chip
        self.memoryGB = memoryGB
    }

    public static var current: SystemInfo {
        var size = 0
        sysctlbyname("machdep.cpu.brand_string", nil, &size, nil, 0)
        var buffer = [CChar](repeating: 0, count: max(size, 1))
        sysctlbyname("machdep.cpu.brand_string", &buffer, &size, nil, 0)
        let v = ProcessInfo.processInfo.operatingSystemVersion
        return SystemInfo(
            osVersion: "\(v.majorVersion).\(v.minorVersion).\(v.patchVersion)",
            chip: String(cString: buffer),
            memoryGB: Int(ProcessInfo.processInfo.physicalMemory / 1_073_741_824))
    }
}

/// Text report about a game launch: attach it when asking why a game doesn't work.
public enum DiagnosticReport {
    /// Replaces the home directory with `~` so the user name doesn't end up in the report.
    static func redact(_ text: String, home: String) -> String {
        home.isEmpty ? text : text.replacingOccurrences(of: home, with: "~")
    }

    public static func make(
        profile: GameProfile, bottle: Bottle?, runtime: Runtime?, logFile: URL?,
        system: SystemInfo = .current, home: String = NSHomeDirectory(), logBytes: Int = 16 * 1024
    ) -> String {
        let log = logFile.map { LogReader.tail($0, maxBytes: logBytes) } ?? ""
        var lines = [
            "Kettik report",
            "System: macOS \(system.osVersion), \(system.chip), \(system.memoryGB) GB",
            "Game: \(profile.name)",
            "File: \(profile.executable)",
            "Arguments: \(profile.arguments.isEmpty ? "none" : profile.arguments.joined(separator: " "))",
            "Bottle: \(profile.bottle)" + (bottle.map { " (\($0.runtimeID), \($0.graphics.rawValue))" } ?? " — not found"),
            "Wine build: \(runtime.map { "\($0.kind.displayName), \($0.root.path)" } ?? "not found")",
            "Versions: \(runtime.map { $0.versionSummary(wine: $0.wineVersion()) }.flatMap { $0.isEmpty ? nil : $0 } ?? "unknown")",
            "Settings: HUD \(profile.metalHUD ? "on" : "off"), ESync \(profile.esync ? "on" : "off"), "
                + "MSync \(profile.msync ? "on" : "off"), FPS limit \(profile.frameRateLimit.map(String.init) ?? "none"), "
                + "DXVK background shaders \(profile.dxvkAsync ? "on" : "off")",
            "DLL overrides: \(profile.dllOverrides.isEmpty ? "none" : LaunchPlanner.dllOverridesString(profile.dllOverrides))",
            // Variable values are not included in the report: they may contain keys and passwords.
            "Environment variables: \(profile.environment.isEmpty ? "none" : profile.environment.keys.sorted().joined(separator: ", "))",
        ]
        let found = LogDiagnostics.diagnose(log)
        lines.append("Problems found: \(found.isEmpty ? "none" : found.map(\.title).joined(separator: "; "))")
        lines.append("")
        lines.append("End of log (\(logFile?.lastPathComponent ?? "no log")):")
        lines.append(log.isEmpty ? "(empty)" : log)
        return redact(lines.joined(separator: "\n"), home: home)
    }
}

extension BottleManager {
    /// Report about the last launch of a game profile.
    public func report(for profile: GameProfile, logFile: URL? = nil) -> String {
        let bottle = try? bottles.load(profile.bottle)
        let runtime = bottle.flatMap { locator.runtime(id: $0.runtimeID) }
        return DiagnosticReport.make(
            profile: profile, bottle: bottle, runtime: runtime,
            logFile: logFile ?? LogReader.latestLog(in: paths.logs(profile.bottle)))
    }
}

/// A plain-language explanation of a typical problem found in a log.
public struct Diagnosis: Equatable, Identifiable, Sendable {
    public let id: String
    public let title: String
    public let advice: String
}

public enum LogDiagnostics {
    struct Rule {
        let id: String
        let patterns: [String]
        let title: String
        let advice: String
    }

    static let rules: [Rule] = [
        Rule(id: "anticheat",
             patterns: ["EasyAntiCheat", "easyanticheat", "BEService", "BattlEye", "vgk.sys", "xigncode", "nProtect"],
             title: "The game uses anti-cheat",
             advice: "Kernel-level anti-cheat (EasyAntiCheat, BattlEye, Vanguard) usually doesn't work under Wine on Mac. "
                 + "It can't be bypassed; some games have an offline single-player mode without anti-cheat."),
        Rule(id: "d3d-device",
             // The wined3d_adapter_create line is not included: it also appears in logs of a working DXVK.
             patterns: ["Failed to create metal view", "D3D11CreateDevice failed", "Failed to create D3D11 device",
                        "DXGI_ERROR_UNSUPPORTED", "Failed to initialize D3D"],
             title: "Could not create the graphics device",
             advice: "Try another bottle: Game Porting Toolkit (D3DMetal) for DX11/DX12 "
                 + "or Wine CrossOver with DXVK for DX10/DX11."),
        Rule(id: "hlsl",
             patterns: ["E5005", "hlsl_parser", "Failed to compile shader", "vkd3d_shader_compile"],
             title: "A shader failed to compile",
             advice: "Wine's built-in shader compiler doesn't know every function. The native "
                 + "d3dcompiler_47.dll next to the game and a d3dcompiler_47=n,b override in the profile may help."),
        Rule(id: "missing-dll",
             patterns: ["err:module:import_dll"],
             title: "The game is missing a library",
             advice: "The log has an import_dll line with the file name. Usually it's the Visual C++ Redistributable, "
                 + "DirectX or .NET — install it into the same bottle with Microsoft's installer."),
        Rule(id: "dotnet",
             patterns: ["Wine Mono is not installed", "could not load wine-mono"],
             title: "The game needs .NET",
             advice: "Install Wine Mono or .NET Framework into the bottle. Often only the game's launcher needs it, "
                 + "and the game's .exe can be started directly."),
        Rule(id: "crash",
             patterns: ["Unhandled exception", "Unhandled page fault", "wine: Unhandled"],
             title: "The program crashed",
             advice: "Look at the lines before “Unhandled exception” in the log: they name the module that crashed. "
                 + "Switching graphics or the Wine build often helps."),
        Rule(id: "sync-mismatch",
             patterns: ["esync shared memory file", "msync shared memory file",
                        "Server is running with WINEESYNC", "Server is running with WINEMSYNC"],
             title: "Wine is running in this bottle with different ESync or MSync settings",
             advice: "All programs in a bottle must use the same ESync and MSync settings. "
                 + "Close the bottle's other programs or stop it, then launch the game again."),
        Rule(id: "esync-limit",
             patterns: ["esync: getrlimit", "ulimit -n", "Too many open files"],
             title: "The open file limit is too low",
             advice: "Turn off ESync in the profile or turn on MSync (for CrossOver and GPTK builds)."),
    ]

    /// Looks for known problems in the log text. The rules are based on typical Wine messages
    /// and haven't been checked against logs of real games yet.
    public static func diagnose(_ log: String) -> [Diagnosis] {
        rules.compactMap { rule in
            guard rule.patterns.contains(where: { log.contains($0) }) else { return nil }
            if rule.id == "missing-dll", let named = missingLibraries(log) { return named }
            return Diagnosis(id: rule.id, title: rule.title, advice: rule.advice)
        }
    }

    /// Library names from lines like
    /// `err:module:import_dll Library MSVCP140.dll (which is needed by L"C:\\game.exe") not found`.
    public static func missingLibraryNames(_ log: String) -> [String] {
        guard let regex = try? NSRegularExpression(pattern: #"import_dll Library ([^\s()]+\.dll)"#,
                                                   options: [.caseInsensitive]) else { return [] }
        var seen = Set<String>()
        return regex.matches(in: log, range: NSRange(log.startIndex..., in: log)).compactMap { match in
            Range(match.range(at: 1), in: log).map { String(log[$0]) }
        }.filter { seen.insert($0.lowercased()).inserted }
    }

    /// Where a library comes from. `nil` means unknown: most likely a file shipped with the game itself.
    public static func package(forLibrary name: String) -> String? {
        let dll = name.lowercased()
        func starts(_ prefixes: String...) -> Bool { prefixes.contains { dll.hasPrefix($0) } }
        if starts("msvcp140", "vcruntime140", "concrt140", "vcomp140", "vccorlib140", "mfc140") {
            return "Visual C++ Redistributable 2015–2022"
        }
        if starts("msvcp120", "msvcr120", "vcomp120", "mfc120") { return "Visual C++ Redistributable 2013" }
        if starts("msvcp110", "msvcr110", "vcomp110", "mfc110") { return "Visual C++ Redistributable 2012" }
        if starts("msvcp100", "msvcr100", "vcomp100", "mfc100") { return "Visual C++ Redistributable 2010" }
        if starts("msvcp90", "msvcr90", "msvcp80", "msvcr80") { return "Visual C++ Redistributable 2008 or 2005" }
        if starts("d3dx9_", "d3dx10_", "d3dx11_", "xinput1_1", "xinput1_2", "xinput1_3", "x3daudio1_",
                  "xaudio2_0", "xaudio2_1", "xaudio2_2", "xaudio2_3", "xaudio2_4", "xaudio2_5", "xaudio2_6",
                  "xaudio2_7", "xapofx1_", "d3dcompiler_3", "d3dcompiler_40", "d3dcompiler_41",
                  "d3dcompiler_42", "d3dcompiler_43", "d3dcsx_") {
            return "DirectX End-User Runtime (June 2010)"
        }
        if dll == "mscoree.dll" { return ".NET (Wine Mono or .NET Framework)" }
        if starts("physxloader", "physx3", "physxcore", "physxcooking") { return "NVIDIA PhysX System Software" }
        return nil
    }

    /// The component Kettik can install into a bottle itself for a package from `package(forLibrary:)`.
    static func component(forPackage package: String) -> WindowsComponent? {
        package == "Visual C++ Redistributable 2015–2022" ? .vcrun2022 : nil
    }

    /// Components the game is missing according to the log and that Kettik can install itself.
    public static func neededComponents(_ log: String) -> [WindowsComponent] {
        var result: [WindowsComponent] = []
        for name in missingLibraryNames(log) {
            if let package = package(forLibrary: name), let component = component(forPackage: package),
               !result.contains(component) {
                result.append(component)
            }
        }
        return result
    }

    static func missingLibraries(_ log: String) -> Diagnosis? {
        let names = missingLibraryNames(log)
        guard !names.isEmpty else { return nil }
        var groups: [(package: String?, names: [String])] = []
        for name in names {
            let package = package(forLibrary: name)
            if let index = groups.firstIndex(where: { $0.package == package }) {
                groups[index].names.append(name)
            } else {
                groups.append((package, [name]))
            }
        }
        let advice = groups.map { group in
            let files = group.names.joined(separator: ", ")
            guard let package = group.package else {
                return "\(files) — not a Windows system library but a file shipped with the game or its "
                    + "extra software: check that the game is fully installed."
            }
            if let component = component(forPackage: package) {
                return "\(files) — part of \(package). Kettik installs it for you: the “Install "
                    + "\(component.displayName)” button below this message or in the Bottles window."
            }
            return "\(files) — part of \(package). Download the installer from Microsoft (or the vendor) "
                + "with the same bitness as the game and run it in this bottle: for example, add it "
                + "as a game and press Play."
        }.joined(separator: "\n")
        return Diagnosis(id: "missing-dll", title: "The game is missing libraries: \(names.joined(separator: ", "))",
                         advice: advice)
    }
}
