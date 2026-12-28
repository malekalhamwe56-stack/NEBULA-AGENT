import AgentCore
import Foundation

public enum ModelChoice: Hashable, Codable, Sendable {
    case automatic
    case tier(ModelTier)
    case model(String)
}

public struct ModelCandidate: Hashable, Sendable {
    public let model: ModelDescriptor
    public let verdict: CompatibilityVerdict
    public let isLoaded: Bool
    /// Median time to first token, measured on this phone.
    public let latency: TimeInterval?

    public init(model: ModelDescriptor, verdict: CompatibilityVerdict, isLoaded: Bool = false, latency: TimeInterval? = nil) {
        self.model = model
        self.verdict = verdict
        self.isLoaded = isLoaded
        self.latency = latency
    }
}

public enum RoutingReason: String, Codable, Sendable {
    case matchesTask, chosenByUser, alreadyLoaded, savingEnergy, coolingDown, onlyOneAvailable, fasterForSimpleTask
}

public struct RoutingDecision: Hashable, Sendable {
    public let model: ModelDescriptor
    public let reason: RoutingReason
    public let maxTokens: Int
    public let contextTokens: Int
}

/// Picks a model with plain rules. No model decides which model runs.
public struct ModelRouter: Sendable {
    public init() {}

    public func route(
        need: ReasoningNeed, language: CommandLanguage, needsVision: Bool, choice: ModelChoice, candidates: [ModelCandidate],
        resources: ResourceSnapshot, requestedTokens: Int
    ) -> RoutingDecision? {
        let policy = ResourcePolicy(resources)
        guard policy.maxTokens > 0 else { return nil }
        let eligible = candidates.filter { candidate in
            candidate.verdict.canRun && (!needsVision || candidate.model.capabilities.contains(.vision))
                && (language == .english || candidate.model.speaksArabic)
        }.sorted { ($0.model.tier, $0.model.downloadBytes) < ($1.model.tier, $1.model.downloadBytes) }
        guard let smallest = eligible.first, let largest = eligible.last else { return nil }

        func decide(_ candidate: ModelCandidate, _ reason: RoutingReason) -> RoutingDecision {
            RoutingDecision(
                model: candidate.model, reason: reason, maxTokens: min(requestedTokens, policy.maxTokens),
                contextTokens: CompatibilityChecker().contextLimit(
                    candidate.model, available: resources.availableMemory, ceiling: policy.contextCeiling))
        }

        if case .model(let id) = choice, let picked = eligible.first(where: { $0.model.id == id }) { return decide(picked, .chosenByUser) }
        if eligible.count == 1 { return decide(smallest, .onlyOneAvailable) }
        if resources.thermal >= .serious { return decide(smallest, .coolingDown) }

        var wanted: ModelTier =
            switch need {
            case .light: .fast
            case .standard: .balanced
            case .deep: .quality
            }
        if case .tier(let tier) = choice { wanted = tier }
        var reason: RoutingReason = if case .tier = choice { .chosenByUser } else { .matchesTask }
        if resources.shouldSaveEnergy, reason != .chosenByUser, wanted > .fast {
            wanted = wanted == .quality ? .balanced : .fast
            reason = .savingEnergy
        }

        // Swapping models costs seconds, so a loaded one that is good enough stays.
        if reason != .chosenByUser, let loaded = eligible.first(where: \.isLoaded), loaded.model.tier >= wanted, need < .deep || loaded.model.tier == wanted {
            let isSlow = need == .light && (loaded.latency ?? 0) > 6
            if !isSlow || loaded.model.id == smallest.model.id { return decide(loaded, .alreadyLoaded) }
            return decide(smallest, .fasterForSimpleTask)
        }
        let pick = eligible.last { $0.model.tier <= wanted } ?? smallest
        return decide(need == .deep && pick.model.tier < wanted && reason == .matchesTask ? largest : pick, reason)
    }
}
