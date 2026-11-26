import Foundation

public enum LogReader {
    /// Возвращает конец файла: не больше `maxBytes` байт, обрезанных по началу строки.
    /// Логи Wine бывают в сотни мегабайт, целиком их читать нельзя.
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

    /// Самый свежий лог бутылки с заданным префиксом имени (`run`, `exec`, `init`).
    public static func latestLog(in directory: URL, prefix: String = "run") -> URL? {
        let names = (try? FileManager.default.contentsOfDirectory(atPath: directory.path)) ?? []
        // Имена содержат дату в виде ггггммдд-ччммсс, поэтому сортировка по имени = по времени.
        return names.filter { $0.hasPrefix(prefix + "-") && $0.hasSuffix(".log") }.sorted().last
            .map { directory.appendingPathComponent($0) }
    }
}

/// Сведения о машине для отчёта.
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

/// Текстовый отчёт о запуске игры: его можно приложить к вопросу о том, почему игра не работает.
public enum DiagnosticReport {
    /// Заменяет домашний каталог на `~`, чтобы в отчёт не попадало имя пользователя.
    static func redact(_ text: String, home: String) -> String {
        home.isEmpty ? text : text.replacingOccurrences(of: home, with: "~")
    }

    public static func make(
        profile: GameProfile, bottle: Bottle?, runtime: Runtime?, logFile: URL?,
        system: SystemInfo = .current, home: String = NSHomeDirectory(), logBytes: Int = 16 * 1024
    ) -> String {
        let log = logFile.map { LogReader.tail($0, maxBytes: logBytes) } ?? ""
        var lines = [
            "Отчёт Kettik",
            "Система: macOS \(system.osVersion), \(system.chip), \(system.memoryGB) ГБ",
            "Игра: \(profile.name)",
            "Файл: \(profile.executable)",
            "Аргументы: \(profile.arguments.isEmpty ? "нет" : profile.arguments.joined(separator: " "))",
            "Бутылка: \(profile.bottle)" + (bottle.map { " (\($0.runtimeID), \($0.graphics.rawValue))" } ?? " — не найдена"),
            "Сборка Wine: \(runtime.map { "\($0.kind.displayName), \($0.root.path)" } ?? "не найдена")",
            "Версии: \(runtime.map { $0.versionSummary(wine: $0.wineVersion()) }.flatMap { $0.isEmpty ? nil : $0 } ?? "неизвестны")",
            "Настройки: HUD \(profile.metalHUD ? "вкл" : "выкл"), ESync \(profile.esync ? "вкл" : "выкл"), "
                + "MSync \(profile.msync ? "вкл" : "выкл"), лимит FPS \(profile.frameRateLimit.map(String.init) ?? "нет"), "
                + "фоновые шейдеры DXVK \(profile.dxvkAsync ? "вкл" : "выкл")",
            "Переопределения DLL: \(profile.dllOverrides.isEmpty ? "нет" : LaunchPlanner.dllOverridesString(profile.dllOverrides))",
            // Значения переменных в отчёт не попадают: в них могут быть ключи и пароли.
            "Переменные окружения: \(profile.environment.isEmpty ? "нет" : profile.environment.keys.sorted().joined(separator: ", "))",
        ]
        let found = LogDiagnostics.diagnose(log)
        lines.append("Найденные проблемы: \(found.isEmpty ? "нет" : found.map(\.title).joined(separator: "; "))")
        lines.append("")
        lines.append("Конец лога (\(logFile?.lastPathComponent ?? "лога нет")):")
        lines.append(log.isEmpty ? "(пусто)" : log)
        return redact(lines.joined(separator: "\n"), home: home)
    }
}

extension BottleManager {
    /// Отчёт о последнем запуске игры по профилю.
    public func report(for profile: GameProfile, logFile: URL? = nil) -> String {
        let bottle = try? bottles.load(profile.bottle)
        let runtime = bottle.flatMap { locator.runtime(id: $0.runtimeID) }
        return DiagnosticReport.make(
            profile: profile, bottle: bottle, runtime: runtime,
            logFile: logFile ?? LogReader.latestLog(in: paths.logs(profile.bottle)))
    }
}

/// Понятное объяснение типичной проблемы, найденной в логе.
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
             title: "Игра использует античит",
             advice: "Античиты уровня ядра (EasyAntiCheat, BattlEye, Vanguard) под Wine на Mac обычно не работают. "
                 + "Обойти это нельзя; у некоторых игр есть режим без античита для одиночной игры."),
        Rule(id: "d3d-device",
             // Строка wined3d_adapter_create сюда не входит: она есть и в логах исправно работающего DXVK.
             patterns: ["Failed to create metal view", "D3D11CreateDevice failed", "Failed to create D3D11 device",
                        "DXGI_ERROR_UNSUPPORTED", "Failed to initialize D3D"],
             title: "Не удалось создать графическое устройство",
             advice: "Попробуй другую бутылку: Game Porting Toolkit (D3DMetal) для DX11/DX12 "
                 + "или Wine CrossOver с DXVK для DX10/DX11."),
        Rule(id: "hlsl",
             patterns: ["E5005", "hlsl_parser", "Failed to compile shader", "vkd3d_shader_compile"],
             title: "Не скомпилировался шейдер",
             advice: "Встроенный компилятор шейдеров Wine знает не все функции. Может помочь родная библиотека "
                 + "d3dcompiler_47.dll рядом с игрой и переопределение d3dcompiler_47=n,b в профиле."),
        Rule(id: "missing-dll",
             patterns: ["err:module:import_dll"],
             title: "Игре не хватает библиотеки",
             advice: "В логе есть строка import_dll с именем файла. Обычно это Visual C++ Redistributable, "
                 + "DirectX или .NET — их нужно установить в ту же бутылку установщиком от Microsoft."),
        Rule(id: "dotnet",
             patterns: ["Wine Mono is not installed", "could not load wine-mono"],
             title: "Игре нужен .NET",
             advice: "Установи в бутылку Wine Mono или .NET Framework. Часто он нужен только лаунчеру игры, "
                 + "а сам .exe игры запускается напрямую."),
        Rule(id: "crash",
             patterns: ["Unhandled exception", "Unhandled page fault", "wine: Unhandled"],
             title: "Программа аварийно завершилась",
             advice: "Смотри строки перед «Unhandled exception» в логе: там указан модуль, в котором произошёл сбой. "
                 + "Часто помогает смена графики или сборки Wine."),
        Rule(id: "sync-mismatch",
             patterns: ["esync shared memory file", "msync shared memory file",
                        "Server is running with WINEESYNC", "Server is running with WINEMSYNC"],
             title: "В бутылке работает Wine с другими настройками ESync или MSync",
             advice: "Все программы одной бутылки должны использовать одинаковые ESync и MSync. "
                 + "Закрой остальные программы этой бутылки или останови её и запусти игру снова."),
        Rule(id: "esync-limit",
             patterns: ["esync: getrlimit", "ulimit -n", "Too many open files"],
             title: "Не хватает лимита открытых файлов",
             advice: "Выключи ESync в профиле или включи MSync (для сборок CrossOver и GPTK)."),
    ]

    /// Ищет в тексте лога известные проблемы. Правила составлены по типичным сообщениям Wine
    /// и на логах настоящих игр пока не проверялись.
    public static func diagnose(_ log: String) -> [Diagnosis] {
        rules.compactMap { rule in
            guard rule.patterns.contains(where: { log.contains($0) }) else { return nil }
            if rule.id == "missing-dll", let named = missingLibraries(log) { return named }
            return Diagnosis(id: rule.id, title: rule.title, advice: rule.advice)
        }
    }

    /// Имена библиотек из строк вида
    /// `err:module:import_dll Library MSVCP140.dll (which is needed by L"C:\\game.exe") not found`.
    public static func missingLibraryNames(_ log: String) -> [String] {
        guard let regex = try? NSRegularExpression(pattern: #"import_dll Library ([^\s()]+\.dll)"#,
                                                   options: [.caseInsensitive]) else { return [] }
        var seen = Set<String>()
        return regex.matches(in: log, range: NSRange(log.startIndex..., in: log)).compactMap { match in
            Range(match.range(at: 1), in: log).map { String(log[$0]) }
        }.filter { seen.insert($0.lowercased()).inserted }
    }

    /// Откуда берётся библиотека. `nil` — неизвестная: скорее всего, файл из комплекта самой игры.
    public static func package(forLibrary name: String) -> String? {
        let dll = name.lowercased()
        func starts(_ prefixes: String...) -> Bool { prefixes.contains { dll.hasPrefix($0) } }
        if starts("msvcp140", "vcruntime140", "concrt140", "vcomp140", "vccorlib140", "mfc140") {
            return "Visual C++ Redistributable 2015–2022"
        }
        if starts("msvcp120", "msvcr120", "vcomp120", "mfc120") { return "Visual C++ Redistributable 2013" }
        if starts("msvcp110", "msvcr110", "vcomp110", "mfc110") { return "Visual C++ Redistributable 2012" }
        if starts("msvcp100", "msvcr100", "vcomp100", "mfc100") { return "Visual C++ Redistributable 2010" }
        if starts("msvcp90", "msvcr90", "msvcp80", "msvcr80") { return "Visual C++ Redistributable 2008 или 2005" }
        if starts("d3dx9_", "d3dx10_", "d3dx11_", "xinput1_1", "xinput1_2", "xinput1_3", "x3daudio1_",
                  "xaudio2_0", "xaudio2_1", "xaudio2_2", "xaudio2_3", "xaudio2_4", "xaudio2_5", "xaudio2_6",
                  "xaudio2_7", "xapofx1_", "d3dcompiler_3", "d3dcompiler_40", "d3dcompiler_41",
                  "d3dcompiler_42", "d3dcompiler_43", "d3dcsx_") {
            return "DirectX End-User Runtime (выпуск июня 2010)"
        }
        if dll == "mscoree.dll" { return ".NET (Wine Mono или .NET Framework)" }
        if starts("physxloader", "physx3", "physxcore", "physxcooking") { return "NVIDIA PhysX System Software" }
        return nil
    }

    /// Компонент, который Kettik умеет поставить в бутылку сам, для пакета из `package(forLibrary:)`.
    static func component(forPackage package: String) -> WindowsComponent? {
        package == "Visual C++ Redistributable 2015–2022" ? .vcrun2022 : nil
    }

    /// Компоненты, которых, судя по логу, не хватает игре и которые Kettik может установить сам.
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
                return "\(files) — не системная библиотека Windows, а файл из комплекта игры или её "
                    + "дополнительного ПО: проверь, что игра установлена полностью."
            }
            if let component = component(forPackage: package) {
                return "\(files) — входит в \(package). Kettik ставит его сам: кнопка «Установить "
                    + "\(component.displayName)» под этим сообщением или в окне «Бутылки»."
            }
            return "\(files) — входит в \(package). Скачай установщик с сайта Microsoft (или производителя) "
                + "той же разрядности, что и игра, и запусти его в этой же бутылке: например, добавь его "
                + "как игру и нажми «Играть»."
        }.joined(separator: "\n")
        return Diagnosis(id: "missing-dll", title: "Игре не хватает библиотек: \(names.joined(separator: ", "))",
                         advice: advice)
    }
}
