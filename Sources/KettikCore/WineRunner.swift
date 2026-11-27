import Foundation

public struct RunResult: Equatable, Sendable {
    public let exitCode: Int32
    public let timedOut: Bool
    /// The program's standard output. Errors and Wine messages go to `logFile`.
    public let stdout: String
    public let logFile: URL
}

/// Thread-safe storage for a value that changes on a background thread.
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

/// Runs a process from a plan, waits for it to finish, collects output and writes the log.
public struct WineRunner: Sendable {
    public init() {}

    /// File with the program's standard output: next to the log, with the `.out` extension.
    public static func stdoutFile(for logFile: URL) -> URL {
        logFile.deletingPathExtension().appendingPathExtension("out")
    }

    /// - Parameters:
    ///   - timeout: how many seconds to wait before force-stopping the process; `nil` waits forever.
    ///   - onStart: called right after start with the running process (so it can be stopped from outside).
    ///   - onTimeout: called after a timeout stop (for example, to shut down wineserver).
    public func run(
        _ plan: LaunchPlan, timeout: TimeInterval? = nil,
        onStart: ((Process) -> Void)? = nil, onTimeout: (() -> Void)? = nil
    ) throws -> RunResult {
        let fm = FileManager.default
        try fm.createDirectory(at: plan.logFile.deletingLastPathComponent(), withIntermediateDirectories: true)

        // Output goes to files, not a pipe: background Wine processes (wineserver, services.exe)
        // inherit the pipe and keep it open after the program exits, so reading it
        // "to the end" would hang.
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
        // The timer stops the process and only then calls onTimeout. Wait for it so that
        // Wine is already stopped by the time this function returns.
        if timedOut.withValue({ $0 }) { timer?.wait() }

        let data = (try? Data(contentsOf: outFile)) ?? Data()
        return RunResult(
            exitCode: process.terminationStatus,
            timedOut: timedOut.withValue { $0 },
            stdout: String(decoding: data, as: UTF8.self).replacingOccurrences(of: "\r\n", with: "\n"),
            logFile: plan.logFile)
    }

    /// Waits for the bottle's Wine server to exit on its own (it lingers a few seconds after the last program).
    /// - Returns: `true` if there is no server or it exited within `timeout`; `false` if it is still running.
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

    /// Runs `wineserver` with the given arguments for a bottle and waits for it to finish.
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
