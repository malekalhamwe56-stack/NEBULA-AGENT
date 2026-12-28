import AgentCore
import Foundation
import Observability

public enum ThermalLevel: Int, Codable, Comparable, Sendable {
    case nominal, fair, serious, critical
    public static func < (lhs: ThermalLevel, rhs: ThermalLevel) -> Bool { lhs.rawValue < rhs.rawValue }

    public var name: String {
        switch self {
        case .nominal: "nominal"
        case .fair: "fair"
        case .serious: "serious"
        case .critical: "critical"
        }
    }
}

public struct ResourceSnapshot: Hashable, Sendable {
    public var availableMemory: Int64?
    public var footprint: Int64?
    public var thermal: ThermalLevel
    /// 0...1, or nil where it cannot be read.
    public var battery: Double?
    public var isCharging: Bool
    public var isLowPower: Bool

    public init(
        availableMemory: Int64? = nil, footprint: Int64? = nil, thermal: ThermalLevel = .nominal, battery: Double? = nil,
        isCharging: Bool = false, isLowPower: Bool = false
    ) {
        self.availableMemory = availableMemory
        self.footprint = footprint
        self.thermal = thermal
        self.battery = battery
        self.isCharging = isCharging
        self.isLowPower = isLowPower
    }

    public var shouldSaveEnergy: Bool { isLowPower || (!isCharging && (battery ?? 1) < 0.2) }
}

/// Limits that follow the state of the phone. Pure rules, so every case is tested.
public struct ResourcePolicy: Hashable, Sendable {
    public let maxTokens: Int
    public let contextCeiling: Int
    public let imageMaxDimension: Int
    public let parallelSteps: Int
    /// Warming a model up before it is certainly needed.
    public let allowsPrewarm: Bool
    public let idleUnloadSeconds: TimeInterval

    public init(_ snapshot: ResourceSnapshot) {
        switch snapshot.thermal {
        case .nominal, .fair:
            let saving = snapshot.shouldSaveEnergy
            maxTokens = saving ? 600 : 1200
            contextCeiling = saving ? 4096 : 8192
            imageMaxDimension = saving ? 768 : 1024
            parallelSteps = saving ? 2 : 3
            allowsPrewarm = !saving
            idleUnloadSeconds = saving ? 45 : 150
        case .serious:
            maxTokens = 400
            contextCeiling = 2048
            imageMaxDimension = 640
            parallelSteps = 1
            allowsPrewarm = false
            idleUnloadSeconds = 20
        case .critical:
            maxTokens = 0
            contextCeiling = 512
            imageMaxDimension = 512
            parallelSteps = 1
            allowsPrewarm = false
            idleUnloadSeconds = 0
        }
    }
}

public protocol ResourceMonitoring: Sendable {
    func snapshot() async -> ResourceSnapshot
}

#if os(iOS)
import UIKit

public struct DeviceResourceMonitor: ResourceMonitoring {
    public init() {}

    public func snapshot() async -> ResourceSnapshot {
        let battery = await MainActor.run { () -> (Double?, Bool) in
            let device = UIDevice.current
            if !device.isBatteryMonitoringEnabled { device.isBatteryMonitoringEnabled = true }
            let level = Double(device.batteryLevel)
            return (level < 0 ? nil : level, device.batteryState == .charging || device.batteryState == .full)
        }
        let info = ProcessInfo.processInfo
        return ResourceSnapshot(
            availableMemory: ProcessMemory.available().map(Int64.init), footprint: ProcessMemory.footprint().map(Int64.init),
            thermal: ThermalLevel(info.thermalState), battery: battery.0, isCharging: battery.1, isLowPower: info.isLowPowerModeEnabled)
    }
}
#endif

#if canImport(Darwin)
extension ThermalLevel {
    public init(_ state: ProcessInfo.ThermalState) {
        switch state {
        case .nominal: self = .nominal
        case .fair: self = .fair
        case .serious: self = .serious
        case .critical: self = .critical
        @unknown default: self = .serious
        }
    }
}
#endif
