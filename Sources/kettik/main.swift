import Foundation
import KettikCore

let usage = """
kettik — запуск Windows-программ на Mac через Wine

  kettik runtimes                                   найденные сборки Wine
  kettik runtimes import                            скопировать сборки из Heroic в свой каталог
  kettik report <профиль>                           отчёт о последнем запуске для разбора проблем
  kettik inspect <файл.exe>                         определить DirectX, разрядность и движок игры
                                                    и подсказать бутылку
  kettik bottle list                                список бутылок
  kettik bottle create <имя> [--runtime ID] [--graphics d3dmetal|dxvk|wined3d]
  kettik bottle dotnet <имя>                        подключить .NET (Wine Mono) в старой бутылке
  kettik bottle install <имя> vcrun2022             скачать с сайта Microsoft и тихо установить
                                                    Visual C++ 2015–2022 (около 40 МБ)
  kettik bottle delete <имя> --yes                  удалить бутылку со всем содержимым
  kettik profile list                               список профилей игр
  kettik profile add <имя> --bottle <бутылка> --exe <путь> [--hud] [--no-esync] [--msync]
                           [--fps N] [--arg X]... [--env K=V]... [--override dll=n,b]...
  kettik profile delete <имя>
  kettik run <профиль> [--timeout сек]              запустить игру по профилю
  kettik exec <бутылка> [--timeout сек] [--override dll=режим]... <exe> [аргументы...]
  kettik doctor <бутылка>                           проверить, что в бутылке работают .NET, службы и
                                                    функции Windows, нужные установщикам лаунчеров
  kettik bench <бутылка> [--runs N] [--esync] [--msync] [--async] [--hud] [--debug X] [--env K=V]...
                         [--override dll=режим]... [--label текст] [--cooldown сек]
                         [--wait-cool сек] [-- параметры]
                                                    измерить скорость: FPS, худшие кадры, время кадра,
                                                    процессор, память, видеоядро, нагрев
  kettik kill <бутылка>                             остановить все процессы бутылки

Данные лежат в $KETTIK_HOME или в ~/Library/Application Support/Kettik.
Всё, что идёт после «--», передаётся программе как есть.
"""

func fail(_ message: String, code: Int32 = 1) -> Never {
    FileHandle.standardError.write(Data("Ошибка: \(message)\n".utf8))
    exit(code)
}

// Опции разбираются только до разделителя «--»; после него всё считается аргументами программы.
var args = Array(CommandLine.arguments.dropFirst())
var passthrough: [String] = []
if let separator = args.firstIndex(of: "--") {
    passthrough = Array(args[(separator + 1)...])
    args = Array(args[..<separator])
}

func option(_ name: String) -> String? {
    guard let i = args.firstIndex(of: name) else { return nil }
    guard i + 1 < args.count else { fail("после \(name) нужно значение") }
    let value = args[i + 1]
    args.removeSubrange(i...(i + 1))
    return value
}

func options(_ name: String) -> [String] {
    var values: [String] = []
    while let value = option(name) { values.append(value) }
    return values
}

func flag(_ name: String) -> Bool {
    guard let i = args.firstIndex(of: name) else { return false }
    args.remove(at: i)
    return true
}

func positional(_ what: String) -> String {
    guard !args.isEmpty else { fail("не указано: \(what)\n\n\(usage)", code: 2) }
    return args.removeFirst()
}

func keyValues(_ items: [String], option: String) -> [String: String] {
    var result: [String: String] = [:]
    for item in items {
        guard let eq = item.firstIndex(of: "=") else { fail("\(option) ожидает вид ключ=значение, получено «\(item)»") }
        result[String(item[..<eq])] = String(item[item.index(after: eq)...])
    }
    return result
}

func timeoutOption() -> TimeInterval? {
    guard let raw = option("--timeout") else { return nil }
    guard let seconds = TimeInterval(raw), seconds > 0 else { fail("--timeout ожидает число секунд") }
    return seconds
}

func report(_ result: RunResult) -> Never {
    print(result.stdout, terminator: result.stdout.hasSuffix("\n") || result.stdout.isEmpty ? "" : "\n")
    let status = result.timedOut ? "остановлено по таймауту" : "код выхода \(result.exitCode)"
    FileHandle.standardError.write(Data("[\(status), лог: \(result.logFile.path)]\n".utf8))
    exit(result.timedOut ? 124 : result.exitCode)
}

let manager = BottleManager()
do {
    let upgraded = manager.enableESyncInExistingProfiles()
    if !upgraded.isEmpty {
        FileHandle.standardError.write(Data("ESync включён в профилях: \(upgraded.joined(separator: ", "))\n".utf8))
    }
}

do {
    switch positional("команда") {
    case "runtimes":
        if args.first == "import" {
            let source = RuntimeLocator.heroicToolsDirectory
            let destination = RuntimeLocator.ownToolsDirectory
            FileHandle.standardError.write(Data("Копирую сборки из \(source.path)\nв \(destination.path) (несколько гигабайт)…\n".utf8))
            let items = try RuntimeImporter.importAll(from: source, to: destination)
            if items.isEmpty { fail("в \(source.path) нет сборок Wine") }
            for item in items { print("\(item.copied ? "скопировано" : "уже есть  ") \(item.name)") }
            break
        }
        let found = manager.locator.discover()
        if found.isEmpty {
            fail("сборки Wine не найдены в:\n" + manager.locator.toolsDirectories.map(\.path).joined(separator: "\n"))
        }
        for r in found {
            let graphics = r.supportedGraphics.map(\.rawValue).joined(separator: ", ")
            let own = r.root.path.hasPrefix(RuntimeLocator.ownToolsDirectory.path) ? "своя копия" : "из Heroic"
            let versions = r.versionSummary(wine: r.wineVersion())
            let sync = [r.syncSupport.esync ? "ESync" : nil, r.syncSupport.msync ? "MSync" : nil].compactMap { $0 }
            print("\(r.id.padding(toLength: 10, withPad: " ", startingAt: 0)) \(r.kind.displayName)"
                  + (versions.isEmpty ? "" : " — \(versions)") + "; графика: \(graphics); "
                  + "ускорители: \(sync.isEmpty ? "нет" : sync.joined(separator: ", ")); \(own)")
        }
        print("DXVK: \(manager.locator.dxvkDirectory()?.lastPathComponent ?? "не найден")")

    case "report":
        let profile = try manager.profiles.find(positional("имя профиля"))
        print(manager.report(for: profile))

    case "inspect":
        let file = URL(fileURLWithPath: positional("путь к .exe"))
        guard let info = GameInspector.inspect(executable: file) else {
            fail("\(file.path) — не Windows-программа или файл не читается")
        }
        print("Игра: \(info.summary)")
        if info.apis.count > 1 { print("Все найденные интерфейсы: \(info.apis.map(\.displayName).joined(separator: ", "))") }
        if !info.evidence.isEmpty { print("Найдено в: \(info.evidence.joined(separator: ", "))") }
        let bottles = manager.bottles.list()
        if let best = GameInspector.recommendedBottle(for: info, among: bottles) {
            print("Подходящая бутылка: \(best.name) (\(best.graphics.displayName))")
        } else if let api = info.primaryAPI, api.preferredGraphics.isEmpty {
            print("\(api.displayName) в любой бутылке идёт через WineD3D: бутылку можно выбрать любую")
        } else if info.primaryAPI != nil {
            print("Подходящей бутылки нет: нужна графика \(info.primaryAPI!.preferredGraphics.map(\.displayName).joined(separator: " или "))")
        }

    case "bottle":
        switch positional("подкоманда bottle") {
        case "list":
            for b in manager.bottles.list() {
                let extras = WindowsComponent.all.filter { manager.isInstalled($0, bottle: b.name) }.map(\.id)
                print("\(b.name.padding(toLength: 20, withPad: " ", startingAt: 0)) \(b.runtimeID), \(b.graphics.rawValue)"
                      + (extras.isEmpty ? "" : "; установлено: \(extras.joined(separator: ", "))"))
            }
        case "create":
            let runtime = option("--runtime") ?? "gptk"
            let graphicsRaw = option("--graphics")
            var graphics: GraphicsBackend?
            if let graphicsRaw {
                guard let parsed = GraphicsBackend(rawValue: graphicsRaw) else { fail("неизвестная графика «\(graphicsRaw)»") }
                graphics = parsed
            }
            let name = positional("имя бутылки")
            FileHandle.standardError.write(Data("Создаю бутылку «\(name)», это занимает около 30 секунд…\n".utf8))
            let bottle = try manager.create(name: name, runtimeID: runtime, graphics: graphics)
            print("Готово: \(bottle.name) (\(bottle.runtimeID), \(bottle.graphics.rawValue)) в \(manager.paths.bottleDirectory(name).path)")
            print(manager.hasDotNet(name: name)
                ? ".NET (Wine Mono) подключён"
                : ".NET не подключён: установщики на .NET в этой бутылке могут не работать")
        case "dotnet":
            let name = positional("имя бутылки")
            guard try manager.addDotNet(name: name) else { fail("не удалось подключить .NET в бутылке «\(name)»") }
            print(".NET (Wine Mono) подключён в бутылке «\(name)»")
        case "install":
            let name = positional("имя бутылки")
            let id = positional("компонент (\(WindowsComponent.all.map(\.id).joined(separator: ", ")))")
            guard let component = WindowsComponent.find(id) else { throw ComponentError.unknown(id) }
            if manager.isInstalled(component, bottle: name) {
                print("\(component.displayName) уже установлен в бутылке «\(name)»")
                break
            }
            try manager.install(component, bottle: name) { FileHandle.standardError.write(Data(($0 + "\n").utf8)) }
            print("\(component.displayName) установлен в бутылку «\(name)»")
        case "delete":
            let confirmed = flag("--yes")
            let name = positional("имя бутылки")
            guard confirmed else {
                fail("удаление необратимо и стирает всё, что установлено в бутылку. Повтори с --yes")
            }
            try manager.delete(name: name)
            print("Бутылка «\(name)» удалена")
        case let other:
            fail("неизвестная подкоманда bottle «\(other)»", code: 2)
        }

    case "profile":
        switch positional("подкоманда profile") {
        case "list":
            for p in manager.profiles.list() {
                print("\(p.name.padding(toLength: 24, withPad: " ", startingAt: 0)) бутылка \(p.bottle), \(p.executable)")
            }
        case "add":
            guard let bottle = option("--bottle") else { fail("нужен --bottle") }
            guard let exe = option("--exe") else { fail("нужен --exe") }
            var fps: Int?
            if let raw = option("--fps") {
                guard let parsed = Int(raw), parsed > 0 else { fail("--fps ожидает целое число") }
                fps = parsed
            }
            // ESync включается сам, если сборка бутылки его умеет; «--no-esync» это отменяет.
            let support = (try? manager.bottles.load(bottle))
                .flatMap { manager.locator.runtime(id: $0.runtimeID) }?.syncSupport ?? .none
            let wantESync = flag("--esync"), noESync = flag("--no-esync")
            var profile = GameProfile(
                name: "", bottle: bottle, executable: exe,
                arguments: options("--arg") + passthrough,
                metalHUD: flag("--hud"), esync: wantESync || (support.esync && !noESync), msync: flag("--msync"),
                frameRateLimit: fps,
                dllOverrides: keyValues(options("--override"), option: "--override"),
                environment: keyValues(options("--env"), option: "--env"))
            profile.name = positional("имя профиля")
            _ = try manager.bottles.load(bottle)
            if (try? manager.profiles.find(profile.name)) != nil { fail("профиль «\(profile.name)» уже есть") }
            try manager.profiles.save(profile)
            print("Профиль «\(profile.name)» сохранён"
                  + (profile.esync || profile.msync
                     ? " (\(SyncMode(esync: profile.esync, msync: profile.msync).displayName) включён)" : ""))
        case "delete":
            let profile = try manager.profiles.find(positional("имя профиля"))
            try manager.profiles.delete(profile.id)
            print("Профиль «\(profile.name)» удалён")
        case let other:
            fail("неизвестная подкоманда profile «\(other)»", code: 2)
        }

    case "run":
        let timeout = timeoutOption()
        var profile = try manager.profiles.find(positional("имя профиля"))
        profile.arguments += passthrough
        report(try manager.run(profile: profile, timeout: timeout))

    case "exec":
        let timeout = timeoutOption()
        let overrides = keyValues(options("--override"), option: "--override")
        let bottle = positional("имя бутылки")
        let command = args + passthrough
        guard !command.isEmpty else { fail("не указана программа") }
        report(try manager.exec(bottle: bottle, command: command, timeout: timeout, overrides: overrides))

    case "doctor":
        let name = positional("имя бутылки")
        guard let probe = CompatibilityProbe.locate() else {
            fail("не найден api_probe.exe: собери его командой «bash scripts/build_tests.sh» или задай KETTIK_PROBE")
        }
        let bottle = try manager.bottles.load(name)
        if let runtime = manager.locator.runtime(id: bottle.runtimeID) {
            print("Сборка: \(runtime.kind.displayName) — \(runtime.versionSummary(wine: runtime.wineVersion()))")
        }
        print("Графика: \(bottle.graphics.displayName)")
        if let runtime = manager.locator.runtime(id: bottle.runtimeID) {
            let support = runtime.syncSupport
            let list = [support.esync ? "ESync" : nil, support.msync ? "MSync" : nil].compactMap { $0 }
            print("Ускорители синхронизации: " + (list.isEmpty ? "сборка не умеет ни ESync, ни MSync" : list.joined(separator: ", "))
                  + (manager.lastSyncMode(bottle: name).map { "; последний запуск: \($0.displayName)" } ?? ""))
        }
        let result = try manager.probe(bottle: name, executable: probe)
        for line in result.lines where line.status != .info {
            print("\(line.status == .pass ? "работает   " : "НЕ РАБОТАЕТ") \(line.text)")
        }
        if result.advice.isEmpty {
            print("\nПроблем не найдено: .NET, службы Windows и нужные системные функции на месте.")
        } else {
            print("\nЧто это значит:")
            for item in result.advice { print("- \(item)") }
        }
        if !result.passed && result.advice.isEmpty { exit(1) }
        if !result.completed { exit(1) }

    case "bench":
        let runs = option("--runs").flatMap { Int($0) } ?? 3
        let cooldown = option("--cooldown").flatMap { Double($0) } ?? 5
        let label = option("--label") ?? ""
        let waitCool = option("--wait-cool").flatMap { Double($0) }
        let debug = option("--debug")
        let esync = flag("--esync"), msync = flag("--msync"), hud = flag("--hud")
        let asyncShaders = flag("--async")
        let environment = keyValues(options("--env"), option: "--env")
        let overrides = keyValues(options("--override"), option: "--override")
        let name = positional("имя бутылки")
        guard let exe = CompatibilityProbe.locate(name: "bench_test.exe", environmentKey: "KETTIK_BENCH") else {
            fail("не найден bench_test.exe: собери его командой «bash scripts/build_tests.sh» или задай KETTIK_BENCH")
        }
        let bottle = try manager.bottles.load(name)
        let runtime = manager.locator.runtime(id: bottle.runtimeID)
        let versions = runtime.map { $0.versionSummary(wine: $0.wineVersion()) } ?? ""
        // Постоянный id: кеш шейдеров у замеров один, а не новая папка на каждый запуск.
        // Фоновые шейдеры по умолчанию выключены, чтобы замеры сравнивались с прежними.
        let profile = GameProfile(
            id: UUID(uuidString: "00000000-0000-0000-0000-0000000be5c0")!,
            name: "bench", bottle: name, executable: exe.path, arguments: args + passthrough,
            metalHUD: hud, esync: esync, msync: msync, dxvkAsync: asyncShaders, dllOverrides: overrides,
            environment: environment, wineDebug: debug)
        func note(_ text: String) { FileHandle.standardError.write(Data((text + "\n").utf8)) }
        note("Бенчмарк: бутылка \(name) (\(bottle.runtimeID), \(bottle.graphics.rawValue)), \(versions)")
        note("Настройки: ESync \(esync ? "вкл" : "выкл"), MSync \(msync ? "вкл" : "выкл")"
             + (debug.map { ", WINEDEBUG=\($0)" } ?? "")
             + (environment.isEmpty ? "" : ", " + environment.keys.sorted().map { "\($0)=\(environment[$0]!)" }.joined(separator: " "))
             + (profile.arguments.isEmpty ? "" : "; параметры: " + profile.arguments.joined(separator: " ")))
        func format(_ value: Double?, _ digits: Int = 1) -> String {
            value.map { String(format: "%.\(digits)f", $0) } ?? "—"
        }
        // Нагрев от предыдущей работы занижает результат, поэтому серия начинается с остывшего корпуса.
        if let limit = waitCool {
            let started = Date()
            while ProcessInfo.processInfo.thermalState != .nominal, Date().timeIntervalSince(started) < limit {
                Thread.sleep(forTimeInterval: 5)
            }
            let waited = Int(Date().timeIntervalSince(started))
            if ProcessInfo.processInfo.thermalState != .nominal {
                note("корпус не остыл за \(waited) с, замер идёт на нагретом")
            } else if waited > 0 {
                note("ждал остывания \(waited) с")
            }
        }
        let summary = try manager.bench(profile: profile, runs: runs, cooldown: cooldown) { index, run in
            guard let run else { return note("прогон \(index): не завершился") }
            note("прогон \(index): \(format(run.number("avg_fps"))) FPS, 1 % худших \(format(run.number("low1_fps"))), "
                 + "работа \(format(run.number("work_ms_avg"), 2)) мс, вывод \(format(run.number("present_ms_avg"), 2)) мс")
        }
        guard !summary.runs.isEmpty else { fail("ни один прогон не завершился, смотри логи бутылки «\(name)»") }

        let rows: [(String, String, Int)] = [
            ("Средний FPS", "avg_fps", 1), ("1 % худших кадров, FPS", "low1_fps", 1),
            ("0,1 % худших кадров, FPS", "low01_fps", 1), ("Кадр, медиана, мс", "frame_ms_p50", 2),
            ("Кадр, 99-й процентиль, мс", "frame_ms_p99", 2), ("Работа процессора на кадр, мс", "work_ms_avg", 2),
            ("Ожидание вывода на кадр, мс", "present_ms_avg", 2), ("FPS без ожидания вывода", "work_fps", 1),
            ("Рывки (кадр дольше 2,5 медианы)", "stutters", 0), ("До первого кадра, мс", "startup_ms", 0),
        ]
        print("Показатель".padding(toLength: 34, withPad: " ", startingAt: 0) + "среднее    мин.    макс.  разброс")
        for (title, key, digits) in rows {
            guard let stat = summary.stat(key) else { continue }
            let cells = [stat.mean, stat.min, stat.max].map { format($0, digits).leftPadded(8) }.joined()
            print(title.padding(toLength: 34, withPad: " ", startingAt: 0) + cells
                  + String(format: "%7.1f %%", stat.spreadPercent))
        }
        let cpu = BenchStat(summary.usage.map(\.cpuCores)), memory = BenchStat(summary.usage.map(\.memoryPeakMB))
        let gpu = BenchStat(summary.usage.compactMap(\.gpuAveragePercent))
        print("Процессор: \(format(cpu?.mean, 2)) ядра; память Wine до \(format(memory?.max, 0)) МБ; "
              + "видеоядро \(gpu.map { format($0.mean, 0) + " %" } ?? "нет данных"); нагрев: \(summary.thermalWorst)"
              + (summary.usage.compactMap(\.memoryPressureWorst).max().map { $0 > 1 ? "; нехватка памяти, уровень \($0)" : "" } ?? ""))
        if summary.failedRuns > 0 { print("Не завершилось прогонов: \(summary.failedRuns)") }
        if let fps = summary.stat("avg_fps"), fps.spreadPercent > 5, summary.runs.count > 1 {
            print("Внимание: разброс больше 5 %, сравнивать с другими конфигурациями по этим замерам нельзя.")
        }

        // Каждая серия дописывается строкой JSON в общий журнал замеров.
        let record: [String: Any] = [
            "date": ISO8601DateFormatter().string(from: Date()), "label": label, "bottle": name,
            "runtime": bottle.runtimeID, "graphics": bottle.graphics.rawValue, "versions": versions,
            "settings": ["esync": esync, "msync": msync, "hud": hud, "wineDebug": debug ?? "",
                         "environment": environment, "overrides": overrides] as [String: Any],
            "arguments": profile.arguments, "failedRuns": summary.failedRuns,
            "runs": summary.runs.map(\.values),
            "usage": summary.usage.map { [
                "cpuCores": $0.cpuCores, "memoryPeakMB": $0.memoryPeakMB, "gpuAveragePercent": $0.gpuAveragePercent ?? -1,
                "gpuPeakPercent": $0.gpuPeakPercent ?? -1, "thermalWorst": $0.thermalWorst,
                "memoryPressureWorst": $0.memoryPressureWorst ?? -1, "samples": $0.samples,
            ] as [String: Any] },
        ]
        let journal = manager.paths.home.appendingPathComponent("benchmarks/results.jsonl")
        try FileManager.default.createDirectory(at: journal.deletingLastPathComponent(), withIntermediateDirectories: true)
        var line = try JSONSerialization.data(withJSONObject: record, options: [.sortedKeys])
        line.append(0x0A)
        if let handle = try? FileHandle(forWritingTo: journal) {
            defer { try? handle.close() }
            try handle.seekToEnd()
            try handle.write(contentsOf: line)
        } else {
            try line.write(to: journal)
        }
        note("Записано в \(journal.path)")

    case "kill":
        let name = positional("имя бутылки")
        try manager.kill(name: name)
        print("Процессы бутылки «\(name)» остановлены")

    case "help", "--help", "-h":
        print(usage)

    case let other:
        fail("неизвестная команда «\(other)»\n\n\(usage)", code: 2)
    }
} catch {
    fail(error.localizedDescription)
}

extension String {
    /// Дополняет строку пробелами слева до ширины `width`.
    func leftPadded(_ width: Int) -> String {
        count >= width ? self : String(repeating: " ", count: width - count) + self
    }
}
