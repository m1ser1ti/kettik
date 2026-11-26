import Combine
import Foundation
import KettikCore

/// Итог последнего запуска игры.
public struct RunSummary: Equatable, Sendable {
    public let exitCode: Int32
    public let timedOut: Bool
    public let stoppedByUser: Bool
    public let logFile: URL
    public let finishedAt: Date

    public var statusText: String {
        if stoppedByUser { return "Остановлено" }
        if timedOut { return "Остановлено по таймауту" }
        return exitCode == 0 ? "Завершено без ошибок" : "Завершено с кодом \(exitCode)"
    }
}

/// Хранит запущенный процесс так, чтобы его можно было остановить из другого потока,
/// в том числе если остановку запросили раньше, чем процесс успел стартовать.
final class ProcessBox: @unchecked Sendable {
    private let lock = NSLock()
    private var process: Process?
    private var cancelled = false

    func set(_ newProcess: Process) {
        lock.lock()
        process = newProcess
        let shouldStop = cancelled
        lock.unlock()
        if shouldStop { newProcess.terminate() }
    }

    func terminate() {
        lock.lock()
        cancelled = true
        let current = process
        lock.unlock()
        current?.terminate()
    }
}

/// Состояние приложения: игры, бутылки, запущенные процессы. Вся работа с Wine идёт в фоне.
/// Какую бутылку предложить для новой игры и почему.
public struct BottleSuggestion: Equatable, Sendable {
    /// `nil` — подходящей бутылки нет или выбор на графику не влияет.
    public let bottle: String?
    public let note: String
}

@MainActor
public final class AppModel: ObservableObject {
    @Published public private(set) var runtimes: [Runtime] = []
    @Published public private(set) var dxvkAvailable = false
    @Published public private(set) var bottles: [Bottle] = []
    /// Какие компоненты Microsoft установлены в каждую бутылку: имя бутылки → идентификаторы.
    @Published public private(set) var components: [String: Set<String>] = [:]
    @Published public private(set) var profiles: [GameProfile] = []
    @Published public var selection: UUID?
    @Published public private(set) var running: Set<UUID> = []
    @Published public private(set) var lastRun: [UUID: RunSummary] = [:]
    /// Текст длительной операции («Создаю бутылку…»); `nil`, когда приложение свободно.
    @Published public private(set) var busy: String?
    @Published public var errorMessage: String?

    public let manager: BottleManager
    /// Откуда брать установщики компонентов; `nil` — с сайта Microsoft. Тесты подставляют свой.
    public var componentDownloader: ComponentDownloader?
    private var currentLog: [UUID: URL] = [:]
    private var processes: [UUID: ProcessBox] = [:]
    private var stopRequested: Set<UUID> = []
    private var runTasks: [UUID: Task<Void, Never>] = [:]

    public init(manager: BottleManager = BottleManager()) {
        self.manager = manager
        // Играм, добавленным до появления ESync по умолчанию, он включается один раз при первом запуске.
        manager.enableESyncInExistingProfiles()
        reload()
    }

    // MARK: Чтение состояния

    public func reload() {
        runtimes = manager.locator.discover()
        dxvkAvailable = manager.locator.dxvkDirectory() != nil
        bottles = manager.bottles.list()
        let manager = self.manager
        components = Dictionary(uniqueKeysWithValues: bottles.map { bottle in
            (bottle.name, Set(WindowsComponent.all.filter { manager.isInstalled($0, bottle: bottle.name) }.map(\.id)))
        })
        profiles = manager.profiles.list()
        if let selection, !profiles.contains(where: { $0.id == selection }) { self.selection = nil }
        if selection == nil { selection = profiles.first?.id }
    }

    public func profile(_ id: UUID) -> GameProfile? { profiles.first { $0.id == id } }
    public func bottle(named name: String) -> Bottle? { bottles.first { $0.name == name } }

    /// Какие ускорители синхронизации умеет сборка Wine, на которой создана бутылка.
    public func syncSupport(forBottle name: String) -> SyncSupport {
        guard let bottle = bottle(named: name), let runtime = runtimes.first(where: { $0.id == bottle.runtimeID })
        else { return .none }
        return runtime.syncSupport
    }

    /// Подсказка при выборе .exe: какую графику использует игра и какая бутылка ей подходит.
    /// Читаются только заголовки файлов игры, ничего не запускается и не меняется.
    public func bottleSuggestion(forExecutable path: String) -> BottleSuggestion? {
        guard let inspection = GameInspector.inspect(executable: URL(fileURLWithPath: path)) else { return nil }
        let best = GameInspector.recommendedBottle(for: inspection, among: bottles)
        var note = "Игра: \(inspection.summary)."
        if let best {
            note += " Подходит бутылка «\(best.name)» — \(best.graphics.displayName)."
        } else if let api = inspection.primaryAPI, api.preferredGraphics.isEmpty {
            note += " \(api.displayName) работает через WineD3D в любой бутылке."
        } else if let api = inspection.primaryAPI {
            note += " Для неё лучше бутылка с графикой "
                + api.preferredGraphics.map(\.displayName).joined(separator: " или ") + "."
        }
        return BottleSuggestion(bottle: best?.name, note: note)
    }

    /// Бэкенды, которые можно выбрать для сборки на этой машине.
    public func graphicsOptions(for runtime: Runtime) -> [GraphicsBackend] {
        runtime.supportedGraphics.filter { $0 != .dxvk || dxvkAvailable }
    }

    public func statusText(for id: UUID) -> String {
        guard let profile = profile(id) else { return "" }
        if running.contains(id) { return "Запущено" }
        if bottle(named: profile.bottle) == nil { return "Бутылка «\(profile.bottle)» не найдена" }
        return lastRun[id]?.statusText ?? "Готово к запуску"
    }

    // MARK: Игры

    @discardableResult
    public func addGame(name: String, executable: String, bottle: String) -> GameProfile? {
        let trimmed = name.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return report("Укажи название игры") }
        guard !executable.isEmpty else { return report("Выбери файл .exe") }
        guard self.bottle(named: bottle) != nil else { return report("Бутылка «\(bottle)» не найдена") }
        guard !profiles.contains(where: { $0.name.caseInsensitiveCompare(trimmed) == .orderedSame }) else {
            return report("Игра с названием «\(trimmed)» уже есть")
        }
        // ESync включается сразу, если сборка бутылки его умеет: по замерам это главный ускоритель.
        var profile = GameProfile(name: trimmed, bottle: bottle, executable: executable)
        profile.esync = syncSupport(forBottle: bottle).esync
        do {
            try manager.profiles.save(profile)
        } catch {
            return report(error.localizedDescription)
        }
        reload()
        selection = profile.id
        return profile
    }

    /// Сохраняет изменённые настройки игры. Пустое название не сохраняется.
    public func update(_ profile: GameProfile) {
        guard let index = profiles.firstIndex(where: { $0.id == profile.id }), profiles[index] != profile else { return }
        guard !profile.name.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return }
        do {
            try manager.profiles.save(profile)
            profiles[index] = profile
        } catch {
            errorMessage = error.localizedDescription
        }
    }

    public func deleteGame(_ id: UUID) {
        guard !running.contains(id) else {
            errorMessage = "Сначала останови игру"
            return
        }
        do {
            try manager.profiles.delete(id)
            lastRun[id] = nil
            currentLog[id] = nil
            reload()
        } catch {
            errorMessage = error.localizedDescription
        }
    }

    // MARK: Бутылки

    @discardableResult
    public func createBottle(name: String, runtimeID: String, graphics: GraphicsBackend? = nil) async -> Bool {
        guard busy == nil else { return false }
        busy = "Создаю бутылку «\(name)»: это занимает около 30 секунд…"
        defer { busy = nil }
        let manager = self.manager
        do {
            _ = try await Task.detached {
                try manager.create(name: name, runtimeID: runtimeID, graphics: graphics)
            }.value
            reload()
            return true
        } catch {
            errorMessage = error.localizedDescription
            reload()
            return false
        }
    }

    /// Удаляет бутылку и профили игр, которые в ней запускались.
    @discardableResult
    public func deleteBottle(_ name: String) async -> Bool {
        guard busy == nil else { return false }
        let affected = profiles.filter { $0.bottle == name }
        guard !affected.contains(where: { running.contains($0.id) }) else {
            errorMessage = "В этой бутылке запущена игра. Сначала останови её"
            return false
        }
        busy = "Удаляю бутылку «\(name)»…"
        defer { busy = nil }
        let manager = self.manager
        do {
            try await Task.detached { try manager.delete(name: name) }.value
            for profile in affected {
                try? manager.profiles.delete(profile.id)
                lastRun[profile.id] = nil
                currentLog[profile.id] = nil
            }
            reload()
            return true
        } catch {
            errorMessage = error.localizedDescription
            reload()
            return false
        }
    }

    // MARK: Компоненты Microsoft

    public func hasComponent(_ component: WindowsComponent, bottle: String) -> Bool {
        components[bottle]?.contains(component.id) == true
    }

    /// Текст подтверждения перед установкой: что скачается, откуда и куда поставится.
    public static func installPrompt(_ component: WindowsComponent, bottle: String) -> String {
        "Kettik скачает официальные установщики \(component.displayName) с сайта Microsoft "
            + "(около \(component.downloadSizeMB) МБ), проверит их контрольные суммы и тихо установит в бутылку "
            + "«\(bottle)». Установщики сохранятся, второй раз скачивать не придётся."
    }

    /// Скачивает и ставит компонент в бутылку. Ход установки виден в строке состояния.
    @discardableResult
    public func install(_ component: WindowsComponent, bottle: String) async -> Bool {
        guard busy == nil else { return false }
        guard !profiles.contains(where: { $0.bottle == bottle && running.contains($0.id) }) else {
            errorMessage = "В бутылке «\(bottle)» запущена игра. Сначала останови её"
            return false
        }
        busy = "Устанавливаю \(component.displayName) в «\(bottle)»…"
        defer { busy = nil }
        let manager = self.manager
        let downloader = componentDownloader
        do {
            try await Task.detached {
                try manager.install(component, bottle: bottle, downloader: downloader) { step in
                    Task { @MainActor [weak self] in
                        if self?.busy != nil { self?.busy = step }
                    }
                }
            }.value
            reload()
            return true
        } catch {
            errorMessage = error.localizedDescription
            reload()
            return false
        }
    }

    // MARK: Запуск

    public func launch(_ id: UUID) {
        guard !running.contains(id), let profile = profile(id) else { return }
        let prepared: PreparedLaunch
        do {
            prepared = try manager.prepare(profile: profile)
        } catch {
            errorMessage = error.localizedDescription
            return
        }
        let box = ProcessBox()
        running.insert(id)
        processes[id] = box
        currentLog[id] = prepared.plan.logFile
        let manager = self.manager
        runTasks[id] = Task.detached(priority: .userInitiated) { [weak self] in
            let outcome = Result { try manager.run(prepared, onStart: { box.set($0) }) }
            await self?.finish(id, logFile: prepared.plan.logFile, outcome: outcome)
        }
    }

    private func finish(_ id: UUID, logFile: URL, outcome: Result<RunResult, Error>) {
        running.remove(id)
        processes[id] = nil
        runTasks[id] = nil
        let stopped = stopRequested.remove(id) != nil
        switch outcome {
        case .success(let result):
            lastRun[id] = RunSummary(exitCode: result.exitCode, timedOut: result.timedOut,
                                     stoppedByUser: stopped, logFile: logFile, finishedAt: Date())
        case .failure(let error):
            errorMessage = "Не удалось запустить: \(error.localizedDescription)"
        }
    }

    /// Останавливает игру и все процессы её бутылки.
    public func stop(_ id: UUID) {
        guard running.contains(id), let profile = profile(id) else { return }
        stopRequested.insert(id)
        processes[id]?.terminate()
        let manager = self.manager
        let bottle = profile.bottle
        Task.detached { try? manager.kill(name: bottle) }
    }

    /// Ждёт завершения запущенной игры. Нужен тестам и закрытию приложения.
    public func waitForRun(_ id: UUID) async {
        await runTasks[id]?.value
    }

    // MARK: Лог

    public func logFile(for id: UUID) -> URL? {
        if let current = currentLog[id] { return current }
        guard let profile = profile(id) else { return nil }
        return LogReader.latestLog(in: manager.paths.logs(profile.bottle))
    }

    public func logTail(for id: UUID) -> String {
        logFile(for: id).map { LogReader.tail($0) } ?? ""
    }

    /// Текстовый отчёт о последнем запуске: система, настройки, найденные проблемы, конец лога.
    public func diagnosticReport(for id: UUID) -> String {
        guard let profile = profile(id) else { return "" }
        return manager.report(for: profile, logFile: logFile(for: id))
    }

    private func report<T>(_ message: String) -> T? {
        errorMessage = message
        return nil
    }
}
