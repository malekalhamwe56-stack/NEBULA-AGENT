#if os(iOS)
import ActionRegistry
import AgentCore
import AgentExecutor
import AgentMemory
import AgentPlanner
import BrowserAgent
import FoundationModelsBackend
import ModelRuntime
import Network
import Observability
import Observation
import PermissionManager
import Persistence
import ShortcutBridge
import SwiftUI
import SystemActions
import UIKit
import VisionEngine
import VoiceEngine

/// Builds every module and connects them. The only place that knows them all.
@MainActor
@Observable
public final class AppModel {
    let settings: AppSettings
    let approvals: ApprovalCenter
    let voice: VoiceEngine
    let browser: BrowserWorkspace
    let models: ModelsModel
    let session: AgentSession
    private(set) var isOnline = true
    /// Set when a module could not start. The app says so instead of failing quietly.
    private(set) var startupProblem: String?
    var selectedTab = AppTab.agent
    var showsVoice = false

    @ObservationIgnored let registry: ToolRegistry
    @ObservationIgnored let permissions = SystemPermissions()
    @ObservationIgnored let metrics: MetricsStore
    @ObservationIgnored let memory: MemoryStore
    @ObservationIgnored let embedder: SystemEmbedder
    @ObservationIgnored let workflows: WorkflowStore
    @ObservationIgnored let vision: VisionEngine
    @ObservationIgnored let runtime: ModelRuntime
    @ObservationIgnored let monitor = DeviceResourceMonitor()
    @ObservationIgnored let presenter: SystemPresenter
    @ObservationIgnored let folder = ReportFolder.standard
    @ObservationIgnored let shortcuts: ShortcutBridge
    @ObservationIgnored private let transport: BackgroundTransport
    @ObservationIgnored private let network = NWPathMonitor()
    @ObservationIgnored private var memoryObserver: (any NSObjectProtocol)?
    @ObservationIgnored private let reachability: Reachability
    @ObservationIgnored private var startup: Task<Void, Never>?
    @ObservationIgnored private var tools: Task<Void, Never>?

    /// `backends` are the engines the app target links, such as MLX.
    public init(backends: [any InferenceBackend]) {
        let settings = AppSettings()
        #if DEBUG
        LaunchOptions.current.apply(to: settings)
        #endif
        var problem: String?
        let store: any DocumentStore
        do {
            store = try SQLiteStore(url: URL.applicationSupportDirectory.appending(path: "nebula.sqlite"))
        } catch {
            store = InMemoryStore()
            problem = "storage"
        }
        let metrics = MetricsStore()
        let transport = BackgroundTransport()
        let keychain = Keychain()
        let library = ModelLibrary(
            root: URL.applicationSupportDirectory.appending(path: "Models"), hub: HubClient(token: { keychain.value(for: AppSettings.tokenAccount) }),
            transport: transport, integrity: IntegrityChecker())
        let runtime = ModelRuntime(
            backends: backends + [FoundationModelsInferenceBackend()], monitor: DeviceResourceMonitor(), metrics: metrics,
            directory: { await library.directory(for: $0) })
        let route = RouteRelay()
        let generator = RoutedGenerator(
            runtime: runtime, library: library, monitor: DeviceResourceMonitor(), metrics: metrics, onRoute: { decision in route.send(decision) })
        let embedder = SystemEmbedder()
        let memory = MemoryStore(store: store, embedder: embedder)
        let workflows = WorkflowStore(store: store)
        let registry = ToolRegistry()
        let approvals = ApprovalCenter()
        let presenter = SystemPresenter()
        let checkpoints = CheckpointStore(store)
        let ledger = LedgerStore(store)
        let reachability = Reachability()
        let engine = TaskEngine(
            .init(
                tools: registry, permissions: SystemPermissions(), approvals: approvals, ledger: ledger, checkpoints: checkpoints,
                planner: ModelPlanner(generator: generator), metrics: metrics, confirmsReversible: { await settings.values.confirmsReversible }))
        let voice = VoiceEngine()

        self.settings = settings
        self.reachability = reachability
        self.metrics = metrics
        self.transport = transport
        self.runtime = runtime
        self.embedder = embedder
        self.memory = memory
        self.workflows = workflows
        self.registry = registry
        self.approvals = approvals
        self.presenter = presenter
        self.voice = voice
        vision = VisionEngine()
        browser = BrowserWorkspace(downloadFolder: URL.documentsDirectory.appending(path: "Downloads"))
        shortcuts = ShortcutBridge { await presenter.open($0) }
        models = ModelsModel(library: library, runtime: runtime, generator: generator, metrics: metrics, settings: settings)
        session = AgentSession(
            orchestrator: Orchestrator(
                tools: registry, generator: generator, memory: memory, workflows: workflows, isOnline: { reachability.isOnline }),
            engine: engine, checkpoints: checkpoints, ledger: ledger, conversations: ConversationStore(store: store), generator: generator, approvals: approvals,
            voice: voice, settings: settings)
        startupProblem = problem
        route.handler = { [weak models] in models?.lastRoute = $0 }
        session.untilReady = { [weak self] in await self?.toolsReady() }
        #if DEBUG
        selectedTab = LaunchOptions.current.tab
        showsVoice = LaunchOptions.current.opensVoice
        #endif
    }

    /// Safe to call from the first window and from an App Intent; the work happens once.
    func start() async {
        if startup == nil { startup = Task { await setUp() } }
        await startup?.value
    }

    /// The tools are ready long before old models and tasks have been read from disk.
    private func toolsReady() async {
        if tools == nil { tools = Task { await registerTools() } }
        await tools?.value
    }

    private func registerTools() async {
        do {
            try await BuiltInSkills.register(
                in: registry,
                .init(
                    presenter: presenter, browser: browser, shortcuts: shortcuts, vision: vision, generator: models.generator, memory: memory,
                    folder: folder))
        } catch {
            startupProblem = "\(error)"
        }
        for id in settings.values.disabledSkills { await registry.setSkill(id, enabled: false) }
    }

    private func setUp() async {
        // Copies of attached files from earlier launches are no longer needed.
        try? FileManager.default.removeItem(at: URL.temporaryDirectory.appending(path: "Attachments"))
        await toolsReady()
        await embedder.setEnabled(settings.values.semanticMemory)
        applyVoiceSettings()
        network.pathUpdateHandler = { [weak self, reachability] path in
            let online = path.status == .satisfied
            reachability.set(online)
            Task { @MainActor in self?.isOnline = online }
        }
        network.start(queue: DispatchQueue(label: "app.nebula.network"))
        memoryObserver = NotificationCenter.default.addObserver(
            forName: UIApplication.didReceiveMemoryWarningNotification, object: nil, queue: .main
        ) { [runtime] _ in Task { await runtime.unload(stoppingGeneration: true) } }
        await models.start()
        await session.restore()
    }

    func applyVoiceSettings() {
        voice.allowsServerRecognition = settings.values.allowsServerSpeech
        voice.allowsBargeIn = settings.values.allowsBargeIn
    }

    /// iOS stops GPU work as soon as the app leaves the screen, so tasks are parked at a checkpoint first.
    func scenePhaseChanged(_ phase: ScenePhase) {
        switch phase {
        case .background:
            voice.stop()
            let application = UIApplication.shared
            let token = BackgroundToken()
            token.id = application.beginBackgroundTask { Task { @MainActor in token.end() } }
            Task {
                await session.park()
                await runtime.unload(stoppingGeneration: true)
                token.end()
            }
        case .active: session.resumeParked()
        default: break
        }
    }

    func open(_ url: URL) {
        if shortcuts.handle(url) { return }
        if url.isFileURL {
            selectedTab = .agent
            Task { await session.attach(url) }
        } else if url.scheme == ShortcutBridge.scheme, url.host() == "ask",
            let text = URLComponents(url: url, resolvingAgainstBaseURL: false)?.queryItems?.first(where: { $0.name == "text" })?.value
        {
            // Another app or a link may only suggest a command. The person still has to send it.
            selectedTab = .agent
            session.draft = text
        }
    }

    // MARK: App Intents

    public func runFromIntent(_ command: String) {
        selectedTab = .agent
        Task {
            await start()
            session.send(command)
        }
    }

    public func openVoiceFromIntent() {
        selectedTab = .agent
        showsVoice = true
    }

    public func enabledWorkflows() async -> [(id: UUID, name: String, trigger: String)] {
        ((try? await workflows.all()) ?? []).filter(\.isEnabled).map { ($0.id, $0.name, $0.triggers.first ?? $0.name) }
    }

    public func backgroundDownloadsFinished(_ completion: @escaping @Sendable () -> Void) { transport.setBackgroundCompletion(completion) }
}

enum AppTab: String, Hashable { case agent, tasks, workspace, models, settings }

@MainActor
private final class BackgroundToken {
    var id = UIBackgroundTaskIdentifier.invalid
    func end() {
        guard id != .invalid else { return }
        UIApplication.shared.endBackgroundTask(id)
        id = .invalid
    }
}

private final class Reachability: @unchecked Sendable {
    // Unchecked: `value` is only touched while holding `lock`.
    private let lock = NSLock()
    private var value = true
    var isOnline: Bool { lock.withLock { value } }
    func set(_ online: Bool) { lock.withLock { value = online } }
}

#if DEBUG
/// Fixed starting points for interface tests and screenshots. Not compiled into release builds.
struct LaunchOptions {
    static let current = LaunchOptions(CommandLine.arguments)
    private(set) var tab = AppTab.agent
    private(set) var opensVoice = false
    private var language: AppLanguage?
    private var appearance: Appearance?
    private var isTest = false
    private var showsOnboarding = false

    init(_ arguments: [String]) {
        func value(_ name: String) -> String? {
            arguments.firstIndex(of: name).flatMap { arguments.indices.contains($0 + 1) ? arguments[$0 + 1] : nil }
        }
        isTest = arguments.contains("-ui-test")
        showsOnboarding = arguments.contains("-onboarding")
        opensVoice = arguments.contains("-voice")
        language = value("-language").flatMap(AppLanguage.init)
        appearance = value("-appearance").flatMap(Appearance.init)
        tab = value("-tab").flatMap(AppTab.init) ?? .agent
    }

    @MainActor
    func apply(to settings: AppSettings) {
        guard isTest else { return }
        var values = AppSettings.Values()
        values.language = language ?? .english
        values.voiceLanguage = values.language.resolved
        values.appearance = appearance ?? .dark
        values.hasFinishedOnboarding = !showsOnboarding
        settings.values = values
    }
}
#endif

/// Carries routing decisions from the runtime to the screen.
@MainActor
private final class RouteRelay {
    var handler: ((RoutingDecision) -> Void)?
    nonisolated func send(_ decision: RoutingDecision) { Task { @MainActor in handler?(decision) } }
}
#endif
