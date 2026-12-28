import AgentCore
import AgentPlanner
import Foundation
import Observability

/// Runs a task graph: permission, approval, execution, proof and recovery for every step.
/// The record is saved after each change, so stopping at any point loses nothing.
public actor TaskEngine {
    public struct Dependencies: Sendable {
        public var tools: any ToolProviding
        public var permissions: any PermissionChecking
        public var approvals: any ApprovalRequesting
        public var ledger: any IdempotencyLedger
        public var checkpoints: any CheckpointStoring
        public var planner: (any Planning)?
        public var metrics: MetricsStore
        /// Also ask before reversible changes such as a new reminder.
        public var confirmsReversible: @Sendable () async -> Bool
        public var sleep: @Sendable (TimeInterval) async throws -> Void

        public init(
            tools: any ToolProviding, permissions: any PermissionChecking, approvals: any ApprovalRequesting, ledger: any IdempotencyLedger,
            checkpoints: any CheckpointStoring, planner: (any Planning)? = nil, metrics: MetricsStore = MetricsStore(),
            confirmsReversible: @escaping @Sendable () async -> Bool = { false },
            sleep: @escaping @Sendable (TimeInterval) async throws -> Void = { try await Task.sleep(nanoseconds: UInt64($0 * 1_000_000_000)) }
        ) {
            self.tools = tools
            self.permissions = permissions
            self.approvals = approvals
            self.ledger = ledger
            self.checkpoints = checkpoints
            self.planner = planner
            self.metrics = metrics
            self.confirmsReversible = confirmsReversible
            self.sleep = sleep
        }
    }

    public typealias Update = @Sendable (AgentTaskRecord) async -> Void

    private struct Live {
        var record: AgentTaskRecord
        var update: Update
        var loops = LoopDetector()
        var wantsPause = false
        var isCancelled = false
        var steps: [String: Task<Void, Never>] = [:]
        /// Steps whose arguments changed while their approval was open.
        var restarted: Set<String> = []
    }

    private let deps: Dependencies
    private let recovery = RecoveryPolicy()
    private let verifier = ResultVerifier()
    private var live: [UUID: Live] = [:]

    public init(_ dependencies: Dependencies) {
        deps = dependencies
    }

    // MARK: Control

    /// Runs until the task ends, pauses or needs the person.
    @discardableResult
    public func run(_ record: AgentTaskRecord, update: @escaping Update = { _ in }) async -> AgentTaskRecord {
        guard live[record.id] == nil, !record.phase.isTerminal else { return record }
        live[record.id] = Live(record: record, update: update)
        let id = record.id
        await withTaskCancellationHandler {
            await loop(id)
        } onCancel: {
            Task { await self.cancel(id) }
        }
        let result = live[id]?.record ?? record
        live[id] = nil
        return result
    }

    /// Stops now: running steps are cancelled and open approvals are refused.
    public func cancel(_ id: UUID) {
        guard live[id] != nil else { return }
        live[id]?.isCancelled = true
        live[id]?.steps.values.forEach { $0.cancel() }
    }

    /// Lets running steps finish, then stops at a checkpoint.
    public func pause(_ id: UUID) { live[id]?.wantsPause = true }

    public func isRunning(_ id: UUID) -> Bool { live[id] != nil }

    /// Changes a running task by the person's correction. A step that waits for approval is asked again
    /// with the new values, because the old question no longer shows what would happen.
    public func correct(_ id: UUID, with utterance: String, now: Date, calendar: Calendar) async -> CorrectionEngine.Outcome {
        guard let current = live[id]?.record else { return .notUnderstood }
        let outcome = CorrectionEngine().apply(utterance, to: current, now: now, calendar: calendar)
        switch outcome {
        case .updated(let updated, let stepID):
            live[id]?.record = updated
            if current.graph.step(stepID)?.state == .awaitingApproval {
                live[id]?.restarted.insert(stepID)
                live[id]?.steps[stepID]?.cancel()
            }
            await save(id)
        case .followUp(let step):
            guard var record = live[id]?.record, (try? record.graph.append(step)) != nil else { return .notUnderstood }
            record.goal.criteria.append(SuccessCriterion(id: "verified-\(step.id)", summary: step.toolID, check: .stepVerified(step.id)))
            record.note(.planner, .corrected(step.id))
            live[id]?.record = record
            await save(id)
        case .notUnderstood:
            break
        }
        return outcome
    }

    /// The person says whether an action with an unknown outcome really happened.
    public func resolveUncertain(_ record: AgentTaskRecord, didHappen: Bool) async throws -> AgentTaskRecord {
        guard live[record.id] == nil, record.phase == .needsUser, let step = record.graph.steps.first(where: { $0.state == .pending && $0.failure != nil })
        else { return record }
        var record = record
        let context = makeContext(record, step, try record.graph.resolvedArguments(for: step))
        if didHappen {
            let evidence = Evidence(kind: .userConfirmation, summary: "Confirmed by the user")
            let output = ToolOutput([:], evidence: [evidence])
            try await deps.ledger.commit(context.idempotencyKey, output: output)
            record.graph.update(step.id) {
                $0.state = .unverified
                $0.output = output
                $0.verification = .unverifiable("Only the user can confirm this")
                $0.finishedAt = Date()
            }
        } else {
            try await deps.ledger.clear(context.idempotencyKey)
            record.graph.update(step.id) { $0.attempts = 0 }
        }
        try await deps.checkpoints.save(record)
        return record
    }

    // MARK: Main loop

    private func loop(_ id: UUID) async {
        let started = Date()
        let earlier = live[id]?.record.activeDuration ?? 0
        await move(id, to: .running)
        while let state = live[id] {
            let record = state.record
            live[id]?.record.activeDuration = earlier + Date().timeIntervalSince(started)
            if state.isCancelled { return await finishCancelled(id) }
            if state.wantsPause { return await move(id, to: .paused) }
            if record.activeDuration > record.budget.maxDuration {
                return await fail(id, AgentFailure(.budgetExceeded, "The task ran longer than \(Int(record.budget.maxDuration)) s"))
            }
            if record.graph.steps.count > record.budget.maxSteps {
                return await fail(id, AgentFailure(.budgetExceeded, "The plan has more than \(record.budget.maxSteps) steps"))
            }
            if record.tokensUsed > record.budget.maxTokens {
                return await fail(id, AgentFailure(.budgetExceeded, "The task used its token budget"))
            }
            let batch = await nextBatch(record)
            if batch.isEmpty {
                if record.phase == .needsUser { return }
                return await finish(id)
            }
            let tasks = batch.map { step in
                let task = Task { await self.perform(step.id, of: id) }
                live[id]?.steps[step.id] = task
                return task
            }
            for task in tasks { await task.value }
            for step in batch { live[id]?.steps[step.id] = nil }
            if live[id]?.record.phase == .needsUser { return }
        }
    }

    /// Several read-only steps together, or a single step that changes something.
    private func nextBatch(_ record: AgentTaskRecord) async -> [TaskStep] {
        let ready = record.graph.readySteps()
        guard let first = ready.first else { return [] }
        var parallel: [TaskStep] = []
        for step in ready {
            if await deps.tools.tool(step.toolID)?.descriptor.canRunInParallel == true { parallel.append(step) }
        }
        return parallel.isEmpty ? [first] : Array(parallel.prefix(max(1, record.budget.maxParallel)))
    }

    // MARK: One step

    private func perform(_ stepID: String, of id: UUID) async {
        guard let record = live[id]?.record, let step = record.graph.step(stepID) else { return }
        let started = Date()
        setStep(id, stepID) {
            $0.state = .running
            $0.attempts += 1
            $0.startedAt = $0.startedAt ?? started
            $0.failure = nil
        }
        note(id, .executor, .stepStarted(stepID))
        await save(id)
        do {
            guard let tool = await deps.tools.tool(step.toolID) else {
                throw AgentFailure(.unsupported, "\(step.toolID) is not available")
            }
            let descriptor = tool.descriptor
            let arguments = try record.graph.resolvedArguments(for: step)
            try descriptor.input.validate(arguments)
            guard live[id]?.loops.allows(step.toolID, arguments) == true else {
                throw AgentFailure(.loopDetected, "\(step.toolID) keeps running with the same input")
            }
            try await requirePermissions(descriptor)

            let context = makeContext(record, step, arguments)
            let output: ToolOutput
            if descriptor.hasSideEffects, let earlier = try await earlierEffect(tool, arguments, context) {
                output = earlier
            } else {
                try await requireApproval(record, step, descriptor, arguments)
                try Task.checkCancellation()
                output = try await execute(tool, arguments, context)
            }
            setStep(id, stepID) {
                $0.state = .verifying
                $0.output = output
            }
            await save(id)
            try await verify(tool, arguments, output, context, id: id)
            if output.trust == .untrusted { flagSuspiciousText(output, step: stepID, id: id) }
            await deps.metrics.recordTool(step.toolID, seconds: Date().timeIntervalSince(started), failed: false)
        } catch {
            await handle(AgentFailure.classify(error), stepID: stepID, id: id, started: started)
        }
        if let state = live[id]?.record.graph.step(stepID)?.state, state.isFinished {
            setStep(id, stepID) { $0.finishedAt = Date() }
            note(id, .executor, .stepFinished(stepID, state))
        }
        await save(id)
    }

    private func makeContext(_ record: AgentTaskRecord, _ step: TaskStep, _ arguments: JSONValue) -> ToolContext {
        let taskID = record.id
        let stepID = step.id
        return ToolContext(
            taskID: taskID, stepID: stepID,
            // The step id is left out, so a new plan that repeats an action finds the one already done.
            idempotencyKey: "\(taskID.uuidString)|\(step.toolID)|\(arguments.canonicalText)", language: record.goal.language.reply,
            report: { text in Task { await self.progress(taskID, stepID, text) } })
    }

    private func progress(_ id: UUID, _ stepID: String, _ text: String) async {
        guard live[id]?.record.graph.step(stepID)?.state == .running else { return }
        setStep(id, stepID) { $0.progressNote = text }
        if let state = live[id] { await state.update(state.record) }
    }

    private func requirePermissions(_ descriptor: ToolDescriptor) async throws {
        for permission in descriptor.permissions {
            var status = await deps.permissions.status(of: permission)
            if status == .notDetermined { status = await deps.permissions.request(permission) }
            guard status.allowsUse else { throw AgentFailure(.permissionDenied, permission.rawValue) }
        }
    }

    private func requireApproval(_ record: AgentTaskRecord, _ step: TaskStep, _ descriptor: ToolDescriptor, _ arguments: JSONValue) async throws {
        let id = record.id
        let confirmsReversible = await deps.confirmsReversible()
        let isTainted = record.graph.usesUntrustedContent(step)
        // Text from outside may never reach the calendar, a message or a file name unseen.
        let isNeeded =
            (descriptor.risk.alwaysNeedsApproval && !descriptor.isConfirmedBySystem)
            || (descriptor.risk == .reversible && (confirmsReversible || (isTainted && !Self.writesOnlyInsideTheApp(descriptor))))
        guard isNeeded else { return }
        setStep(id, step.id) { $0.state = .awaitingApproval }
        await move(id, to: .awaitingApproval)
        let approved = await deps.approvals.requestApproval(
            ApprovalRequest(taskID: id, stepID: step.id, tool: descriptor, arguments: arguments, containsUntrustedContent: isTainted))
        if live[id]?.restarted.contains(step.id) != true { note(id, .orchestrator, .approval(step.id, granted: approved)) }
        await move(id, to: .running)
        guard approved else {
            try Task.checkCancellation()
            throw AgentFailure(.approvalDenied, "You did not approve this action")
        }
        setStep(id, step.id) { $0.state = .running }
        await save(id)
    }

    private static func writesOnlyInsideTheApp(_ descriptor: ToolDescriptor) -> Bool {
        descriptor.category == .documents && descriptor.permissions.isEmpty
    }

    /// The result of an earlier run of the same action, if there was one.
    private func earlierEffect(_ tool: any AgentTool, _ arguments: JSONValue, _ context: ToolContext) async throws -> ToolOutput? {
        switch try await deps.ledger.entry(for: context.idempotencyKey) {
        case nil: return nil
        case .committed(let output): return output
        case .started:
            // The app stopped, or the call timed out, between starting the action and hearing back.
            if let output = await tool.existingEffect(for: arguments, context: context) {
                try await deps.ledger.commit(context.idempotencyKey, output: output)
                return output
            }
            if tool.descriptor.isIdempotent || tool.descriptor.verification == .readBack {
                // The system store was read and the record is not there, so nothing happened.
                try await deps.ledger.clear(context.idempotencyKey)
                return nil
            }
            throw AgentFailure(.uncertainOutcome, "This action may already have happened")
        }
    }

    private func execute(_ tool: any AgentTool, _ arguments: JSONValue, _ context: ToolContext) async throws -> ToolOutput {
        let descriptor = tool.descriptor
        guard descriptor.hasSideEffects else {
            return try await withDeadline(descriptor.timeout) { try await tool.execute(arguments, context: context) }
        }
        try await deps.ledger.markStarted(context.idempotencyKey, at: Date())
        do {
            let output = try await withDeadline(descriptor.timeout) { try await tool.execute(arguments, context: context) }
            try await deps.ledger.commit(context.idempotencyKey, output: output)
            return output
        } catch {
            let failure = AgentFailure.classify(error)
            switch failure.kind {
            case .timeout, .unknown, .cancelled, .network: throw error  // Unknown outcome: the mark stays.
            default:
                try await deps.ledger.clear(context.idempotencyKey)
                throw error
            }
        }
    }

    private func verify(_ tool: any AgentTool, _ arguments: JSONValue, _ output: ToolOutput, _ context: ToolContext, id: UUID) async throws {
        let result = await tool.verify(input: arguments, output: output, context: context)
        setStep(id, context.stepID) { $0.verification = result }
        switch result {
        case .verified: setStep(id, context.stepID) { $0.state = .succeeded }
        case .unverifiable: setStep(id, context.stepID) { $0.state = .unverified }
        case .failed(let reason): throw AgentFailure(.verificationFailed, reason)
        }
        if let tokens = output.value["tokens"]?.intValue { live[id]?.record.tokensUsed += tokens }
    }

    private func flagSuspiciousText(_ output: ToolOutput, step: String, id: UUID) {
        let phrases = PromptGuard.suspiciousPhrases(in: output.value.plainText)
        if let phrase = phrases.first { note(id, .verifier, .suspiciousContent(phrase)) }
    }

    // MARK: Failure

    private func handle(_ failure: AgentFailure, stepID: String, id: UUID, started: Date) async {
        guard let state = live[id], let step = state.record.graph.step(stepID) else { return }
        await deps.metrics.recordTool(step.toolID, seconds: Date().timeIntervalSince(started), failed: failure.kind != .cancelled)
        if state.restarted.contains(stepID) {
            live[id]?.restarted.remove(stepID)
            return setStep(id, stepID) {
                $0.state = .pending
                $0.attempts = 0
            }
        }
        if state.isCancelled || failure.kind == .cancelled {
            live[id]?.isCancelled = true
            return setStep(id, stepID) { $0.state = .cancelled }
        }
        guard let tool = await deps.tools.tool(step.toolID)?.descriptor else {
            return await stop(stepID, id, failure)
        }
        var alternatives: [ToolAlternative] = []
        for alternative in tool.alternatives where await deps.tools.tool(alternative.toolID) != nil { alternatives.append(alternative) }
        let replansLeft = deps.planner == nil ? 0 : state.record.budget.maxReplans - state.record.replans
        let decision = recovery.decide(
            failure, tool: tool, attempts: step.attempts, budget: state.record.budget, replansLeft: replansLeft, usableAlternatives: alternatives)
        switch decision {
        case .retry(let delay):
            note(id, .executor, .retry(stepID, attempt: step.attempts + 1, reason: failure.kind.rawValue))
            setStep(id, stepID) {
                $0.state = .pending
                $0.failure = failure
            }
            try? await deps.sleep(delay)
        case .useAlternative(let alternative):
            let renamed = (step.arguments.objectValue ?? [:]).reduce(into: [String: JSONValue]()) { result, entry in
                if let name = alternative.argumentMap[entry.key] { result[name] = entry.value }
            }
            note(id, .executor, .alternative(stepID, toolID: alternative.toolID))
            setStep(id, stepID) {
                $0.toolID = alternative.toolID
                $0.arguments = .object(renamed)
                $0.state = .pending
                $0.attempts = 0
                $0.failure = failure
            }
        case .replan:
            await replan(stepID, id, failure)
        case .askUser:
            setStep(id, stepID) {
                $0.state = .pending
                $0.failure = failure
            }
            live[id]?.record.failure = failure
            await move(id, to: .needsUser)
        case .giveUp:
            await stop(stepID, id, failure)
        }
    }

    private func replan(_ stepID: String, _ id: UUID, _ failure: AgentFailure) async {
        guard let planner = deps.planner, let record = live[id]?.record else { return await stop(stepID, id, failure) }
        setStep(id, stepID) {
            $0.state = .failed
            $0.failure = failure
        }
        live[id]?.record.replans += 1
        await move(id, to: .replanning)
        let context = PlanningContext(tools: await deps.tools.descriptors())
        do {
            guard let steps = try await planner.replan(record, failure: failure, context: context), var updated = live[id]?.record else {
                throw failure
            }
            try updated.graph.replaceUnfinished(with: steps)
            updated.note(.planner, .replanned(reason: failure.kind.rawValue))
            let current = Set(updated.graph.steps.map(\.id))
            updated.goal.criteria.removeAll {
                if case .stepVerified(let step) = $0.check { return !current.contains(step) }
                return false
            }
            let judged = Set(updated.goal.criteria.map(\.id))
            updated.goal.criteria += Plan.defaultCriteria(for: updated.graph, tools: context.tools).filter { !judged.contains($0.id) }
            live[id]?.record = updated
            await move(id, to: .running)
        } catch {
            await move(id, to: .running)
            await stop(stepID, id, failure)
        }
    }

    private func stop(_ stepID: String, _ id: UUID, _ failure: AgentFailure) async {
        setStep(id, stepID) {
            $0.state = .failed
            $0.failure = failure
        }
        live[id]?.record.graph.blockDependents()
        live[id]?.record.failure = failure
    }

    // MARK: Ending

    private func finish(_ id: UUID) async {
        guard var record = live[id]?.record else { return }
        record.goal.criteria = verifier.judge(record)
        let met = record.goal.criteria.filter { $0.status == .met }.count
        record.note(.verifier, .verdict(met: met, total: record.goal.criteria.count))
        let phase = verifier.finalPhase(record)
        if phase != .failed { record.failure = nil }
        live[id]?.record = record
        await deps.metrics.recordTask(seconds: record.activeDuration)
        await move(id, to: phase)
    }

    private func finishCancelled(_ id: UUID) async {
        for step in live[id]?.record.graph.steps ?? [] where !step.state.isFinished { setStep(id, step.id) { $0.state = .cancelled } }
        await move(id, to: .cancelled)
    }

    private func fail(_ id: UUID, _ failure: AgentFailure) async {
        live[id]?.record.failure = failure
        for step in live[id]?.record.graph.steps ?? [] where !step.state.isFinished { setStep(id, step.id) { $0.state = .skipped } }
        await move(id, to: .failed)
    }

    // MARK: Record

    private func setStep(_ id: UUID, _ stepID: String, _ change: (inout TaskStep) -> Void) { live[id]?.record.graph.update(stepID, change) }

    private func note(_ id: UUID, _ role: AgentRole, _ body: AgentMessage.Body) { live[id]?.record.note(role, body) }

    private func move(_ id: UUID, to phase: TaskPhase) async {
        guard var record = live[id]?.record else { return }
        do {
            try record.move(to: phase)
            live[id]?.record = record
        } catch {
            Log.error(.agent, "\(error)")
        }
        await save(id)
    }

    private func save(_ id: UUID) async {
        guard let state = live[id] else { return }
        do {
            try await deps.checkpoints.save(state.record)
        } catch {
            Log.error(.storage, "Checkpoint failed: \(error)")
        }
        await state.update(state.record)
    }
}

extension TaskGraph {
    mutating func append(_ step: TaskStep) throws { self = try TaskGraph(steps + [step]) }
}
