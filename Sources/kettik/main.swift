import Foundation
import KettikCore

let usage = """
kettik — запуск Windows-программ на Mac через Wine

  kettik runtimes                                   найденные сборки Wine
  kettik runtimes import                            скопировать сборки из Heroic в свой каталог
  kettik report <профиль>                           отчёт о последнем запуске для разбора проблем
  kettik bottle list                                список бутылок
  kettik bottle create <имя> [--runtime ID] [--graphics d3dmetal|dxvk|wined3d]
  kettik bottle dotnet <имя>                        подключить .NET (Wine Mono) в старой бутылке
  kettik bottle delete <имя> --yes                  удалить бутылку со всем содержимым
  kettik profile list                               список профилей игр
  kettik profile add <имя> --bottle <бутылка> --exe <путь> [--hud] [--esync] [--msync]
                           [--fps N] [--arg X]... [--env K=V]... [--override dll=n,b]...
  kettik profile delete <имя>
  kettik run <профиль> [--timeout сек]              запустить игру по профилю
  kettik exec <бутылка> [--timeout сек] [--override dll=режим]... <exe> [аргументы...]
  kettik doctor <бутылка>                           проверить, что в бутылке работают .NET, службы и
                                                    функции Windows, нужные установщикам лаунчеров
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
            print("\(r.id.padding(toLength: 10, withPad: " ", startingAt: 0)) \(r.kind.displayName)"
                  + (versions.isEmpty ? "" : " — \(versions)") + "; графика: \(graphics); \(own)")
        }
        print("DXVK: \(manager.locator.dxvkDirectory()?.lastPathComponent ?? "не найден")")

    case "report":
        let profile = try manager.profiles.find(positional("имя профиля"))
        print(manager.report(for: profile))

    case "bottle":
        switch positional("подкоманда bottle") {
        case "list":
            for b in manager.bottles.list() {
                print("\(b.name.padding(toLength: 20, withPad: " ", startingAt: 0)) \(b.runtimeID), \(b.graphics.rawValue)")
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
            var profile = GameProfile(
                name: "", bottle: bottle, executable: exe,
                arguments: options("--arg") + passthrough,
                metalHUD: flag("--hud"), esync: flag("--esync"), msync: flag("--msync"),
                frameRateLimit: fps,
                dllOverrides: keyValues(options("--override"), option: "--override"),
                environment: keyValues(options("--env"), option: "--env"))
            profile.name = positional("имя профиля")
            _ = try manager.bottles.load(bottle)
            if (try? manager.profiles.find(profile.name)) != nil { fail("профиль «\(profile.name)» уже есть") }
            try manager.profiles.save(profile)
            print("Профиль «\(profile.name)» сохранён")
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
