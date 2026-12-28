import AppIntents
import AppShell

/// Lets Siri, Shortcuts, the Action button and Spotlight hand a command to Nebula. The app opens, so
/// every approval still appears on screen.
struct AskNebulaIntent: AppIntent {
    static let title: LocalizedStringResource = "Ask Nebula"
    static let description = IntentDescription("Opens Nebula and carries out a command.")
    static let supportedModes: IntentModes = .foreground(.immediate)

    @Parameter(title: "Command", requestValueDialog: "What should I do?") var command: String

    static var parameterSummary: some ParameterSummary { Summary("Ask Nebula to \(\.$command)") }

    @MainActor
    func perform() async throws -> some IntentResult {
        AppModel.shared.runFromIntent(command)
        return .result()
    }
}

struct RunWorkflowIntent: AppIntent {
    static let title: LocalizedStringResource = "Run a Nebula workflow"
    static let description = IntentDescription("Opens Nebula and runs a workflow you saved.")
    static let supportedModes: IntentModes = .foreground(.immediate)

    @Parameter(title: "Workflow") var workflow: WorkflowEntity

    static var parameterSummary: some ParameterSummary { Summary("Run \(\.$workflow)") }

    @MainActor
    func perform() async throws -> some IntentResult {
        AppModel.shared.runFromIntent(workflow.trigger)
        return .result()
    }
}

struct TalkToNebulaIntent: AppIntent {
    static let title: LocalizedStringResource = "Talk to Nebula"
    static let description = IntentDescription("Opens Nebula, ready to listen.")
    static let supportedModes: IntentModes = .foreground(.immediate)

    @MainActor
    func perform() async throws -> some IntentResult {
        AppModel.shared.openVoiceFromIntent()
        return .result()
    }
}

struct WorkflowEntity: AppEntity {
    static let typeDisplayRepresentation: TypeDisplayRepresentation = "Workflow"
    static let defaultQuery = WorkflowQuery()

    let id: UUID
    let name: String
    let trigger: String

    var displayRepresentation: DisplayRepresentation { DisplayRepresentation(title: "\(name)") }
}

struct WorkflowQuery: EntityQuery {
    @MainActor
    func entities(for identifiers: [UUID]) async throws -> [WorkflowEntity] { await all().filter { identifiers.contains($0.id) } }

    @MainActor
    func suggestedEntities() async throws -> [WorkflowEntity] { await all() }

    @MainActor
    private func all() async -> [WorkflowEntity] {
        await AppModel.shared.enabledWorkflows().map { WorkflowEntity(id: $0.id, name: $0.name, trigger: $0.trigger) }
    }
}

struct NebulaShortcuts: AppShortcutsProvider {
    static var appShortcuts: [AppShortcut] {
        AppShortcut(
            intent: TalkToNebulaIntent(), phrases: ["Talk to \(.applicationName)", "Open \(.applicationName) voice"], shortTitle: "Talk",
            systemImageName: "mic.fill")
        AppShortcut(intent: AskNebulaIntent(), phrases: ["Ask \(.applicationName)"], shortTitle: "Ask", systemImageName: "circle.hexagongrid.fill")
        AppShortcut(intent: RunWorkflowIntent(), phrases: ["Run a \(.applicationName) workflow"], shortTitle: "Run workflow", systemImageName: "bolt.fill")
    }
}
