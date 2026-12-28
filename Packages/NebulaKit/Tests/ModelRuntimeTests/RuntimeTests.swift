import AgentCore
import Foundation
import Observability
import TestSupport
import Testing

@testable import ModelRuntime

private func model(_ id: String, _ tier: ModelTier = .fast, bytes: Int64 = 1_000_000_000, arabic: Bool = true, vision: Bool = false) -> ModelDescriptor {
    ModelDescriptor(
        id: id, name: id, family: "Test", publisher: "Test", architecture: "qwen3", tier: tier, capabilities: vision ? [.text, .vision] : [.text],
        speaksArabic: arabic, license: "MIT", quantization: "4-bit", downloadBytes: bytes, cacheBytesPerToken: 100_000, maxContext: 32_000)
}

@Suite struct RouterTests {
    let fast = ModelCandidate(model: model("test/fast"), verdict: .comfortable)
    let balanced = ModelCandidate(model: model("test/balanced", .balanced, bytes: 1_700_000_000, vision: true), verdict: .comfortable)
    let quality = ModelCandidate(model: model("test/quality", .quality, bytes: 2_300_000_000), verdict: .tight)
    let cool = ResourceSnapshot(availableMemory: 5_500_000_000, battery: 0.8)

    private func route(
        _ need: ReasoningNeed, language: CommandLanguage = .english, vision: Bool = false, choice: ModelChoice = .automatic,
        candidates: [ModelCandidate]? = nil, resources: ResourceSnapshot? = nil
    ) -> RoutingDecision? {
        ModelRouter().route(
            need: need, language: language, needsVision: vision, choice: choice, candidates: candidates ?? [fast, balanced, quality],
            resources: resources ?? cool, requestedTokens: 5000)
    }

    @Test func matchesTheModelToTheTask() {
        #expect(route(.light)?.model.id == "test/fast")
        #expect(route(.standard)?.model.id == "test/balanced")
        #expect(route(.deep)?.model.id == "test/quality")
        #expect(route(.light, vision: true)?.model.id == "test/balanced")
    }

    @Test func neverPicksAModelThatCannotDoTheJob() {
        let english = ModelCandidate(model: model("test/english", .quality, arabic: false), verdict: .comfortable)
        #expect(route(.deep, language: .arabic, candidates: [english]) == nil)
        #expect(route(.deep, language: .mixed, candidates: [english, fast])?.model.id == "test/fast")
        let huge = ModelCandidate(model: model("test/huge", .quality), verdict: .tooLarge)
        #expect(route(.deep, candidates: [huge]) == nil)
        #expect(route(.light, vision: true, candidates: [fast, quality]) == nil)
    }

    @Test func followsTheStateOfThePhone() {
        #expect(route(.deep, resources: ResourceSnapshot(availableMemory: 5_500_000_000, thermal: .serious))?.reason == .coolingDown)
        #expect(route(.deep, resources: ResourceSnapshot(availableMemory: 5_500_000_000, thermal: .critical)) == nil)
        let low = ResourceSnapshot(availableMemory: 5_500_000_000, battery: 0.1)
        #expect(route(.deep, resources: low)?.model.id == "test/balanced")
        #expect(route(.deep, resources: ResourceSnapshot(availableMemory: 5_500_000_000, battery: 0.1, isCharging: true))?.model.id == "test/quality")
    }

    @Test func respectsTheUsersChoice() {
        #expect(route(.light, choice: .tier(.quality))?.model.id == "test/quality")
        #expect(route(.deep, choice: .model("test/fast"))?.reason == .chosenByUser)
        #expect(route(.light, vision: true, choice: .model("test/fast"))?.model.id == "test/balanced", "A choice that cannot see gives way")
    }

    @Test func keepsALoadedModelThatIsGoodEnough() {
        let loaded = ModelCandidate(model: balanced.model, verdict: .comfortable, isLoaded: true)
        #expect(route(.light, candidates: [fast, loaded, quality])?.reason == .alreadyLoaded)
        let slow = ModelCandidate(model: balanced.model, verdict: .comfortable, isLoaded: true, latency: 9)
        #expect(route(.light, candidates: [fast, slow, quality])?.model.id == "test/fast")
        #expect(route(.deep, candidates: [fast, loaded, quality])?.model.id == "test/quality")
    }
}

@Suite struct CompatibilityTests {
    @Test func countsMoreThanTheWeights() {
        let model = model("test/a", bytes: 2_000_000_000)
        let checker = CompatibilityChecker()
        #expect(MemoryEstimate(model, contextTokens: 4096).total == 2_000_000_000 + 409_600_000 + 250_000_000)
        #expect(checker.verdict(model, available: 2_300_000_000) == .tooLarge, "The weights fit, the running model does not")
        #expect(checker.verdict(model, available: 3_000_000_000) == .tight)
        #expect(checker.verdict(model, available: 5_000_000_000) == .comfortable)
        #expect(checker.contextLimit(model, available: 3_000_000_000, ceiling: 8192) == 3000)
    }

    @Test func readsRealConfigFiles() throws {
        let qwen = Data(#"{"model_type":"qwen3","num_hidden_layers":36,"num_attention_heads":32,"num_key_value_heads":8,"head_dim":128,"hidden_size":2560,"max_position_embeddings":40960,"quantization":{"bits":4,"group_size":64}}"#.utf8)
        let config = try ModelConfigFile(data: qwen)
        #expect(config.cacheBytesPerToken == ModelCatalog.models.first { $0.id.hasSuffix("Qwen3-4B-4bit") }?.cacheBytesPerToken)
        #expect(config.quantizationBits == 4)
        let layers = Array(repeating: #""linear_attention""#, count: 18) + Array(repeating: #""full_attention""#, count: 6)
        let hybrid = Data(#"{"model_type":"qwen3_5","vision_config":{},"text_config":{"num_hidden_layers":24,"num_attention_heads":8,"num_key_value_heads":2,"head_dim":256,"layer_types":[\#(layers.joined(separator: ","))]}}"#.utf8)
        let mixed = try ModelConfigFile(data: hybrid)
        #expect(mixed.hasVision)
        #expect(mixed.cacheBytesPerToken == ModelCatalog.models.first { $0.architecture == "qwen3_5" }?.cacheBytesPerToken)
        #expect(throws: AgentFailure.self) { try ModelConfigFile(data: Data("[]".utf8)) }
    }

    @Test func catalogIsConsistent() {
        #expect(Set(ModelCatalog.models.map(\.id)).count == ModelCatalog.models.count)
        for model in ModelCatalog.models {
            #expect(HubClient.isValid(model.id))
            let known = model.capabilities.contains(.vision) ? ModelCatalog.visionArchitectures : ModelCatalog.textArchitectures
            #expect(known.contains(model.architecture))
        }
    }
}

@Suite struct RuntimeTests {
    private func makeRuntime(_ backend: MockBackend, resources: ResourceSnapshot = ResourceSnapshot(availableMemory: 5_500_000_000)) -> (ModelRuntime, MetricsStore) {
        let metrics = MetricsStore()
        return (
            ModelRuntime(backends: [backend], monitor: FixedResources(resources), metrics: metrics) { _ in URL(fileURLWithPath: "/tmp") }, metrics
        )
    }

    private let request = GenerationRequest(turns: [ChatTurn(.user, "hi")], maxTokens: 50, contextTokens: 1000, temperature: 0)

    private func collect(_ stream: AsyncThrowingStream<TextEvent, any Error>) async throws -> String {
        var text = ""
        for try await event in stream { if case .text(let piece) = event { text += piece } }
        return text
    }

    @Test func streamsAndMeasures() async throws {
        let (runtime, metrics) = makeRuntime(MockBackend())
        #expect(try await collect(runtime.generate(request, with: model("test/a"))) == "one two three ")
        #expect(await metrics.generations.count == 1)
        #expect(await metrics.loadTimes["test/a"] != nil)
    }

    @Test func holdsOneModelAtATime() async throws {
        let backend = MockBackend()
        let (runtime, _) = makeRuntime(backend)
        _ = try await collect(runtime.generate(request, with: model("test/a")))
        _ = try await collect(runtime.generate(request, with: model("test/a")))
        _ = try await collect(runtime.generate(request, with: model("test/b")))
        #expect(backend.events.all == ["load test/a", "generate test/a", "generate test/a", "unload test/a", "load test/b", "generate test/b"])
    }

    @Test func parallelRequestsTakeTurns() async throws {
        let backend = MockBackend(answer: "a b c d", tokenDelay: 3_000_000)
        let (runtime, _) = makeRuntime(backend)
        let request = request
        try await withThrowingTaskGroup(of: Void.self) { group in
            for name in ["test/a", "test/b", "test/a"] { group.addTask { _ = try await collect(runtime.generate(request, with: model(name))) } }
            try await group.waitForAll()
        }
        let loads = backend.events.all.filter { $0.hasPrefix("load") }.count
        let unloads = backend.events.all.filter { $0.hasPrefix("unload") }.count
        #expect(loads - unloads == 1, "Never two models in memory")
    }

    @Test func leavingEarlyStopsTheModel() async throws {
        let backend = MockBackend(answer: String(repeating: "word ", count: 500), tokenDelay: 2_000_000)
        let (runtime, _) = makeRuntime(backend)
        for try await _ in try await runtime.generate(request, with: model("test/a")) { break }
        try await Task.sleep(nanoseconds: 80_000_000)
        #expect(backend.events.all.contains("stopped test/a"))
        #expect(try await collect(runtime.generate(request, with: model("test/b"))).hasPrefix("word"), "The next request is not stuck")
    }

    @Test func memoryWarningFreesTheModel() async throws {
        let backend = MockBackend(answer: String(repeating: "word ", count: 500), tokenDelay: 2_000_000)
        let (runtime, _) = makeRuntime(backend)
        let stream = try await runtime.generate(request, with: model("test/a"))
        async let outcome: Result<String, any Error> = {
            do { return .success(try await collect(stream)) } catch { return .failure(error) }
        }()
        try await Task.sleep(nanoseconds: 30_000_000)
        await runtime.unload(stoppingGeneration: true)
        guard case .failure(let error) = await outcome else {
            Issue.record("The answer should have been interrupted")
            return
        }
        #expect((error as? AgentFailure)?.kind == .resourceExhausted, "An interruption is not a cancellation, so a task may retry")
        #expect(await runtime.status.loadedModelID == nil)
        #expect(backend.events.all.last == "unload test/a")
    }

    @Test func refusesAModelThatDoesNotFitNow() async throws {
        let (runtime, _) = makeRuntime(MockBackend(), resources: ResourceSnapshot(availableMemory: 700_000_000))
        await #expect { _ = try await runtime.generate(request, with: model("test/a")) } throws: { ($0 as? AgentFailure)?.kind == .resourceExhausted }
    }

    @Test func enforcesATimeout() async throws {
        let backend = MockBackend(answer: String(repeating: "word ", count: 500), tokenDelay: 5_000_000)
        let (runtime, _) = makeRuntime(backend)
        let stream = try await runtime.generate(request, with: model("test/a"), timeout: 0.05)
        await #expect { _ = try await collect(stream) } throws: { ($0 as? AgentFailure)?.kind == .timeout }
    }

    @Test func trimsOldTurnsButKeepsTheQuestion() {
        let turns = [ChatTurn(.system, "rules")] + (1...50).map { ChatTurn($0 % 2 == 0 ? .assistant : .user, "\($0) " + String(repeating: "x", count: 100)) }
        let kept = RoutedGenerator.trim(turns, toTokens: 300)
        #expect(kept.first?.role == .system)
        #expect(kept.last?.text.hasPrefix("50") == true)
        #expect(kept.count < 12)
        let long = RoutedGenerator.trim([ChatTurn(.user, "start" + String(repeating: "y", count: 9000) + "end")], toTokens: 300)
        #expect(long[0].text.hasPrefix("start") && long[0].text.hasSuffix("end") && long[0].text.count < 1000)
    }
}

@Suite struct LibraryTests {
    static let config = Data(#"{"model_type":"qwen3","num_hidden_layers":2,"num_attention_heads":4,"num_key_value_heads":2,"head_dim":8}"#.utf8)
    static let weights = Data(repeating: 7, count: 4000)

    private func files() -> [HubFile] {
        [
            HubFile(path: "config.json", size: Int64(Self.config.count), checksum: .gitBlob("x")),
            HubFile(path: "model.safetensors", size: Int64(Self.weights.count), checksum: .sha256("y")),
        ]
    }

    private func deliver(_ name: String) -> FakeTransport.Behaviour { .deliver(name == "config.json" ? Self.config : Self.weights) }

    private func makeLibrary(_ transport: FakeTransport, integrity: FakeIntegrity = FakeIntegrity(), root: URL? = nil, free: Int64? = nil) -> (ModelLibrary, URL) {
        let root = root ?? FileManager.default.temporaryDirectory.appending(path: "nebula-\(UUID().uuidString)")
        return (ModelLibrary(root: root, hub: FakeHub(files()), transport: transport, integrity: integrity, freeSpace: { _ in free }), root)
    }

    private func wait(_ library: ModelLibrary, for done: @escaping @Sendable (ModelLibrary) async -> Bool) async throws {
        for _ in 0..<400 {
            if await done(library) { return }
            try await Task.sleep(nanoseconds: 5_000_000)
        }
        Issue.record("Timed out")
    }

    @Test func installsAndSurvivesARelaunch() async throws {
        let (library, root) = makeLibrary(FakeTransport { name, _ in deliver(name) })
        await library.download(model("test/a"))
        try await wait(library) { await !$0.installedModels().isEmpty }
        let relaunched = makeLibrary(FakeTransport { _, _ in .fail(.unknown) }, root: root).0
        await relaunched.restore()
        let installed = try #require(await relaunched.installedModels().first)
        #expect(installed.cacheBytesPerToken == 2 * 2 * 8 * 4, "The estimate is replaced by the real config")
        #expect(await relaunched.directory(for: "test/a") != nil)
        try await relaunched.delete("test/a")
        #expect(await relaunched.installedModels().isEmpty)
        #expect(!FileManager.default.fileExists(atPath: root.appending(path: "test~a").path))
    }

    @Test func pausesResumesAndSkipsFinishedFiles() async throws {
        let transport = FakeTransport { name, call in name == "model.safetensors" && call == 1 ? .hang : deliver(name) }
        let (library, _) = makeLibrary(transport)
        await library.download(model("test/a"))
        try await wait(library) { _ in transport.requested.all.contains("model.safetensors") }
        await library.pause("test/a")
        #expect(await library.currentDownloads().first?.phase == .paused)
        await library.download(model("test/a"))
        try await wait(library) { await !$0.installedModels().isEmpty }
        #expect(transport.requested.all.filter { $0 == "config.json" }.count == 1, "A finished file is not fetched twice")
    }

    @Test func aBadChecksumNeverInstalls() async throws {
        let (library, root) = makeLibrary(FakeTransport { name, _ in deliver(name) }, integrity: FakeIntegrity(rejecting: ["model.safetensors"]))
        await library.download(model("test/a"))
        try await wait(library) { if case .failed = await $0.currentDownloads().first?.phase { true } else { false } }
        guard case .failed(let failure) = await library.currentDownloads().first?.phase else { return }
        #expect(failure.kind == .verificationFailed)
        #expect(await library.installedModels().isEmpty)
        #expect(!FileManager.default.fileExists(atPath: root.appending(path: ".staging/test~a/model.safetensors").path))
    }

    @Test func reportsNetworkFailureAndRetries() async throws {
        let (library, _) = makeLibrary(FakeTransport { name, call in name == "model.safetensors" && call == 1 ? .fail(.networkConnectionLost) : deliver(name) })
        await library.download(model("test/a"))
        try await wait(library) { if case .failed(let failure) = await $0.currentDownloads().first?.phase { failure.kind == .network } else { false } }
        await library.download(model("test/a"))
        try await wait(library) { await !$0.installedModels().isEmpty }
    }

    @Test func refusesWhenTheDiskIsFull() async throws {
        let transport = FakeTransport { name, _ in deliver(name) }
        let (library, _) = makeLibrary(transport, free: 1000)
        await library.download(model("test/a"))
        try await wait(library) { if case .failed(let failure) = await $0.currentDownloads().first?.phase { failure.kind == .resourceExhausted } else { false } }
        #expect(transport.requested.count == 0)
    }

    @Test func cancelRemovesEverything() async throws {
        let (library, root) = makeLibrary(FakeTransport { _, _ in .hang })
        await library.download(model("test/a"))
        try await wait(library) { await $0.currentDownloads().first?.phase == .downloading }
        await library.cancel("test/a")
        #expect(await library.currentDownloads().isEmpty)
        #expect(!FileManager.default.fileExists(atPath: root.appending(path: ".staging/test~a").path))
    }

    @Test func importsOnlyPlainData() async throws {
        let folder = FileManager.default.temporaryDirectory.appending(path: "import-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        try Self.config.write(to: folder.appending(path: "config.json"))
        try Data("{}".utf8).write(to: folder.appending(path: "tokenizer.json"))
        try Data("print('hi')".utf8).write(to: folder.appending(path: "modeling.py"))
        try Self.weights.write(to: folder.appending(path: "model.safetensors"))
        let (library, _) = makeLibrary(FakeTransport { _, _ in .hang })
        await library.restore()
        await #expect(throws: AgentFailure.self, "Not a real safetensors file") { try await library.importModel(from: folder, name: "mine") }
        let header = Data(#"{"a":{"dtype":"F16","shape":[1],"data_offsets":[0,2]}}"#.utf8)
        var file = withUnsafeBytes(of: UInt64(header.count).littleEndian) { Data($0) }
        file.append(header)
        file.append(contentsOf: [0, 0])
        try file.write(to: folder.appending(path: "model.safetensors"))
        let model = try await library.importModel(from: folder, name: "mine")
        let installed = try #require(await library.directory(for: model.id))
        #expect(!FileManager.default.fileExists(atPath: installed.appending(path: "modeling.py").path), "Scripts are left behind")
    }

    @Test func readsTheHubListing() throws {
        let listing = try JSONValue.parse(#"""
            [{"type":"file","oid":"bb9a","size":2263022529,"lfs":{"oid":"e240","size":2263022529,"pointerSize":135},"path":"model.safetensors"},
             {"type":"file","oid":"c1","size":937,"path":"config.json"},{"type":"file","oid":"c2","size":10,"path":"modeling_x.py"},
             {"type":"file","oid":"c3","size":10,"path":"pytorch_model.bin"},{"type":"file","oid":"c4","size":10,"path":"../evil.json"},
             {"type":"directory","oid":"c5","size":0,"path":"onnx"}]
            """#)
        #expect(try HubClient.files(from: listing) == [
            HubFile(path: "model.safetensors", size: 2_263_022_529, checksum: .sha256("e240")),
            HubFile(path: "config.json", size: 937, checksum: .gitBlob("c1")),
        ])
        #expect(!HubClient.isValid("../../etc/passwd"))
        #expect(!HubClient.isValid("one"))
    }
}
