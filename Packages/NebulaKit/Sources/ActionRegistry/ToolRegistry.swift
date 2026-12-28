import AgentCore
import Foundation
import PermissionManager

/// What a skill may do, written down apart from its code. Skills are compiled into the app;
/// a manifest can only narrow what the code is allowed to use, never add code.
public struct SkillManifest: Codable, Hashable, Sendable, Identifiable {
    public let id: String
    public let version: Int
    public let tools: [String]
    public let permissions: [PermissionKind]
    public let maximumRisk: RiskLevel
    public let usesNetwork: Bool

    public init(
        id: String, version: Int, tools: [String], permissions: [PermissionKind], maximumRisk: RiskLevel, usesNetwork: Bool
    ) {
        self.id = id
        self.version = version
        self.tools = tools
        self.permissions = permissions
        self.maximumRisk = maximumRisk
        self.usesNetwork = usesNetwork
    }
}

public protocol Skill: Sendable {
    var manifest: SkillManifest { get }
    func makeTools() -> [any AgentTool]
}

public enum SkillError: Error, Hashable, Sendable, CustomStringConvertible {
    case undeclaredTool(skill: String, tool: String)
    case undeclaredPermission(skill: String, tool: String, permission: PermissionKind)
    case riskTooHigh(skill: String, tool: String)
    case duplicateTool(String)

    public var description: String {
        switch self {
        case .undeclaredTool(let skill, let tool): "\(skill) contains \(tool), which its manifest does not list"
        case .undeclaredPermission(let skill, let tool, let permission):
            "\(skill): \(tool) needs \(permission.rawValue), which the manifest does not allow"
        case .riskTooHigh(let skill, let tool): "\(skill): \(tool) is riskier than the manifest allows"
        case .duplicateTool(let tool): "\(tool) is registered twice"
        }
    }
}

public struct Capability: Hashable, Sendable, Identifiable {
    public enum Availability: Hashable, Sendable {
        case ready
        case needsPermission([PermissionKind])
        case blocked([PermissionKind])
        case disabled
    }

    public let descriptor: ToolDescriptor
    public let skillID: String
    public let availability: Availability

    public var id: String { descriptor.id }
}

public actor ToolRegistry: ToolProviding {
    private struct Entry {
        let tool: any AgentTool
        let skillID: String
    }

    private var entries: [String: Entry] = [:]
    private var disabledSkills: Set<String> = []
    public private(set) var manifests: [SkillManifest] = []

    public init() {}

    /// Refuses a skill whose tools go beyond its manifest.
    public func register(_ skill: any Skill) throws {
        let manifest = skill.manifest
        let tools = skill.makeTools()
        for tool in tools {
            let descriptor = tool.descriptor
            guard manifest.tools.contains(descriptor.id) else {
                throw SkillError.undeclaredTool(skill: manifest.id, tool: descriptor.id)
            }
            if let extra = descriptor.permissions.first(where: { !manifest.permissions.contains($0) }) {
                throw SkillError.undeclaredPermission(skill: manifest.id, tool: descriptor.id, permission: extra)
            }
            guard descriptor.risk <= manifest.maximumRisk else {
                throw SkillError.riskTooHigh(skill: manifest.id, tool: descriptor.id)
            }
            guard entries[descriptor.id] == nil else { throw SkillError.duplicateTool(descriptor.id) }
        }
        for tool in tools { entries[tool.descriptor.id] = Entry(tool: tool, skillID: manifest.id) }
        manifests.append(manifest)
    }

    public func setSkill(_ id: String, enabled: Bool) {
        if enabled { disabledSkills.remove(id) } else { disabledSkills.insert(id) }
    }

    public func disabledSkillIDs() -> Set<String> { disabledSkills }

    public func tool(_ id: String) -> (any AgentTool)? {
        guard let entry = entries[id], !disabledSkills.contains(entry.skillID) else { return nil }
        return entry.tool
    }

    public func descriptors() -> [ToolDescriptor] {
        entries.values.filter { !disabledSkills.contains($0.skillID) }.map(\.tool.descriptor).sorted { $0.id < $1.id }
    }

    /// Every tool with what it needs on this device right now.
    public func capabilities(permissions: any PermissionChecking) async -> [Capability] {
        let snapshot = entries.values.sorted { $0.tool.descriptor.id < $1.tool.descriptor.id }
        let disabled = disabledSkills
        var result: [Capability] = []
        for entry in snapshot {
            let descriptor = entry.tool.descriptor
            var missing: [PermissionKind] = []
            var blocked: [PermissionKind] = []
            for permission in descriptor.permissions {
                switch await permissions.status(of: permission) {
                case .granted, .limited, .askedByIOS: break
                case .notDetermined: missing.append(permission)
                case .denied, .restricted: blocked.append(permission)
                }
            }
            let availability: Capability.Availability =
                disabled.contains(entry.skillID) ? .disabled
                : !blocked.isEmpty ? .blocked(blocked) : missing.isEmpty ? .ready : .needsPermission(missing)
            result.append(Capability(descriptor: descriptor, skillID: entry.skillID, availability: availability))
        }
        return result
    }
}
