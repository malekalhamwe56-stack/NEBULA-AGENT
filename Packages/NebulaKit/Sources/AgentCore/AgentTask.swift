import Foundation

public enum TaskPhase: String, Codable, CaseIterable, Sendable {
    case planning, running, awaitingApproval, replanning, paused, needsUser
    case succeeded
    /// Every step ran, but iOS gave no proof for at least one of them.
    case finishedUnverified
    case failed, cancelled

    public var isTerminal: Bool {
        switch self {
        case .succeeded, .finishedUnverified, .failed, .cancelled: true
        default: false
        }
    }

    public func canMove(to next: TaskPhase) -> Bool {
        if self == next { return true }
        switch self {
        case .planning: return [.running, .needsUser, .failed, .cancelled].contains(next)
        case .running:
            return [
                .awaitingApproval, .replanning, .paused, .needsUser, .succeeded, .finishedUnverified, .failed,
                .cancelled,
            ].contains(next)
        case .awaitingApproval: return [.running, .paused, .needsUser, .failed, .cancelled].contains(next)
        case .replanning: return [.running, .needsUser, .failed, .cancelled].contains(next)
        case .paused, .needsUser: return [.running, .planning, .failed, .cancelled].contains(next)
        case .succeeded, .finishedUnverified, .failed, .cancelled: return false
        }
    }
}

public struct SuccessCriterion: Hashable, Codable, Sendable, Identifiable {
    public enum Check: Hashable, Codable, Sendable {
        /// The step finished and its own verification passed.
        case stepVerified(String)
        /// The step's output has a non-empty value at this path.
        case outputPresent(step: String, path: String)
    }

    public enum Status: String, Codable, Sendable { case open, met, unverified, unmet }

    public let id: String
    public let summary: String
    public let check: Check
    public var status: Status

    public init(id: String, summary: String, check: Check) {
        self.id = id
        self.summary = summary
        self.check = check
        self.status = .open
    }
}

public struct GoalSpec: Hashable, Codable, Sendable {
    public var command: String
    public var language: CommandLanguage
    public var criteria: [SuccessCriterion]

    public init(command: String, language: CommandLanguage, criteria: [SuccessCriterion] = []) {
        self.command = command
        self.language = language
        self.criteria = criteria
    }
}

public struct TaskBudget: Hashable, Codable, Sendable {
    public var maxDuration: TimeInterval
    public var maxSteps: Int
    public var maxAttemptsPerStep: Int
    public var maxReplans: Int
    public var maxTokens: Int
    public var maxParallel: Int

    public init(
        maxDuration: TimeInterval = 600, maxSteps: Int = 24, maxAttemptsPerStep: Int = 3, maxReplans: Int = 2,
        maxTokens: Int = 24_000, maxParallel: Int = 3
    ) {
        self.maxDuration = maxDuration
        self.maxSteps = maxSteps
        self.maxAttemptsPerStep = maxAttemptsPerStep
        self.maxReplans = maxReplans
        self.maxTokens = maxTokens
        self.maxParallel = maxParallel
    }

    public static let standard = TaskBudget()
}

public enum AgentRole: String, Codable, Sendable {
    case orchestrator, planner, vision, executor, verifier, memory
}

/// Typed messages between the logical agents. They share one task record and never talk in circles:
/// each message is written once, in the order the orchestrator asks.
public struct AgentMessage: Hashable, Codable, Sendable, Identifiable {
    public enum Body: Hashable, Codable, Sendable {
        case routed(reason: String)
        case planned(steps: Int)
        case contextFound(items: Int)
        case stepStarted(String)
        case stepFinished(String, StepState)
        case retry(String, attempt: Int, reason: String)
        case alternative(String, toolID: String)
        case replanned(reason: String)
        case corrected(String)
        case approval(String, granted: Bool)
        case verdict(met: Int, total: Int)
        case suspiciousContent(String)
        case note(String)
    }

    public let id: UUID
    public let date: Date
    public let role: AgentRole
    public let body: Body

    public init(role: AgentRole, body: Body, date: Date = Date()) {
        self.id = UUID()
        self.date = date
        self.role = role
        self.body = body
    }
}

/// The whole state of a task. Saved after every change, so a task survives a crash or a restart.
public struct AgentTaskRecord: Hashable, Codable, Sendable, Identifiable {
    public let id: UUID
    public var goal: GoalSpec
    public var graph: TaskGraph
    public private(set) var phase: TaskPhase
    public var budget: TaskBudget
    public var log: [AgentMessage]
    public var createdAt: Date
    public var updatedAt: Date
    public var activeDuration: TimeInterval
    public var replans: Int
    public var tokensUsed: Int
    public var failure: AgentFailure?
    public var isPrivate: Bool

    public init(
        id: UUID = UUID(), goal: GoalSpec, graph: TaskGraph, budget: TaskBudget = .standard,
        createdAt: Date = Date(), isPrivate: Bool = false
    ) {
        self.id = id
        self.goal = goal
        self.graph = graph
        self.phase = .planning
        self.budget = budget
        self.log = []
        self.createdAt = createdAt
        self.updatedAt = createdAt
        self.activeDuration = 0
        self.replans = 0
        self.tokensUsed = 0
        self.isPrivate = isPrivate
    }

    public mutating func move(to next: TaskPhase) throws {
        guard phase.canMove(to: next) else {
            throw AgentFailure(.unknown, "Illegal task transition \(phase.rawValue) to \(next.rawValue)")
        }
        phase = next
        updatedAt = Date()
    }

    public mutating func note(_ role: AgentRole, _ body: AgentMessage.Body) {
        log.append(AgentMessage(role: role, body: body))
        updatedAt = Date()
    }

    /// After a relaunch nothing is running any more. Steps that were in flight go back to pending;
    /// the idempotency ledger decides whether their effect already happened.
    public mutating func prepareForResume() {
        for step in graph.steps where [.running, .verifying, .awaitingApproval].contains(step.state) {
            graph.update(step.id) { $0.state = .pending }
        }
        if !phase.isTerminal { phase = .paused }
    }

    public var finishedSteps: Int { graph.steps.filter { $0.state.isFinished }.count }

    public var allEvidence: [Evidence] {
        graph.steps.flatMap { step -> [Evidence] in
            if case .verified(let evidence) = step.verification { return evidence }
            return step.output?.evidence ?? []
        }
    }
}
