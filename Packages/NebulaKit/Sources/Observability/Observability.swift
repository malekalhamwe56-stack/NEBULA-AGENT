import AgentCore
import Foundation

#if canImport(os)
import os
#endif

/// Local logs only. Nothing here leaves the device, and command text is never written to the log.
public enum Log {
    public enum Area: String, Sendable { case agent, model, voice, vision, browser, storage, app }

    public static func info(_ area: Area, _ message: String) {
        #if canImport(os)
        Logger(subsystem: "app.nebula.agent", category: area.rawValue).info("\(message, privacy: .private)")
        #endif
    }

    public static func error(_ area: Area, _ message: String) {
        #if canImport(os)
        Logger(subsystem: "app.nebula.agent", category: area.rawValue).error("\(message, privacy: .private)")
        #endif
    }
}

/// An interval that shows up in Instruments.
public struct Signpost: Sendable {
    #if canImport(os)
    private static let signposter = OSSignposter(subsystem: "app.nebula.agent", category: "performance")
    #endif

    public static func measure<T>(_ name: StaticString, _ body: () async throws -> T) async rethrows -> T {
        #if canImport(os)
        let state = signposter.beginInterval(name)
        defer { signposter.endInterval(name, state) }
        #endif
        return try await body()
    }
}

public enum ProcessMemory {
    /// Physical footprint, the number iOS compares with the app's limit.
    public static func footprint() -> Int? {
        #if canImport(Darwin)
        var info = task_vm_info_data_t()
        var count = mach_msg_type_number_t(MemoryLayout<task_vm_info_data_t>.size / MemoryLayout<natural_t>.size)
        let result = withUnsafeMutablePointer(to: &info) { pointer in
            pointer.withMemoryRebound(to: integer_t.self, capacity: Int(count)) {
                task_info(mach_task_self_, task_flavor_t(TASK_VM_INFO), $0, &count)
            }
        }
        return result == KERN_SUCCESS ? Int(info.phys_footprint) : nil
        #else
        return nil
        #endif
    }

    /// What iOS will still let this app allocate right now.
    public static func available() -> Int? {
        #if os(iOS)
        let bytes = os_proc_available_memory()
        return bytes > 0 ? Int(bytes) : nil
        #else
        return nil
        #endif
    }
}

public struct GenerationMetrics: Hashable, Codable, Sendable, Identifiable {
    public var id = UUID()
    public var date = Date()
    public var modelID: String
    public var timeToFirstToken: TimeInterval
    public var tokensPerSecond: Double
    public var promptTokens: Int
    public var generatedTokens: Int
    public var peakMemory: Int?
    public var thermal: String

    public init(
        modelID: String, timeToFirstToken: TimeInterval, tokensPerSecond: Double, promptTokens: Int, generatedTokens: Int,
        peakMemory: Int?, thermal: String
    ) {
        self.modelID = modelID
        self.timeToFirstToken = timeToFirstToken
        self.tokensPerSecond = tokensPerSecond
        self.promptTokens = promptTokens
        self.generatedTokens = generatedTokens
        self.peakMemory = peakMemory
        self.thermal = thermal
    }
}

public struct ToolStatistics: Hashable, Codable, Sendable {
    public var runs = 0
    public var failures = 0
    public var totalDuration: TimeInterval = 0

    public init() {}

    public var failureRate: Double { runs == 0 ? 0 : Double(failures) / Double(runs) }
    public var averageDuration: TimeInterval { runs == 0 ? 0 : totalDuration / Double(runs) }
}

/// Measurements taken on this device. The dashboard shows these and nothing else.
public actor MetricsStore {
    public private(set) var generations: [GenerationMetrics] = []
    public private(set) var loadTimes: [String: TimeInterval] = [:]
    public private(set) var tools: [String: ToolStatistics] = [:]
    public private(set) var taskDurations: [TimeInterval] = []
    private let limit = 200

    public init() {}

    public func record(_ metrics: GenerationMetrics) {
        generations.append(metrics)
        if generations.count > limit { generations.removeFirst(generations.count - limit) }
    }

    public func recordLoad(modelID: String, seconds: TimeInterval) { loadTimes[modelID] = seconds }

    public func recordTool(_ id: String, seconds: TimeInterval, failed: Bool) {
        var statistics = tools[id] ?? ToolStatistics()
        statistics.runs += 1
        statistics.failures += failed ? 1 : 0
        statistics.totalDuration += seconds
        tools[id] = statistics
    }

    public func recordTask(seconds: TimeInterval) {
        taskDurations.append(seconds)
        if taskDurations.count > limit { taskDurations.removeFirst(taskDurations.count - limit) }
    }

    /// Median first-token time of the last runs, used by the router.
    public func latency(of modelID: String) -> TimeInterval? {
        let recent = generations.filter { $0.modelID == modelID }.suffix(9).map(\.timeToFirstToken).sorted()
        return recent.isEmpty ? nil : recent[recent.count / 2]
    }
}
