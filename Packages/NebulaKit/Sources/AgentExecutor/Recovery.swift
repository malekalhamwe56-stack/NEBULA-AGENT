import AgentCore
import Foundation

public enum RecoveryDecision: Hashable, Sendable {
    case retry(after: TimeInterval)
    case useAlternative(ToolAlternative)
    case replan
    case askUser
    case giveUp
}

/// What to do after a failure. Plain rules: nothing here is left to a model.
public struct RecoveryPolicy: Sendable {
    public init() {}

    public func decide(
        _ failure: AgentFailure, tool: ToolDescriptor, attempts: Int, budget: TaskBudget, replansLeft: Int, usableAlternatives: [ToolAlternative]
    ) -> RecoveryDecision {
        let canRetry = attempts < budget.maxAttemptsPerStep
        switch failure.kind {
        case .cancelled, .approvalDenied, .loopDetected, .budgetExceeded:
            return .giveUp
        case .uncertainOutcome:
            // Trying again could send or create the same thing twice.
            return .askUser
        case .timeout, .network, .unknown:
            // With read-back the engine first looks for the record, so a retry cannot create a second one.
            let isSafeToRepeat = tool.isIdempotent || tool.verification == .readBack
            if canRetry, isSafeToRepeat { return .retry(after: pow(2, Double(attempts - 1)) * 0.5) }
            if !isSafeToRepeat { return .askUser }
        case .resourceExhausted:
            if attempts < 2, tool.isIdempotent { return .retry(after: 2) }
        case .permissionDenied:
            return usableAlternatives.first.map(RecoveryDecision.useAlternative) ?? .askUser
        case .invalidInput, .unsupported, .notFound, .verificationFailed:
            break
        }
        if let alternative = usableAlternatives.first { return .useAlternative(alternative) }
        if replansLeft > 0 { return .replan }
        return .giveUp
    }
}

/// Stops an agent that keeps doing the same thing.
struct LoopDetector: Sendable {
    private var counts: [String: Int] = [:]
    private let limit: Int

    init(limit: Int = 4) { self.limit = limit }

    /// False once the same tool has run with the same input too often.
    mutating func allows(_ toolID: String, _ arguments: JSONValue) -> Bool {
        let key = toolID + arguments.canonicalText
        counts[key, default: 0] += 1
        return counts[key, default: 0] <= limit
    }
}

/// Judges the goal by what the tools really returned. It never reads the planner's own words.
public struct ResultVerifier: Sendable {
    public init() {}

    public func judge(_ record: AgentTaskRecord) -> [SuccessCriterion] {
        record.goal.criteria.map { criterion in
            var criterion = criterion
            switch criterion.check {
            case .stepVerified(let id):
                switch record.graph.step(id)?.state {
                case .succeeded: criterion.status = .met
                case .unverified: criterion.status = .unverified
                // A step that a new plan replaced is judged by the steps that took its place.
                case nil: criterion.status = record.graph.steps.allSatisfy { $0.state.allowsDependents } ? .met : .unmet
                default: criterion.status = .unmet
                }
            case .outputPresent(let id, let path):
                let value = record.graph.step(id)?.output?.value.value(at: path)
                let isPresent =
                    switch value {
                    case nil, .null: false
                    case .string(let text): !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
                    case .array(let items): !items.isEmpty
                    default: true
                    }
                criterion.status = isPresent ? .met : .unmet
            }
            return criterion
        }
    }

    public func finalPhase(_ record: AgentTaskRecord) -> TaskPhase {
        let criteria = record.goal.criteria
        guard record.graph.steps.allSatisfy({ $0.state.allowsDependents }), !criteria.contains(where: { $0.status == .unmet }) else {
            return .failed
        }
        let isProven = record.graph.steps.allSatisfy { $0.state == .succeeded } && criteria.allSatisfy { $0.status == .met }
        return isProven ? .succeeded : .finishedUnverified
    }
}
