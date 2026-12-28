import Foundation

public enum StepState: String, Codable, Sendable {
    case pending, blocked, awaitingApproval, running, verifying, succeeded, unverified, failed, skipped, cancelled

    public var isFinished: Bool {
        switch self {
        case .succeeded, .unverified, .failed, .skipped, .cancelled: true
        case .pending, .blocked, .awaitingApproval, .running, .verifying: false
        }
    }

    /// The step ran to its end. `unverified` counts, but it is shown as such and never as a success.
    public var allowsDependents: Bool { self == .succeeded || self == .unverified }
}

public struct TaskStep: Hashable, Codable, Sendable, Identifiable {
    public let id: String
    public var toolID: String
    /// Literal values, or `{"$from": "stepID.path"}` for the output of an earlier step.
    public var arguments: JSONValue
    public var dependsOn: [String]
    public var state: StepState
    public var attempts: Int
    public var output: ToolOutput?
    public var verification: VerificationResult?
    public var failure: AgentFailure?
    public var startedAt: Date?
    public var finishedAt: Date?
    public var progressNote: String?

    public init(id: String, toolID: String, arguments: JSONValue = [:], dependsOn: [String] = []) {
        self.id = id
        self.toolID = toolID
        self.arguments = arguments
        self.dependsOn = dependsOn
        self.state = .pending
        self.attempts = 0
    }
}

public enum GraphError: Error, Hashable, Sendable, CustomStringConvertible {
    case empty
    case duplicateStep(String)
    case unknownDependency(step: String, dependency: String)
    case referenceWithoutDependency(step: String, reference: String)
    case cycle([String])

    public var description: String {
        switch self {
        case .empty: "the plan has no steps"
        case .duplicateStep(let id): "two steps are called \(id)"
        case .unknownDependency(let step, let dependency): "step \(step) depends on \(dependency), which does not exist"
        case .referenceWithoutDependency(let step, let reference):
            "step \(step) reads \(reference) without depending on it"
        case .cycle(let ids): "the steps \(ids.joined(separator: ", ")) wait for each other"
        }
    }
}

/// A validated, dependency-aware plan.
public struct TaskGraph: Hashable, Codable, Sendable {
    public private(set) var steps: [TaskStep]

    public init(_ steps: [TaskStep]) throws {
        self.steps = steps
        try Self.validate(steps)
    }

    public static func validate(_ steps: [TaskStep]) throws {
        guard !steps.isEmpty else { throw GraphError.empty }
        var seen = Set<String>()
        for step in steps where !seen.insert(step.id).inserted { throw GraphError.duplicateStep(step.id) }
        for step in steps {
            for dependency in step.dependsOn where !seen.contains(dependency) || dependency == step.id {
                throw GraphError.unknownDependency(step: step.id, dependency: dependency)
            }
            for reference in StepReference.references(in: step.arguments)
            where !step.dependsOn.contains(reference.stepID) {
                throw GraphError.referenceWithoutDependency(step: step.id, reference: reference.stepID)
            }
        }
        var remaining = Dictionary(uniqueKeysWithValues: steps.map { ($0.id, Set($0.dependsOn)) })
        while !remaining.isEmpty {
            let free = remaining.filter { $0.value.isEmpty }.map(\.key)
            guard !free.isEmpty else { throw GraphError.cycle(remaining.keys.sorted()) }
            for id in free { remaining[id] = nil }
            for key in remaining.keys { remaining[key]?.subtract(free) }
        }
    }

    public func step(_ id: String) -> TaskStep? { steps.first { $0.id == id } }

    public mutating func update(_ id: String, _ change: (inout TaskStep) -> Void) {
        guard let index = steps.firstIndex(where: { $0.id == id }) else { return }
        change(&steps[index])
    }

    /// Replaces everything that has not finished with new steps, keeping completed work.
    public mutating func replaceUnfinished(with newSteps: [TaskStep]) throws {
        let kept = steps.filter { $0.state.allowsDependents }
        let keptIDs = Set(kept.map(\.id))
        let candidate = kept + newSteps.filter { !keptIDs.contains($0.id) }
        try Self.validate(candidate)
        steps = candidate
    }

    /// Steps whose dependencies are all done, in plan order.
    public func readySteps() -> [TaskStep] {
        let done = Set(steps.filter { $0.state.allowsDependents }.map(\.id))
        return steps.filter { $0.state == .pending && $0.dependsOn.allSatisfy(done.contains) }
    }

    /// Marks every step that can no longer run because something before it did not finish.
    public mutating func blockDependents() {
        var changed = true
        while changed {
            changed = false
            let dead = Set(steps.filter { [.failed, .skipped, .cancelled, .blocked].contains($0.state) }.map(\.id))
            for index in steps.indices
            where steps[index].state == .pending && steps[index].dependsOn.contains(where: dead.contains) {
                steps[index].state = .blocked
                changed = true
            }
        }
    }

    public var isFinished: Bool { steps.allSatisfy { $0.state.isFinished || $0.state == .blocked } }

    /// Fills `$from` references with the real output of finished steps.
    public func resolvedArguments(for step: TaskStep) throws -> JSONValue {
        try StepReference.resolve(step.arguments) { reference in
            guard let source = self.step(reference.stepID), let output = source.output else {
                throw AgentFailure(.invalidInput, "Step \(reference.stepID) has no result yet")
            }
            guard !reference.path.isEmpty else { return output.value }
            guard let value = output.value.value(at: reference.path) else {
                throw AgentFailure(.invalidInput, "Step \(reference.stepID) returned no \(reference.path)")
            }
            return value
        }
    }

    /// True when any argument carries text that came from outside, directly or through another step.
    public func usesUntrustedContent(_ step: TaskStep) -> Bool {
        StepReference.references(in: step.arguments).contains { reference in
            guard let source = self.step(reference.stepID) else { return true }
            return source.output?.trust == .untrusted || usesUntrustedContent(source)
        }
    }
}

public struct StepReference: Hashable, Sendable {
    public static let key = "$from"
    public let stepID: String
    public let path: String

    init?(_ text: String) {
        let parts = text.split(separator: ".", maxSplits: 1).map(String.init)
        guard let first = parts.first else { return nil }
        stepID = first
        path = parts.count > 1 ? parts[1] : ""
    }

    public static func to(_ stepID: String, _ path: String = "") -> JSONValue {
        .object([key: .string(path.isEmpty ? stepID : "\(stepID).\(path)")])
    }

    public static func references(in value: JSONValue) -> [StepReference] {
        switch value {
        case .object(let object):
            if let text = object[key]?.stringValue, let reference = StepReference(text) { return [reference] }
            return object.values.flatMap(references)
        case .array(let items):
            return items.flatMap(references)
        default:
            return []
        }
    }

    static func resolve(_ value: JSONValue, lookup: (StepReference) throws -> JSONValue) throws -> JSONValue {
        switch value {
        case .object(let object):
            if let text = object[key]?.stringValue, let reference = StepReference(text) {
                return try lookup(reference)
            }
            return .object(try object.mapValues { try resolve($0, lookup: lookup) })
        case .array(let items):
            return .array(try items.map { try resolve($0, lookup: lookup) })
        default:
            return value
        }
    }
}
