#if os(iOS)
import AgentCore
import Foundation
import ModelRuntime
import Observability
import Observation

/// The model library as the screens see it.
@MainActor
@Observable
final class ModelsModel {
    private(set) var installed: [ModelDescriptor] = []
    private(set) var downloads: [ModelDownload] = []
    private(set) var usedBytes: Int64 = 0
    private(set) var systemStatus = BackendAvailability.unavailable("")
    private(set) var mlxStatus = BackendAvailability.available
    private(set) var resources = ResourceSnapshot()
    private(set) var benchmarking: String?
    private(set) var problem: AgentFailure?
    var lastRoute: RoutingDecision?

    @ObservationIgnored let generator: RoutedGenerator
    @ObservationIgnored private let library: ModelLibrary
    @ObservationIgnored private let runtime: ModelRuntime
    @ObservationIgnored private let metrics: MetricsStore
    @ObservationIgnored private let settings: AppSettings
    @ObservationIgnored private var updates: Task<Void, Never>?

    init(library: ModelLibrary, runtime: ModelRuntime, generator: RoutedGenerator, metrics: MetricsStore, settings: AppSettings) {
        self.library = library
        self.runtime = runtime
        self.generator = generator
        self.metrics = metrics
        self.settings = settings
    }

    func start() async {
        await library.restore()
        await applySettings()
        await refresh()
        updates = Task { [weak self, library] in
            for await downloads in await library.updates() {
                guard let self else { return }
                let finished = downloads.count < self.downloads.count
                self.downloads = downloads
                if finished { await self.refresh() }
            }
        }
    }

    func refresh() async {
        installed = await library.installedModels()
        usedBytes = await library.usedBytes()
        systemStatus = await runtime.availability(of: ModelCatalog.system)
        if let sample = ModelCatalog.models.first { mlxStatus = await runtime.availability(of: sample) }
        resources = await DeviceResourceMonitor().snapshot()
    }

    func applySettings() async {
        await generator.configure(choice: settings.values.modelChoice, usesSystemModel: settings.values.usesSystemModel)
    }

    func isInstalled(_ model: ModelDescriptor) -> Bool { installed.contains { $0.id == model.id } }
    func download(for model: ModelDescriptor) -> ModelDownload? { downloads.first { $0.id == model.id } }

    func verdict(_ model: ModelDescriptor) -> CompatibilityVerdict {
        CompatibilityChecker().verdict(model, available: resources.availableMemory)
    }

    /// Imported and custom models follow the checked catalog.
    var catalog: [ModelDescriptor] {
        let known = Set(ModelCatalog.models.map(\.id))
        return ModelCatalog.models + installed.filter { !known.contains($0.id) }
    }

    func startDownload(_ model: ModelDescriptor) { Task { await library.download(model) } }
    func pause(_ id: String) { Task { await library.pause(id) } }

    func cancel(_ id: String) {
        Task {
            await library.cancel(id)
            await refresh()
        }
    }

    func delete(_ model: ModelDescriptor) {
        Task {
            await runtime.unload(stoppingGeneration: true)
            do { try await library.delete(model.id) } catch { problem = AgentFailure.classify(error) }
            await refresh()
        }
    }

    /// A repository typed by hand. Its config decides whether it can run, before the weights arrive.
    func addRepository(_ id: String) {
        guard HubClient.isValid(id) else {
            problem = AgentFailure(.invalidInput, id)
            return
        }
        startDownload(
            ModelDescriptor(
                id: id, name: id.split(separator: "/").last.map(String.init) ?? id, family: "—",
                publisher: id.split(separator: "/").first.map(String.init) ?? "—", architecture: "", tier: .balanced,
                capabilities: [.text, .toolPlanning], speaksArabic: true, license: "—", quantization: "—", downloadBytes: 0,
                cacheBytesPerToken: 150_000, maxContext: 8192))
    }

    func importFolder(_ url: URL) async {
        let scoped = url.startAccessingSecurityScopedResource()
        defer { if scoped { url.stopAccessingSecurityScopedResource() } }
        do { _ = try await library.importModel(from: url, name: url.lastPathComponent) } catch { problem = AgentFailure.classify(error) }
        await refresh()
    }

    func dismissProblem() { problem = nil }

    /// Runs the model on this phone and records what was measured.
    func benchmark(_ model: ModelDescriptor) {
        guard benchmarking == nil else { return }
        benchmarking = model.id
        Task {
            defer { benchmarking = nil }
            let request = GenerationRequest(
                turns: [ChatTurn(.user, "Explain in five sentences why the sky is blue.")], maxTokens: 160, contextTokens: 2048, temperature: 0)
            do { for try await _ in try await runtime.generate(request, with: model) {} } catch { problem = AgentFailure.classify(error) }
            await refresh()
        }
    }

    func lastBenchmark(_ model: ModelDescriptor) async -> GenerationMetrics? { await metrics.generations.last { $0.modelID == model.id } }
}
#endif
