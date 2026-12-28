import AgentCore
import Foundation
import Observability

public struct GenerationRequest: Sendable {
    public var turns: [ChatTurn]
    public var maxTokens: Int
    public var contextTokens: Int
    public var temperature: Double
    public var imageURL: URL?
    public var imageMaxDimension: Int
    public var conversationID: UUID?

    public init(
        turns: [ChatTurn], maxTokens: Int, contextTokens: Int, temperature: Double, imageURL: URL? = nil, imageMaxDimension: Int = 1024,
        conversationID: UUID? = nil
    ) {
        self.turns = turns
        self.maxTokens = maxTokens
        self.contextTokens = contextTokens
        self.temperature = temperature
        self.imageURL = imageURL
        self.imageMaxDimension = imageMaxDimension
        self.conversationID = conversationID
    }
}

public enum GenerationEvent: Sendable, Hashable {
    case text(String)
    case finished(promptTokens: Int, generatedTokens: Int, tokensPerSecond: Double, peakMemory: Int?)
}

public protocol LoadedModel: Sendable {
    func generate(_ request: GenerationRequest) async throws -> AsyncThrowingStream<GenerationEvent, any Error>
    func unload() async
}

public enum BackendAvailability: Hashable, Sendable {
    case available
    case unavailable(String)
}

/// A new inference engine only has to implement this.
public protocol InferenceBackend: Sendable {
    var id: BackendID { get }
    func availability() async -> BackendAvailability
    func load(_ model: ModelDescriptor, directory: URL?) async throws -> any LoadedModel
}

/// One shared runtime for every agent role. At most one large model is in memory, and one answer
/// is generated at a time.
public actor ModelRuntime {
    public struct Status: Hashable, Sendable {
        public var loadedModelID: String?
        public var isLoading = false
        public var isGenerating = false

        public init() {}
    }

    private struct Resident {
        let model: ModelDescriptor
        let instance: any LoadedModel
    }

    private let backends: [BackendID: any InferenceBackend]
    private let monitor: any ResourceMonitoring
    private let metrics: MetricsStore
    private let directory: @Sendable (String) async -> URL?
    private var resident: Resident?
    private var isBusy = false
    private var queue: [CheckedContinuation<Void, Never>] = []
    private var idleTask: Task<Void, Never>?
    private var generation: Task<Void, Never>?
    /// Set when the system, not the person, stops an answer. A task may then try again later.
    private var isInterrupted = false
    public private(set) var status = Status()

    public init(
        backends: [any InferenceBackend], monitor: any ResourceMonitoring, metrics: MetricsStore,
        directory: @escaping @Sendable (String) async -> URL?
    ) {
        self.backends = Dictionary(backends.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
        self.monitor = monitor
        self.metrics = metrics
        self.directory = directory
    }

    public func availability(of model: ModelDescriptor) async -> BackendAvailability {
        await backends[model.backend]?.availability() ?? .unavailable("No runtime for \(model.backend.rawValue)")
    }

    public func generate(_ request: GenerationRequest, with model: ModelDescriptor, timeout: TimeInterval = 240) async throws
        -> AsyncThrowingStream<TextEvent, any Error>
    {
        await acquire()
        do {
            try Task.checkCancellation()
            let instance = try await residentInstance(for: model)
            let started = Date()
            let source = try await instance.generate(request)
            status.isGenerating = true
            let (stream, continuation) = AsyncThrowingStream<TextEvent, any Error>.makeStream()
            let work = Task {
                await self.pump(source, model: model, started: started, timeout: timeout, into: continuation)
                self.finishGeneration()
            }
            generation = work
            continuation.onTermination = { _ in work.cancel() }
            return stream
        } catch {
            release()
            throw error
        }
    }

    /// Loads ahead of time. Changes nothing outside memory, so it is safe to do on a guess.
    public func prewarm(_ model: ModelDescriptor) async {
        guard ResourcePolicy(await monitor.snapshot()).allowsPrewarm, !isBusy, resident?.model.id != model.id else { return }
        await acquire()
        _ = try? await residentInstance(for: model)
        release()
        await scheduleIdleUnload()
    }

    /// Frees the model. During a memory warning a running answer is stopped first: losing an answer
    /// is better than iOS ending the app.
    public func unload(stoppingGeneration: Bool) async {
        if stoppingGeneration {
            isInterrupted = generation != nil
            generation?.cancel()
        } else if isBusy {
            return
        }
        await acquire()
        await dropResident()
        release()
    }

    // MARK: Loading

    private func residentInstance(for model: ModelDescriptor) async throws -> any LoadedModel {
        idleTask?.cancel()
        if let resident, resident.model.id == model.id { return resident.instance }
        guard let backend = backends[model.backend] else { throw AgentFailure(.unsupported, "No runtime for \(model.name)") }
        if case .unavailable(let reason) = await backend.availability() { throw AgentFailure(.unsupported, reason) }
        // The old model leaves before the new one arrives, so both are never in memory together.
        await dropResident()
        let folder = await directory(model.id)
        if !model.isSystemModel {
            guard folder != nil else { throw AgentFailure(.notFound, "\(model.name) is not installed") }
            let available = await monitor.snapshot().availableMemory
            if CompatibilityChecker().verdict(model, available: available, contextTokens: 1024) == .tooLarge {
                throw AgentFailure(.resourceExhausted, "\(model.name) does not fit in the memory that is free now")
            }
        }
        status.isLoading = true
        defer { status.isLoading = false }
        let started = Date()
        let instance = try await Signpost.measure("model.load") { try await backend.load(model, directory: folder) }
        await metrics.recordLoad(modelID: model.id, seconds: Date().timeIntervalSince(started))
        resident = Resident(model: model, instance: instance)
        status.loadedModelID = model.id
        return instance
    }

    private func dropResident() async {
        guard let old = resident else { return }
        resident = nil
        status.loadedModelID = nil
        await old.instance.unload()
    }

    private func scheduleIdleUnload() async {
        let delay = ResourcePolicy(await monitor.snapshot()).idleUnloadSeconds
        idleTask?.cancel()
        idleTask = Task {
            try? await Task.sleep(nanoseconds: UInt64(delay * 1_000_000_000))
            guard !Task.isCancelled else { return }
            await self.unload(stoppingGeneration: false)
        }
    }

    // MARK: Generating

    private func pump(
        _ source: AsyncThrowingStream<GenerationEvent, any Error>, model: ModelDescriptor, started: Date, timeout: TimeInterval,
        into continuation: AsyncThrowingStream<TextEvent, any Error>.Continuation
    ) async {
        var firstToken: TimeInterval?
        do {
            for try await event in source {
                try Task.checkCancellation()
                if Date().timeIntervalSince(started) > timeout { throw AgentFailure(.timeout, "The model took too long") }
                switch event {
                case .text(let text):
                    if firstToken == nil { firstToken = Date().timeIntervalSince(started) }
                    continuation.yield(.text(text))
                case .finished(let prompt, let generated, let speed, let peak):
                    let thermal = await monitor.snapshot().thermal.name
                    await metrics.record(
                        GenerationMetrics(
                            modelID: model.id, timeToFirstToken: firstToken ?? Date().timeIntervalSince(started), tokensPerSecond: speed,
                            promptTokens: prompt, generatedTokens: generated, peakMemory: peak, thermal: thermal))
                    continuation.yield(.finished(tokens: prompt + generated))
                }
            }
            // A cancelled stream simply ends. Without this check half an answer would pass for a whole one.
            try Task.checkCancellation()
            continuation.finish()
        } catch {
            continuation.finish(throwing: isInterrupted ? AgentFailure(.resourceExhausted, "iOS needed the memory or the app left the screen") : error)
        }
    }

    private func finishGeneration() {
        isInterrupted = false
        status.isGenerating = false
        generation = nil
        release()
        Task { await self.scheduleIdleUnload() }
    }

    // MARK: One at a time

    private func acquire() async {
        guard isBusy else {
            isBusy = true
            return
        }
        await withCheckedContinuation { queue.append($0) }
    }

    /// Hands the slot straight to the next in line, so nobody can slip in between.
    private func release() {
        if queue.isEmpty { isBusy = false } else { queue.removeFirst().resume() }
    }
}

/// What the agent sees: text in, text out. Picks the model, trims the context and reports the choice.
public actor RoutedGenerator: TextGenerating {
    private let runtime: ModelRuntime
    private let library: ModelLibrary
    private let monitor: any ResourceMonitoring
    private let metrics: MetricsStore
    private var choice: ModelChoice = .automatic
    private var usesSystemModel = true
    private let onRoute: @Sendable (RoutingDecision) -> Void

    public init(
        runtime: ModelRuntime, library: ModelLibrary, monitor: any ResourceMonitoring, metrics: MetricsStore,
        onRoute: @escaping @Sendable (RoutingDecision) -> Void = { _ in }
    ) {
        self.runtime = runtime
        self.library = library
        self.monitor = monitor
        self.metrics = metrics
        self.onRoute = onRoute
    }

    public func configure(choice: ModelChoice, usesSystemModel: Bool) {
        self.choice = choice
        self.usesSystemModel = usesSystemModel
    }

    public func canGenerate(_ request: TextRequest) async -> Bool { await decision(for: request) != nil }

    public func decision(for request: TextRequest) async -> RoutingDecision? {
        var resources = await monitor.snapshot()
        let loaded = await runtime.status.loadedModelID
        let installed = await library.installedModels()
        // Memory held by the resident model comes back when it is swapped out.
        if let loaded, let model = installed.first(where: { $0.id == loaded }), let free = resources.availableMemory {
            resources.availableMemory = free + MemoryEstimate(model, contextTokens: 0).total
        }
        var candidates: [ModelCandidate] = []
        if usesSystemModel, await runtime.availability(of: ModelCatalog.system) == .available {
            candidates.append(await candidate(ModelCatalog.system, resources, loaded, request))
        }
        for model in installed where await runtime.availability(of: model) == .available {
            candidates.append(await candidate(model, resources, loaded, request))
        }
        return ModelRouter().route(
            need: request.need, language: request.language, needsVision: request.imageURL != nil, choice: choice, candidates: candidates,
            resources: resources, requestedTokens: request.maxTokens)
    }

    private func candidate(_ model: ModelDescriptor, _ resources: ResourceSnapshot, _ loaded: String?, _ request: TextRequest) async -> ModelCandidate {
        ModelCandidate(
            model: model,
            verdict: CompatibilityChecker().verdict(
                model, available: resources.availableMemory, contextTokens: 2048, withImage: request.imageURL != nil),
            isLoaded: loaded == model.id, latency: await metrics.latency(of: model.id))
    }

    public func generate(_ request: TextRequest) async throws -> AsyncThrowingStream<TextEvent, any Error> {
        guard let decision = await decision(for: request) else {
            throw AgentFailure(.resourceExhausted, "No installed model can answer this right now")
        }
        onRoute(decision)
        let policy = ResourcePolicy(await monitor.snapshot())
        return try await runtime.generate(
            GenerationRequest(
                turns: Self.trim(request.turns, toTokens: decision.contextTokens - decision.maxTokens), maxTokens: decision.maxTokens,
                contextTokens: decision.contextTokens, temperature: request.temperature, imageURL: request.imageURL,
                imageMaxDimension: policy.imageMaxDimension, conversationID: request.conversationID),
            with: decision.model)
    }

    /// Loads the model that a next command would most likely use.
    public func prewarm(language: CommandLanguage) async {
        guard let decision = await decision(for: TextRequest(turns: [], need: .standard, language: language)) else { return }
        await runtime.prewarm(decision.model)
    }

    /// Keeps the system turn and the newest turns. Three characters per token is cautious for Arabic.
    static func trim(_ turns: [ChatTurn], toTokens limit: Int) -> [ChatTurn] {
        var budget = max(256, limit) * 3
        let system = turns.filter { $0.role == .system }
        budget -= system.reduce(0) { $0 + $1.text.count }
        var kept: [ChatTurn] = []
        for turn in turns.reversed() where turn.role != .system {
            if kept.isEmpty {
                // The newest turn always stays, shortened in the middle if it alone is too long.
                kept.append(ChatTurn(turn.role, shorten(turn.text, to: max(600, budget))))
            } else if turn.text.count <= budget {
                kept.append(turn)
            } else {
                break
            }
            budget -= turn.text.count
        }
        return system + kept.reversed()
    }

    private static func shorten(_ text: String, to limit: Int) -> String {
        guard text.count > limit else { return text }
        let half = limit / 2
        return "\(text.prefix(half))\n[…]\n\(text.suffix(half))"
    }
}
