import AgentCore
import AgentMemory
import AgentPlanner
import Foundation
import ModelRuntime
import Observability

public struct UserCommand: Sendable {
    public var text: String
    public var attachments: [Attachment]
    public var conversation: Conversation
    /// Nothing from a private session is written to disk or read into memory.
    public var isPrivate: Bool

    public init(text: String, attachments: [Attachment] = [], conversation: Conversation, isPrivate: Bool = false) {
        self.text = text
        self.attachments = attachments
        self.conversation = conversation
        self.isPrivate = isPrivate
    }
}

public enum AgentReply: Sendable {
    /// A plan that is ready to run.
    case task(AgentTaskRecord)
    case answer(AsyncThrowingStream<TextEvent, any Error>)
    case question(String)
    case needsDetail(toolID: String, missing: [String])
    case unsupported(UnsupportedRequest)
    /// The command needs a language model and none is installed that can do it.
    case needsModel(CommandLanguage)
    case workflowSaved(Workflow)
    case workflowBlocked(Workflow, [Workflow.Condition])
    case workflowNeedsInput(Workflow, [Workflow.Input])
}

/// The central coordinator. Planner, executor, verifier, vision and memory are roles that it calls in
/// a fixed order; they share one model runtime and one task record.
public actor Orchestrator {
    private let tools: any ToolProviding
    private let generator: any TextGenerating
    private let memory: MemoryStore
    private let workflows: WorkflowStore
    private let rules = DeterministicPlanner()
    private let modelPlanner: ModelPlanner
    private let isOnline: @Sendable () async -> Bool

    public init(
        tools: any ToolProviding, generator: any TextGenerating, memory: MemoryStore, workflows: WorkflowStore,
        isOnline: @escaping @Sendable () async -> Bool = { true }
    ) {
        self.tools = tools
        self.generator = generator
        self.memory = memory
        self.workflows = workflows
        self.isOnline = isOnline
        modelPlanner = ModelPlanner(generator: generator)
    }

    public func respond(to command: UserCommand, now: Date = Date(), calendar: Calendar = .current) async throws -> AgentReply {
        let text = command.text.trimmingCharacters(in: .whitespacesAndNewlines)
        if let reply = try await handleWorkflow(text, command, now: now, calendar: calendar) { return reply }

        let profile = CommandProfile.judge(text, attachments: command.attachments)
        let descriptors = await tools.descriptors()
        var context = PlanningContext(tools: descriptors, attachments: command.attachments, now: now, calendar: calendar)

        // Rules first: instant, offline, and they cover everyday commands.
        switch try await rules.plan(text, context: context) {
        case .plan(let plan):
            // Better to say so now than to read every file and fail at the last step.
            if plan.graph.steps.contains(where: { $0.toolID == ToolID.textAnalyze }),
                await !generator.canGenerate(TextRequest(turns: [], need: .deep, language: profile.language))
            {
                return .needsModel(profile.language)
            }
            return .task(makeRecord(plan, command, now, reason: "rules"))
        case .needsDetail(let toolID, let missing): return .needsDetail(toolID: toolID, missing: missing)
        case .unsupported(let request): return .unsupported(request)
        case .question(let question): return .question(question)
        case .conversation: break
        }

        let memories = command.isPrivate ? [] : ((try? await memory.search(text, limit: 4)) ?? []).map(\.text)
        if profile.kind != .conversation {
            let probe = TextRequest(turns: [], need: .deep, language: profile.language)
            guard await generator.canGenerate(probe) else { return .needsModel(profile.language) }
            context.memories = memories
            switch try await modelPlanner.plan(text, context: context) {
            case .plan(let plan): return .task(makeRecord(plan, command, now, reason: "model", contextItems: memories.count))
            case .question(let question): return .question(question)
            case .needsDetail(let toolID, let missing): return .needsDetail(toolID: toolID, missing: missing)
            case .unsupported(let request): return .unsupported(request)
            case .conversation: break
            }
        }
        return try await answer(text, command, profile, memories: memories, now: now, calendar: calendar)
    }

    private func makeRecord(_ plan: Plan, _ command: UserCommand, _ now: Date, reason: String, contextItems: Int = 0) -> AgentTaskRecord {
        var record = AgentTaskRecord(goal: plan.goal, graph: plan.graph, createdAt: now, isPrivate: command.isPrivate)
        record.tokensUsed = plan.tokensUsed
        record.note(.orchestrator, .routed(reason: reason))
        if contextItems > 0 { record.note(.memory, .contextFound(items: contextItems)) }
        record.note(.planner, .planned(steps: plan.graph.steps.count))
        return record
    }

    // MARK: Workflows

    private func handleWorkflow(_ text: String, _ command: UserCommand, now: Date, calendar: Calendar) async throws -> AgentReply? {
        if let definition = WorkflowLearner.definition(in: text) {
            let context = PlanningContext(tools: await tools.descriptors(), now: now, calendar: calendar)
            guard case .plan(let plan) = try await rules.plan(definition.action, context: context) else { return nil }
            var record = AgentTaskRecord(goal: plan.goal, graph: plan.graph, createdAt: now)
            for step in record.graph.steps { record.graph.update(step.id) { $0.state = .succeeded } }
            try record.move(to: .running)
            try record.move(to: .succeeded)
            let workflow = try WorkflowLearner.learn(from: record, name: definition.trigger, trigger: definition.trigger, calendar: calendar)
            try await workflows.save(workflow)
            return .workflowSaved(workflow)
        }
        guard let workflow = try await workflows.match(text) else { return nil }
        return try await start(workflow, inputs: [:], isPrivate: command.isPrivate, now: now, calendar: calendar)
    }

    public func start(
        _ workflow: Workflow, inputs: [String: String], isPrivate: Bool = false, now: Date = Date(), calendar: Calendar = .current
    ) async throws -> AgentReply {
        let missing = workflow.inputs.filter { inputs[$0.id, default: ""].isEmpty }
        guard missing.isEmpty else { return .workflowNeedsInput(workflow, missing) }
        let unmet = workflow.unmetConditions(now: now, calendar: calendar, isOnline: await isOnline())
        guard unmet.isEmpty else { return .workflowBlocked(workflow, unmet) }
        let graph = try workflow.makeGraph(inputs: inputs, now: now, calendar: calendar)
        let goal = GoalSpec(
            command: workflow.name, language: LanguageDetector.detect(workflow.name),
            criteria: Plan.defaultCriteria(for: graph, tools: await tools.descriptors()))
        var record = AgentTaskRecord(goal: goal, graph: graph, createdAt: now, isPrivate: isPrivate)
        record.note(.orchestrator, .routed(reason: "workflow"))
        record.note(.planner, .planned(steps: graph.steps.count))
        return .task(record)
    }

    // MARK: Conversation

    private func answer(
        _ text: String, _ command: UserCommand, _ profile: CommandProfile, memories: [String], now: Date, calendar: Calendar
    ) async throws -> AgentReply {
        var system = """
            You are Nebula, a private assistant that runs on the user's iPhone. Answer briefly and plainly. \
            Reply in \(profile.language.reply == .arabic ? "Arabic; match the user's dialect" : "English"). \
            Today is \(ISODate.string(now, timeZone: calendar.timeZone).prefix(10)). You cannot browse or act in this reply. \
            If you do not know something, say so. Never claim to have done anything.
            """
        if !memories.isEmpty { system += "\nThe user told you before:\n" + memories.map { "- \($0)" }.joined(separator: "\n") }
        if let summary = command.conversation.summary { system += "\nEarlier in this conversation: \(summary)" }
        let turns = [ChatTurn(.system, system)] + command.conversation.recentTurns(tokenBudget: 1800) + [ChatTurn(.user, text)]
        let request = TextRequest(
            turns: turns, need: profile.need, language: profile.language, maxTokens: 700, temperature: 0.5,
            conversationID: command.conversation.id)
        guard await generator.canGenerate(request) else { return .needsModel(profile.language) }
        return .answer(try await generator.generate(request))
    }

    /// Shortens a long conversation into a few sentences, so old turns can leave the context window.
    public func summarize(_ conversation: Conversation) async -> String? {
        let old = conversation.messages.dropLast(6)
        guard conversation.messages.count > 14, let sample = old.last else { return nil }
        let transcript = old.map { "\($0.author.rawValue): \($0.text)" }.joined(separator: "\n")
        let language = LanguageDetector.detect(sample.text)
        let request = TextRequest(
            turns: [
                ChatTurn(.system, "Summarize the conversation in at most five short sentences. Keep names, dates and decisions."),
                ChatTurn(.user, String(((conversation.summary.map { $0 + "\n" } ?? "") + transcript).suffix(6000))),
            ], need: .light, language: language, maxTokens: 220, temperature: 0.2)
        guard await generator.canGenerate(request), let summary = try? await generator.complete(request).text else { return nil }
        let trimmed = summary.trimmingCharacters(in: .whitespacesAndNewlines)
        return trimmed.isEmpty ? nil : trimmed
    }
}
