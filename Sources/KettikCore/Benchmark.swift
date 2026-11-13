import Foundation

/// Один прогон бенчмарка `bench_test.exe` (исходник: `tests/bench_test.c`).
public struct BenchRun: Equatable, Sendable {
    /// Все строки `BENCH имя=значение`.
    public let values: [String: String]

    public func number(_ key: String) -> Double? { values[key].flatMap(Double.init) }

    /// FPS по пятисекундным окнам: по этому ряду видно, проседает ли скорость со временем.
    public var windowFPS: [Double] {
        (values["window_fps"] ?? "").split(separator: ",").compactMap { Double($0) }
    }
}

public enum BenchmarkParser {
    /// Разбирает вывод бенчмарка. `nil`, если он не дошёл до `RESULT PASS`.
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

/// Сводка одного показателя по нескольким прогонам.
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

    /// Разброс между лучшим и худшим прогоном в процентах от среднего.
    /// Если он больше нескольких процентов, сравнивать конфигурации по этим замерам нельзя.
    public var spreadPercent: Double { mean == 0 ? 0 : (max - min) / abs(mean) * 100 }
}

/// Нагрузка на систему за время одного прогона.
public struct SystemUsage: Equatable, Sendable {
    public var samples = 0
    /// Сколько ядер процессора в среднем занимали процессы Wine (1.0 — одно ядро целиком).
    public var cpuCores: Double = 0
    /// Наибольшая суммарная память процессов Wine, МБ.
    public var memoryPeakMB: Double = 0
    /// Загрузка видеоядра по данным системы, проценты. `nil`, если система её не сообщает.
    public var gpuAveragePercent: Double?
    public var gpuPeakPercent: Double?
    /// Худшее тепловое состояние: nominal, fair, serious, critical.
    public var thermalWorst = "nominal"
    /// Худший уровень нехватки памяти: 1 — норма, 2 — предупреждение, 4 — критично.
    public var memoryPressureWorst: Int?

    public init() {}
}

/// Раз в секунду снимает нагрузку процессов Wine и состояние системы, пока идёт прогон.
/// Всё берётся из штатных средств без прав администратора: `ps`, `ioreg`, `sysctl`, `ProcessInfo`.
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

    /// - Parameter processPathPrefixes: с чего начинаются имена нужных процессов. В Wine 7 и 8 процесс
    ///   виден как загрузчик из каталога сборки, в Wine 11 — как путь к самой программе или как
    ///   Windows-путь (`C:\windows\…`), поэтому передаются все три варианта.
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

    /// Останавливает замер и возвращает сводку.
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

    // MARK: Разбор вывода системных утилит

    public struct ProcessSample: Equatable, Sendable {
        public let pid: Int
        public let cpuSeconds: Double
        public let memoryMB: Double
    }

    /// Строки `ps -axo pid=,time=,rss=,comm=`; остаются процессы, чьё имя начинается с одного из `pathPrefixes`.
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

    /// Время процессора в формате `ps`: `0:01.23`, `12:34.56`, `1:02:03.45` или `2-01:02:03`.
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

    /// Загрузка видеоядра из `ioreg … -c AGXAccelerator`: поле `"Device Utilization %"`.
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

/// Итог серии прогонов одной конфигурации.
public struct BenchSummary: Equatable, Sendable {
    public let runs: [BenchRun]
    public let usage: [SystemUsage]
    /// Сколько прогонов не дошли до конца.
    public let failedRuns: Int

    public func stat(_ key: String) -> BenchStat? { BenchStat(runs.compactMap { $0.number(key) }) }

    /// Худшее тепловое состояние за всю серию.
    public var thermalWorst: String {
        usage.map(\.thermalWorst).max { SystemSampler.thermalRank($0) < SystemSampler.thermalRank($1) } ?? "nominal"
    }
}

public extension BottleManager {
    /// Запускает бенчмарк несколько раз с настройками профиля и собирает статистику.
    /// - Parameters:
    ///   - profile: профиль, у которого `executable` — путь к `bench_test.exe`, а `arguments` — его параметры.
    ///     На диск профиль не сохраняется.
    ///   - cooldown: пауза между прогонами, чтобы нагрев одного не влиял на следующий.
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
