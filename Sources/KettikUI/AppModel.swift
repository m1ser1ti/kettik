import Combine
import Foundation
import KettikCore

/// Outcome of the last game launch.
public struct RunSummary: Equatable, Sendable {
    public let exitCode: Int32
    public let timedOut: Bool
    public let stoppedByUser: Bool
    public let logFile: URL
    public let finishedAt: Date

    public var statusText: String {
        if stoppedByUser { return "Stopped" }
        if timedOut { return "Stopped after timeout" }
        return exitCode == 0 ? "Finished without errors" : "Finished with code \(exitCode)"
    }
}

/// Holds a running process so it can be stopped from another thread,
/// including when the stop was requested before the process had started.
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

/// App state: games, bottles, running processes. All Wine work happens in the background.
/// Which bottle to suggest for a new game and why.
public struct BottleSuggestion: Equatable, Sendable {
    /// `nil` means no bottle fits or the choice doesn't affect graphics.
    public let bottle: String?
    public let note: String
}

@MainActor
public final class AppModel: ObservableObject {
    @Published public private(set) var runtimes: [Runtime] = []
    @Published public private(set) var dxvkAvailable = false
    @Published public private(set) var bottles: [Bottle] = []
    /// Which Microsoft components are installed in each bottle: bottle name → identifiers.
    @Published public private(set) var components: [String: Set<String>] = [:]
    @Published public private(set) var profiles: [GameProfile] = []
    @Published public var selection: UUID?
    @Published public private(set) var running: Set<UUID> = []
    @Published public private(set) var lastRun: [UUID: RunSummary] = [:]
    /// Text of a long-running operation ("Creating bottle…"); `nil` when the app is idle.
    @Published public private(set) var busy: String?
    @Published public var errorMessage: String?

    public let manager: BottleManager
    /// Where to get component installers; `nil` means from Microsoft. Tests substitute their own.
    public var componentDownloader: ComponentDownloader?
    private var currentLog: [UUID: URL] = [:]
    private var processes: [UUID: ProcessBox] = [:]
    private var stopRequested: Set<UUID> = []
    private var runTasks: [UUID: Task<Void, Never>] = [:]

    public init(manager: BottleManager = BottleManager()) {
        self.manager = manager
        // Games added before ESync became the default get it enabled once on first launch.
        manager.enableESyncInExistingProfiles()
        reload()
    }

    // MARK: Reading state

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

    /// Which sync accelerators the Wine build of the bottle supports.
    public func syncSupport(forBottle name: String) -> SyncSupport {
        guard let bottle = bottle(named: name), let runtime = runtimes.first(where: { $0.id == bottle.runtimeID })
        else { return .none }
        return runtime.syncSupport
    }

    /// Hint when choosing an .exe: which graphics API the game uses and which bottle suits it.
    /// Only the headers of the game files are read; nothing is launched or changed.
    public func bottleSuggestion(forExecutable path: String) -> BottleSuggestion? {
        guard let inspection = GameInspector.inspect(executable: URL(fileURLWithPath: path)) else { return nil }
        let best = GameInspector.recommendedBottle(for: inspection, among: bottles)
        var note = "Game: \(inspection.summary)."
        if let best {
            note += " Suggested bottle: “\(best.name)” — \(best.graphics.displayName)."
        } else if let api = inspection.primaryAPI, api.preferredGraphics.isEmpty {
            note += " \(api.displayName) runs through WineD3D in any bottle."
        } else if let api = inspection.primaryAPI {
            note += " It works best in a bottle with "
                + api.preferredGraphics.map(\.displayName).joined(separator: " or ") + " graphics."
        }
        return BottleSuggestion(bottle: best?.name, note: note)
    }

    /// Backends that can be chosen for a build on this machine.
    public func graphicsOptions(for runtime: Runtime) -> [GraphicsBackend] {
        runtime.supportedGraphics.filter { $0 != .dxvk || dxvkAvailable }
    }

    public func statusText(for id: UUID) -> String {
        guard let profile = profile(id) else { return "" }
        if running.contains(id) { return "Running" }
        if bottle(named: profile.bottle) == nil { return "Bottle “\(profile.bottle)” not found" }
        return lastRun[id]?.statusText ?? "Ready to play"
    }

    // MARK: Games

    @discardableResult
    public func addGame(name: String, executable: String, bottle: String) -> GameProfile? {
        let trimmed = name.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return report("Enter the game's name") }
        guard !executable.isEmpty else { return report("Choose an .exe file") }
        guard self.bottle(named: bottle) != nil else { return report("Bottle “\(bottle)” not found") }
        guard !profiles.contains(where: { $0.name.caseInsensitiveCompare(trimmed) == .orderedSame }) else {
            return report("A game named “\(trimmed)” already exists")
        }
        // ESync is enabled right away if the bottle's build supports it: benchmarks show it's the main speed-up.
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

    /// Saves changed game settings. An empty name is not saved.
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
            errorMessage = "Stop the game first"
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

    // MARK: Bottles

    @discardableResult
    public func createBottle(name: String, runtimeID: String, graphics: GraphicsBackend? = nil) async -> Bool {
        guard busy == nil else { return false }
        busy = "Creating bottle “\(name)”: this takes about 30 seconds…"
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

    /// Deletes a bottle and the profiles of games that ran in it.
    @discardableResult
    public func deleteBottle(_ name: String) async -> Bool {
        guard busy == nil else { return false }
        let affected = profiles.filter { $0.bottle == name }
        guard !affected.contains(where: { running.contains($0.id) }) else {
            errorMessage = "A game is running in this bottle. Stop it first"
            return false
        }
        busy = "Deleting bottle “\(name)”…"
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

    // MARK: Microsoft components

    public func hasComponent(_ component: WindowsComponent, bottle: String) -> Bool {
        components[bottle]?.contains(component.id) == true
    }

    /// Confirmation text before installing: what will be downloaded, from where and where it goes.
    public static func installPrompt(_ component: WindowsComponent, bottle: String) -> String {
        "Kettik will download the official \(component.displayName) installers from Microsoft "
            + "(about \(component.downloadSizeMB) MB), verify their checksums and silently install them into bottle "
            + "“\(bottle)”. The installers are kept, so they won't need to be downloaded again."
    }

    /// Downloads and installs a component into a bottle. Progress is shown in the status bar.
    @discardableResult
    public func install(_ component: WindowsComponent, bottle: String) async -> Bool {
        guard busy == nil else { return false }
        guard !profiles.contains(where: { $0.bottle == bottle && running.contains($0.id) }) else {
            errorMessage = "A game is running in bottle “\(bottle)”. Stop it first"
            return false
        }
        busy = "Installing \(component.displayName) into “\(bottle)”…"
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

    // MARK: Launching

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
            errorMessage = "Could not launch: \(error.localizedDescription)"
        }
    }

    /// Stops the game and all processes of its bottle.
    public func stop(_ id: UUID) {
        guard running.contains(id), let profile = profile(id) else { return }
        stopRequested.insert(id)
        processes[id]?.terminate()
        let manager = self.manager
        let bottle = profile.bottle
        Task.detached { try? manager.kill(name: bottle) }
    }

    /// Waits for a running game to finish. Used by tests and when quitting the app.
    public func waitForRun(_ id: UUID) async {
        await runTasks[id]?.value
    }

    // MARK: Log

    public func logFile(for id: UUID) -> URL? {
        if let current = currentLog[id] { return current }
        guard let profile = profile(id) else { return nil }
        return LogReader.latestLog(in: manager.paths.logs(profile.bottle))
    }

    public func logTail(for id: UUID) -> String {
        logFile(for: id).map { LogReader.tail($0) } ?? ""
    }

    /// Text report about the last launch: system, settings, problems found, end of the log.
    public func diagnosticReport(for id: UUID) -> String {
        guard let profile = profile(id) else { return "" }
        return manager.report(for: profile, logFile: logFile(for: id))
    }

    private func report<T>(_ message: String) -> T? {
        errorMessage = message
        return nil
    }
}
