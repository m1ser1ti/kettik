import Foundation

/// One run of the `bench_test.exe` benchmark (source: `tests/bench_test.c`).
public struct BenchRun: Equatable, Sendable {
    /// All `BENCH name=value` lines.
    public let values: [String: String]

    public func number(_ key: String) -> Double? { values[key].flatMap(Double.init) }

    /// FPS per five-second window: shows whether speed drops over time.
    public var windowFPS: [Double] {
        (values["window_fps"] ?? "").split(separator: ",").compactMap { Double($0) }
    }
}

public enum BenchmarkParser {
    /// Parses benchmark output. `nil` if it didn't reach `RESULT PASS`.
    public static func parse(_ output: String) -> BenchRun? {
        var values: [String: String] = [:]
        var passed = false
        for raw in output.split(whereSeparator: \.isNewline) {
            let line = raw.trimmingCharacters(in: .whitespaces)
            if line == "RESULT PASS" { passed = true; continue }
            guard line.hasPrefix("BENCH "), let eq = line.firstIndex(of: "=") else { continue }
            let key = line[line.index(line.startIndex, offsetBy: 6)..<eq]
            values[String(key)] = String(line[line.index(after: eq)...])
        }
        return passed ? BenchRun(values: values) : nil
    }
}

/// Summary of one metric across several runs.
public struct BenchStat: Equatable, Sendable {
    public let mean: Double
    public let min: Double
    public let max: Double

    public init?(_ samples: [Double]) {
        guard let low = samples.min(), let high = samples.max() else { return nil }
        mean = samples.reduce(0, +) / Double(samples.count)
        min = low
        max = high
    }

    /// Spread between the best and worst run as a percentage of the mean.
    /// If it is more than a few percent, configurations cannot be compared on these measurements.
    public var spreadPercent: Double { mean == 0 ? 0 : (max - min) / abs(mean) * 100 }
}

/// System load during one run.
public struct SystemUsage: Equatable, Sendable {
    public var samples = 0
    /// How many CPU cores the Wine processes used on average (1.0 is one full core).
    public var cpuCores: Double = 0
    /// Peak combined memory of the Wine processes, MB.
    public var memoryPeakMB: Double = 0
    /// GPU utilization as reported by the system, percent. `nil` if the system doesn't report it.
    public var gpuAveragePercent: Double?
    public var gpuPeakPercent: Double?
    /// Worst thermal state: nominal, fair, serious, critical.
    public var thermalWorst = "nominal"
    /// Worst memory pressure level: 1 is normal, 2 is warning, 4 is critical.
    public var memoryPressureWorst: Int?

    public init() {}
}

/// Samples the load of Wine processes and the system state once a second while a run is in progress.
/// Everything comes from standard tools without admin rights: `ps`, `ioreg`, `sysctl`, `ProcessInfo`.
public final class SystemSampler: @unchecked Sendable {
    private let processPathPrefixes: [String]
    private let interval: TimeInterval
    private let lock = NSLock()
    private var stopped = false
    private var thread: Thread?
    private let finished = DispatchSemaphore(value: 0)

    private var usage = SystemUsage()
    private var firstCPU: [Int: Double] = [:]
    private var lastCPU: [Int: Double] = [:]
    private var gpuSum = 0.0
    private var gpuCount = 0
    private var startedAt = Date()

    /// - Parameter processPathPrefixes: how the names of relevant processes start. In Wine 7 and 8 the process
    ///   shows up as the loader from the build directory, in Wine 11 as the path to the program itself or as a
    ///   Windows path (`C:\windows\…`), so all three variants are passed.
    public init(processPathPrefixes: [String], interval: TimeInterval = 1.0) {
        self.processPathPrefixes = processPathPrefixes
        self.interval = interval
    }

    public func start() {
        startedAt = Date()
        let thread = Thread { [self] in
            while !isStopped {
                sample()
                Thread.sleep(forTimeInterval: interval)
            }
            sample()
            finished.signal()
        }
        self.thread = thread
        thread.start()
    }

    /// Stops sampling and returns the summary.
    public func stop() -> SystemUsage {
        lock.lock()
        stopped = true
        lock.unlock()
        if thread != nil { finished.wait() }
        lock.lock()
        defer { lock.unlock() }
        var result = usage
        let elapsed = Date().timeIntervalSince(startedAt)
        let cpuSeconds = lastCPU.reduce(0.0) { $0 + ($1.value - (firstCPU[$1.key] ?? $1.value)) }
        result.cpuCores = elapsed > 0 ? cpuSeconds / elapsed : 0
        if gpuCount > 0 { result.gpuAveragePercent = gpuSum / Double(gpuCount) }
        return result
    }

    private var isStopped: Bool {
        lock.lock()
        defer { lock.unlock() }
        return stopped
    }

    private func sample() {
        let processes = Self.parseProcesses(Self.run("/bin/ps", ["-axo", "pid=,time=,rss=,comm="]),
                                            pathPrefixes: processPathPrefixes)
        let gpu = Self.parseGPU(Self.run("/usr/sbin/ioreg", ["-r", "-d", "1", "-w", "0", "-c", "AGXAccelerator"]))
        let pressure = Int(Self.run("/usr/sbin/sysctl", ["-n", "kern.memorystatus_vm_pressure_level"])
            .trimmingCharacters(in: .whitespacesAndNewlines))
        let thermal = Self.thermalName(ProcessInfo.processInfo.thermalState)

        lock.lock()
        defer { lock.unlock() }
        usage.samples += 1
        for process in processes {
            if firstCPU[process.pid] == nil { firstCPU[process.pid] = process.cpuSeconds }
            lastCPU[process.pid] = process.cpuSeconds
        }
        usage.memoryPeakMB = max(usage.memoryPeakMB, processes.reduce(0) { $0 + $1.memoryMB })
        if let gpu {
            gpuSum += gpu
            gpuCount += 1
            usage.gpuPeakPercent = max(usage.gpuPeakPercent ?? 0, gpu)
        }
        if Self.thermalRank(thermal) > Self.thermalRank(usage.thermalWorst) { usage.thermalWorst = thermal }
        if let pressure { usage.memoryPressureWorst = max(usage.memoryPressureWorst ?? 0, pressure) }
    }

    // MARK: Parsing system tool output

    public struct ProcessSample: Equatable, Sendable {
        public let pid: Int
        public let cpuSeconds: Double
        public let memoryMB: Double
    }

    /// `ps -axo pid=,time=,rss=,comm=` lines; keeps processes whose name starts with one of `pathPrefixes`.
    public static func parseProcesses(_ output: String, pathPrefixes: [String]) -> [ProcessSample] {
        output.split(whereSeparator: \.isNewline).compactMap { line in
            let fields = line.split(separator: " ", maxSplits: 3, omittingEmptySubsequences: true)
            guard fields.count == 4, let pid = Int(fields[0]), let rss = Double(fields[2]),
                  let cpu = parseCPUTime(String(fields[1]))
            else { return nil }
            let name = fields[3].trimmingCharacters(in: .whitespaces)
            guard pathPrefixes.contains(where: { name.hasPrefix($0) }) else { return nil }
            return ProcessSample(pid: pid, cpuSeconds: cpu, memoryMB: rss / 1024)
        }
    }

    /// CPU time in `ps` format: `0:01.23`, `12:34.56`, `1:02:03.45` or `2-01:02:03`.
    public static func parseCPUTime(_ text: String) -> Double? {
        var days = 0.0
        var rest = Substring(text)
        if let dash = rest.firstIndex(of: "-") {
            guard let value = Double(rest[..<dash]) else { return nil }
            days = value
            rest = rest[rest.index(after: dash)...]
        }
        var seconds = 0.0
        for part in rest.split(separator: ":") {
            guard let value = Double(part) else { return nil }
            seconds = seconds * 60 + value
        }
        return days * 86400 + seconds
    }

    /// GPU utilization from `ioreg … -c AGXAccelerator`: the `"Device Utilization %"` field.
    public static func parseGPU(_ output: String) -> Double? {
        guard let range = output.range(of: "\"Device Utilization %\"=") else { return nil }
        let digits = output[range.upperBound...].prefix { $0.isNumber }
        return Double(digits)
    }

    static func thermalName(_ state: ProcessInfo.ThermalState) -> String {
        switch state {
        case .nominal: return "nominal"
        case .fair: return "fair"
        case .serious: return "serious"
        case .critical: return "critical"
        @unknown default: return "unknown"
        }
    }

    public static func thermalRank(_ name: String) -> Int {
        ["nominal": 0, "fair": 1, "serious": 2, "critical": 3][name] ?? 0
    }

    private static func run(_ tool: String, _ arguments: [String]) -> String {
        let process = Process()
        let pipe = Pipe()
        process.executableURL = URL(fileURLWithPath: tool)
        process.arguments = arguments
        process.standardOutput = pipe
        process.standardError = FileHandle.nullDevice
        guard (try? process.run()) != nil else { return "" }
        let data = pipe.fileHandleForReading.readDataToEndOfFile()
        process.waitUntilExit()
        return String(decoding: data, as: UTF8.self)
    }
}

/// Result of a series of runs of one configuration.
public struct BenchSummary: Equatable, Sendable {
    public let runs: [BenchRun]
    public let usage: [SystemUsage]
    /// How many runs didn't finish.
    public let failedRuns: Int

    public func stat(_ key: String) -> BenchStat? { BenchStat(runs.compactMap { $0.number(key) }) }

    /// Worst thermal state across the whole series.
    public var thermalWorst: String {
        usage.map(\.thermalWorst).max { SystemSampler.thermalRank($0) < SystemSampler.thermalRank($1) } ?? "nominal"
    }
}

public extension BottleManager {
    /// Runs the benchmark several times with the profile's settings and collects statistics.
    /// - Parameters:
    ///   - profile: a profile whose `executable` is the path to `bench_test.exe` and `arguments` are its parameters.
    ///     The profile is not saved to disk.
    ///   - cooldown: pause between runs so the heat of one doesn't affect the next.
    func bench(profile: GameProfile, runs: Int = 3, timeout: TimeInterval = 600,
               cooldown: TimeInterval = 5, onRun: ((Int, BenchRun?) -> Void)? = nil) throws -> BenchSummary {
        let prepared = try prepare(profile: profile)
        var results: [BenchRun] = []
        var usage: [SystemUsage] = []
        var failed = 0
        for index in 0..<max(1, runs) {
            if index > 0, cooldown > 0 { Thread.sleep(forTimeInterval: cooldown) }
            let launch = try prepare(profile: profile)
            let sampler = SystemSampler(processPathPrefixes: [
                prepared.runtime.root.path, profile.executable, "C:\\", "c:\\",
            ])
            sampler.start()
            let result = try run(launch, timeout: timeout)
            let sampled = sampler.stop()
            let parsed = result.timedOut ? nil : BenchmarkParser.parse(result.stdout)
            if let parsed {
                results.append(parsed)
                usage.append(sampled)
            } else {
                failed += 1
            }
            onRun?(index + 1, parsed)
        }
        return BenchSummary(runs: results, usage: usage, failedRuns: failed)
    }
}
