#if os(iOS)
import AgentCore
import AgentExecutor
import AgentMemory
import AgentPlanner
import Foundation
import ModelRuntime
import Observation
import PermissionManager
import Persistence
import UniformTypeIdentifiers
import VoiceEngine

/// The conversation on screen and the tasks behind it.
@MainActor
@Observable
final class AgentSession {
    enum Notice: Equatable {
        case needsModel(CommandLanguage)
        case unsupported(UnsupportedRequest)
        case error(String)
    }

    var draft = ""
    private(set) var conversation = Conversation()
    private(set) var history: [Conversation] = []
    private(set) var tasks: [AgentTaskRecord] = []
    private(set) var attachments: [Attachment] = []
    private(set) var isThinking = false
    private(set) var notice: Notice?
    /// The task shown full screen.
    var focusedTaskID: UUID?
    private(set) var pendingWorkflow: (workflow: Workflow, inputs: [Workflow.Input])?

    @ObservationIgnored private let orchestrator: Orchestrator
    @ObservationIgnored private let engine: TaskEngine
    @ObservationIgnored private let checkpoints: CheckpointStore
    @ObservationIgnored private let ledger: LedgerStore
    @ObservationIgnored private let conversations: ConversationStore
    @ObservationIgnored private let generator: RoutedGenerator
    @ObservationIgnored private let approvals: ApprovalCenter
    @ObservationIgnored private let voice: VoiceEngine
    @ObservationIgnored private let settings: AppSettings
    @ObservationIgnored private var answering: Task<Void, Never>?
    @ObservationIgnored private var parked: Set<UUID> = []
    /// What a short answer such as "tomorrow at five" completes.
    @ObservationIgnored private var openQuestion: String?
    /// Finishes once the tools are registered. A command typed during a cold start waits for it
    /// instead of being told that nothing can handle it.
    @ObservationIgnored var untilReady: () async -> Void = {}

    init(
        orchestrator: Orchestrator, engine: TaskEngine, checkpoints: CheckpointStore, ledger: LedgerStore, conversations: ConversationStore, generator: RoutedGenerator,
        approvals: ApprovalCenter, voice: VoiceEngine, settings: AppSettings
    ) {
        self.orchestrator = orchestrator
        self.engine = engine
        self.checkpoints = checkpoints
        self.ledger = ledger
        self.conversations = conversations
        self.generator = generator
        self.approvals = approvals
        self.voice = voice
        self.settings = settings
        voice.onFinal = { [weak self] text in self?.send(text, spoken: true) }
        voice.onBargeIn = { [weak self] in
            guard let self else { return }
            answering?.cancel()
            voice.startListening(self.settings.values.voiceLanguage)
        }
    }

    var activeTasks: [AgentTaskRecord] { tasks.filter { !$0.phase.isTerminal } }
    var isBusy: Bool { isThinking || tasks.contains { [.planning, .running, .awaitingApproval, .replanning].contains($0.phase) } }

    // MARK: Start and history

    func restore() async {
        history = (try? await conversations.all()) ?? []
        for var record in (try? await checkpoints.all()) ?? [] where !tasks.contains(where: { $0.id == record.id }) {
            if !record.phase.isTerminal {
                record.prepareForResume()
                try? await checkpoints.save(record)
            }
            tasks.append(record)
        }
    }

    func newConversation() {
        answering?.cancel()
        voice.stopSpeaking()
        conversation = Conversation()
        notice = nil
        openQuestion = nil
        attachments = []
    }

    func open(_ old: Conversation) {
        newConversation()
        conversation = old
    }

    func deleteConversation(_ id: UUID) async {
        try? await conversations.delete(id)
        history.removeAll { $0.id == id }
        if conversation.id == id { newConversation() }
    }

    func deleteTask(_ id: UUID) async {
        await engine.cancel(id)
        try? await checkpoints.delete(id)
        try? await ledger.forget(task: id)
        tasks.removeAll { $0.id == id }
    }

    func setPrivate(_ isPrivate: Bool) {
        settings.isPrivate = isPrivate
        newConversation()
    }

    // MARK: Attachments

    /// Copies the file into the app, because access to the original ends when iOS says so.
    func attach(_ url: URL) async {
        let scoped = url.startAccessingSecurityScopedResource()
        defer { if scoped { url.stopAccessingSecurityScopedResource() } }
        let folder = URL.temporaryDirectory.appending(path: "Attachments/\(UUID().uuidString)")
        let copy = folder.appending(path: url.lastPathComponent)
        do {
            try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
            try FileManager.default.copyItem(at: url, to: copy)
        } catch {
            notice = .error(settings.strings("attach.failed", url.lastPathComponent))
            return
        }
        let isImage = UTType(filenameExtension: url.pathExtension)?.conforms(to: .image) == true
        attachments.append(Attachment(id: UUID().uuidString, name: url.lastPathComponent, kind: isImage ? .image : .document, url: copy))
    }

    func removeAttachment(_ id: String) { attachments.removeAll { $0.id == id } }

    // MARK: Commands

    func send(_ text: String, spoken: Bool = false) {
        let text = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty else { return }
        draft = ""
        notice = nil
        voice.stopSpeaking()
        answering?.cancel()
        say(.user, text)
        answering = Task { await respond(to: text, spoken: spoken) }
    }

    /// Stops everything at once: the answer, the voice, open questions and all running tasks.
    func stopAll() {
        answering?.cancel()
        voice.stop()
        approvals.denyAll()
        isThinking = false
        for task in activeTasks {
            let id = task.id
            Task {
                if await engine.isRunning(id) { await engine.cancel(id) } else { await finishIdle(id) }
            }
        }
    }

    private func respond(to text: String, spoken: Bool) async {
        isThinking = true
        defer { isThinking = false }
        await untilReady()
        if CorrectionSplitter.isCorrection(text), await correct(text, spoken: spoken) { return }
        let command = openQuestion.map { "\($0) \(text)" } ?? text
        openQuestion = nil
        let files = attachments
        attachments = []
        do {
            var past = conversation
            past.messages.removeLast()
            let request = UserCommand(text: command, attachments: files, conversation: past, isPrivate: settings.isPrivate)
            try await handle(await orchestrator.respond(to: request), command: command, spoken: spoken)
        } catch {
            let failure = AgentFailure.classify(error)
            guard failure.kind != .cancelled else { return }
            notice = .error(TaskNarrator(t: settings.strings).failure(failure))
        }
    }

    private func handle(_ reply: AgentReply, command: String, spoken: Bool) async throws {
        let t = Strings(LanguageDetector.detect(command))
        switch reply {
        case .task(let record): start(record, spoken: spoken)
        case .answer(let stream): try await deliver(stream, spoken: spoken)
        case .question(let question):
            openQuestion = command
            answer(question, spoken: spoken)
        case .needsDetail(let toolID, let missing):
            openQuestion = command
            let names = missing.map { t.optional("ask.\($0)") ?? $0 }
            answer(t("ask.detail", TaskNarrator(t: t).toolName(toolID), names.joined(separator: t.language == .arabic ? " و" : " and ")), spoken: spoken)
        case .unsupported(let request):
            notice = .unsupported(request)
            answer("\(t("unsupported.\(request.rawValue)"))\n\n\(t("unsupported.\(request.rawValue).instead"))", spoken: spoken)
        case .needsModel(let language):
            notice = .needsModel(language)
            answer(t("needs.model"), spoken: spoken)
        case .workflowSaved(let workflow): answer(t("workflow.saved", workflow.triggers.first ?? workflow.name), spoken: spoken)
        case .workflowBlocked(let workflow, _): answer(t("workflow.blocked", workflow.name), spoken: spoken)
        case .workflowNeedsInput(let workflow, let inputs): pendingWorkflow = (workflow, inputs)
        }
    }

    func run(_ workflow: Workflow, inputs: [String: String] = [:]) async {
        pendingWorkflow = nil
        await untilReady()
        do {
            try await handle(await orchestrator.start(workflow, inputs: inputs, isPrivate: settings.isPrivate), command: workflow.name, spoken: false)
        } catch { notice = .error(TaskNarrator(t: settings.strings).failure(AgentFailure.classify(error))) }
    }

    func dismissWorkflowInput() { pendingWorkflow = nil }

    // MARK: Answers

    private func say(_ author: ConversationMessage.Author, _ text: String, taskID: UUID? = nil) {
        conversation.messages.append(ConversationMessage(author: author, text: text, taskID: taskID))
        conversation.updatedAt = Date()
        persist()
    }

    private func answer(_ text: String, spoken: Bool, taskID: UUID? = nil) {
        say(.agent, text, taskID: taskID)
        guard spoken, settings.values.speaksAnswers else { return }
        var chunker = SentenceChunker()
        for sentence in chunker.append(text) + [chunker.finish()].compactMap({ $0 }) { voice.speak(sentence) }
        voice.finishSpeaking()
    }

    private func deliver(_ stream: AsyncThrowingStream<TextEvent, any Error>, spoken: Bool) async throws {
        let speaks = spoken && settings.values.speaksAnswers
        let message = ConversationMessage(author: .agent, text: "")
        conversation.messages.append(message)
        var chunker = SentenceChunker()
        defer {
            // An answer that was cut off keeps what was written; an empty one disappears.
            conversation.messages.removeAll { $0.id == message.id && $0.text.isEmpty }
            persist()
        }
        for try await event in stream {
            guard case .text(let piece) = event else { continue }
            try Task.checkCancellation()
            guard let index = conversation.messages.lastIndex(where: { $0.id == message.id }) else { return }
            conversation.messages[index].text += piece
            if speaks { for sentence in chunker.append(piece) { voice.speak(sentence) } }
        }
        try Task.checkCancellation()
        if speaks {
            if let rest = chunker.finish() { voice.speak(rest) }
            voice.finishSpeaking()
        }
        conversation.updatedAt = Date()
        if let summary = await orchestrator.summarize(conversation) { conversation.summary = summary }
    }

    private func persist() {
        guard !settings.isPrivate, !conversation.messages.isEmpty else { return }
        let snapshot = conversation
        history.removeAll { $0.id == snapshot.id }
        history.insert(snapshot, at: 0)
        Task { try? await conversations.save(snapshot) }
    }

    // MARK: Tasks

    private func start(_ record: AgentTaskRecord, spoken: Bool) {
        update(record)
        say(.agent, "", taskID: record.id)
        run(record, spoken: spoken)
    }

    private func run(_ record: AgentTaskRecord, spoken: Bool) {
        Task {
            let result = await engine.run(record) { [weak self] record in await self?.update(record) }
            update(result)
            guard result.phase.isTerminal || result.phase == .needsUser, !parked.contains(result.id) else { return }
            let text = TaskNarrator(t: Strings(result.goal.language)).summary(result)
            guard !text.isEmpty else { return }
            if let index = conversation.messages.lastIndex(where: { $0.taskID == result.id }) {
                conversation.messages[index].text = text
                persist()
                if spoken, settings.values.speaksAnswers {
                    voice.speak(String(text.prefix(600)))
                    voice.finishSpeaking()
                }
            }
        }
    }

    private func update(_ record: AgentTaskRecord) {
        if let index = tasks.firstIndex(where: { $0.id == record.id }) { tasks[index] = record } else { tasks.insert(record, at: 0) }
    }

    func task(_ id: UUID?) -> AgentTaskRecord? { id.flatMap { id in tasks.first { $0.id == id } } }

    func stop(_ id: UUID) {
        approvals.denyAll(for: id)
        Task { if await engine.isRunning(id) { await engine.cancel(id) } else { await finishIdle(id) } }
    }

    func pause(_ id: UUID) { Task { await engine.pause(id) } }

    func resume(_ id: UUID) {
        guard let record = task(id), !record.phase.isTerminal else { return }
        run(record, spoken: false)
    }

    /// The person settles whether an action with an unknown outcome happened.
    func settle(_ id: UUID, didHappen: Bool) {
        guard let record = task(id) else { return }
        Task {
            guard let settled = try? await engine.resolveUncertain(record, didHappen: didHappen) else { return }
            update(settled)
            run(settled, spoken: false)
        }
    }

    private func finishIdle(_ id: UUID) async {
        guard var record = task(id), (try? record.move(to: .cancelled)) != nil else { return }
        for step in record.graph.steps where !step.state.isFinished { record.graph.update(step.id) { $0.state = .cancelled } }
        try? await checkpoints.save(record)
        update(record)
    }

    /// Changes the last task instead of starting another one.
    private func correct(_ text: String, spoken: Bool) async -> Bool {
        let recent = conversation.messages.compactMap(\.taskID).last ?? tasks.first?.id
        guard let record = task(recent) else { return false }
        if await engine.isRunning(record.id) {
            if case .notUnderstood = await engine.correct(record.id, with: text, now: Date(), calendar: .current) { return false }
            return true
        }
        switch CorrectionEngine().apply(text, to: record, now: Date(), calendar: .current) {
        case .updated(let updated, _):
            update(updated)
            run(updated, spoken: spoken)
            return true
        case .followUp(var step):
            step.dependsOn = []
            guard let graph = try? TaskGraph([step]) else { return false }
            let goal = GoalSpec(
                command: text, language: record.goal.language,
                criteria: [SuccessCriterion(id: "verified-\(step.id)", summary: step.toolID, check: .stepVerified(step.id))])
            start(AgentTaskRecord(goal: goal, graph: graph, isPrivate: record.isPrivate), spoken: spoken)
            return true
        case .notUnderstood: return false
        }
    }

    // MARK: Background

    /// Pauses running tasks when the app leaves the screen. A task that waits for Shortcuts or a
    /// system sheet keeps waiting.
    func park() async {
        for task in tasks where await engine.isRunning(task.id) {
            parked.insert(task.id)
            await engine.pause(task.id)
        }
    }

    func resumeParked() {
        let ids = parked
        parked = []
        for id in ids {
            Task {
                for _ in 0..<20 where await engine.isRunning(id) { try? await Task.sleep(for: .milliseconds(100)) }
                if task(id)?.phase == .paused { resume(id) }
            }
        }
    }
}
#endif
