import Foundation

public struct RunResult: Equatable, Sendable {
    public let exitCode: Int32
    public let timedOut: Bool
    /// Стандартный вывод программы. Вывод ошибок и сообщения Wine уходят в `logFile`.
    public let stdout: String
    public let logFile: URL
}

/// Потокобезопасное хранилище для значения, которое меняется из фонового потока.
final class Locked<Value>: @unchecked Sendable {
    private let lock = NSLock()
    private var value: Value

    init(_ value: Value) { self.value = value }

    func withValue<T>(_ body: (inout Value) -> T) -> T {
        lock.lock()
        defer { lock.unlock() }
        return body(&value)
    }
}

/// Запускает процесс по плану, ждёт завершения, собирает вывод и пишет лог.
public struct WineRunner: Sendable {
    public init() {}

    /// Файл со стандартным выводом программы: лежит рядом с логом, расширение `.out`.
    public static func stdoutFile(for logFile: URL) -> URL {
        logFile.deletingPathExtension().appendingPathExtension("out")
    }

    /// - Parameters:
    ///   - timeout: через сколько секунд принудительно остановить процесс; `nil` — ждать сколько угодно.
    ///   - onStart: вызывается сразу после старта с работающим процессом (чтобы его можно было остановить извне).
    ///   - onTimeout: вызывается после остановки по таймауту (например, чтобы завершить wineserver).
    public func run(
        _ plan: LaunchPlan, timeout: TimeInterval? = nil,
        onStart: ((Process) -> Void)? = nil, onTimeout: (() -> Void)? = nil
    ) throws -> RunResult {
        let fm = FileManager.default
        try fm.createDirectory(at: plan.logFile.deletingLastPathComponent(), withIntermediateDirectories: true)

        // Вывод пишется в файлы, а не в канал: фоновые процессы Wine (wineserver, services.exe)
        // наследуют канал и держат его открытым после выхода программы, из-за чего чтение
        // «до конца» зависало бы.
        let outFile = Self.stdoutFile(for: plan.logFile)
        fm.createFile(atPath: plan.logFile.path, contents: nil)
        fm.createFile(atPath: outFile.path, contents: nil)
        let log = try FileHandle(forWritingTo: plan.logFile)
        let out = try FileHandle(forWritingTo: outFile)
        if let preamble = plan.preamble { try log.write(contentsOf: Data((preamble + "\n").utf8)) }
        defer {
            try? log.close()
            try? out.close()
        }

        let process = Process()
        process.executableURL = plan.executable
        process.arguments = plan.arguments
        process.environment = plan.environment
        if let wd = plan.workingDirectory { process.currentDirectoryURL = wd }
        process.standardOutput = out
        process.standardError = log
        process.standardInput = FileHandle.nullDevice

        try process.run()
        onStart?(process)

        let timedOut = Locked(false)
        var timer: DispatchWorkItem?
        if let timeout {
            let item = DispatchWorkItem {
                guard process.isRunning else { return }
                timedOut.withValue { $0 = true }
                process.terminate()
                onTimeout?()
            }
            timer = item
            DispatchQueue.global().asyncAfter(deadline: .now() + timeout, execute: item)
        }

        process.waitUntilExit()
        timer?.cancel()
        // Таймер останавливает процесс и только потом вызывает onTimeout. Дожидаемся его,
        // чтобы к возврату из функции остановка Wine уже была выполнена.
        if timedOut.withValue({ $0 }) { timer?.wait() }

        let data = (try? Data(contentsOf: outFile)) ?? Data()
        return RunResult(
            exitCode: process.terminationStatus,
            timedOut: timedOut.withValue { $0 },
            stdout: String(decoding: data, as: UTF8.self).replacingOccurrences(of: "\r\n", with: "\n"),
            logFile: plan.logFile)
    }

    /// Ждёт, пока сервер Wine бутылки завершится сам (он живёт несколько секунд после последней программы).
    /// - Returns: `true`, если сервера нет или он завершился за `timeout`; `false`, если он всё ещё работает.
    public func wineserverExits(runtime: Runtime, prefix: URL, within timeout: TimeInterval) -> Bool {
        let process = Process()
        process.executableURL = runtime.wineserver
        process.arguments = ["--wait"]
        process.environment = ["WINEPREFIX": prefix.path, "PATH": "/usr/bin:/bin"]
        process.standardOutput = FileHandle.nullDevice
        process.standardError = FileHandle.nullDevice
        guard (try? process.run()) != nil else { return true }
        let deadline = Date().addingTimeInterval(timeout)
        while process.isRunning, Date() < deadline { Thread.sleep(forTimeInterval: 0.05) }
        guard process.isRunning else { return true }
        process.terminate()
        process.waitUntilExit()
        return false
    }

    /// Выполняет `wineserver` с заданными аргументами для бутылки и ждёт завершения.
    @discardableResult
    public func wineserver(_ arguments: [String], runtime: Runtime, prefix: URL) -> Int32 {
        let process = Process()
        process.executableURL = runtime.wineserver
        process.arguments = arguments
        process.environment = ["WINEPREFIX": prefix.path, "PATH": "/usr/bin:/bin"]
        process.standardOutput = FileHandle.nullDevice
        process.standardError = FileHandle.nullDevice
        do { try process.run() } catch { return -1 }
        process.waitUntilExit()
        return process.terminationStatus
    }
}
