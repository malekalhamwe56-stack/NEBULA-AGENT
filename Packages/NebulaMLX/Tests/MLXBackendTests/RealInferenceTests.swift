import AgentCore
import Foundation
import ModelRuntime
import Observability
import Testing

@testable import MLXBackend

private struct PlainMonitor: ResourceMonitoring {
    func snapshot() async -> ResourceSnapshot { ResourceSnapshot(availableMemory: nil) }
}

/// Downloads a small real model through the app's own library and runs it. Needs a Mac or a device
/// with a Metal GPU and about 400 MB of disk; enabled with NEBULA_REAL_INFERENCE=1.
@Suite(.serialized, .enabled(if: ProcessInfo.processInfo.environment["NEBULA_REAL_INFERENCE"] == "1"))
struct RealInferenceTests {
    static let model = ModelDescriptor(
        id: "mlx-community/Qwen3-0.6B-4bit", name: "Qwen3 0.6B", family: "Qwen", publisher: "Alibaba Qwen", architecture: "qwen3", tier: .fast,
        capabilities: [.text], speaksArabic: true, license: "Apache 2.0", quantization: "4-bit", downloadBytes: 351_386_061,
        cacheBytesPerToken: 114_688, maxContext: 40_960)

    private static let root = FileManager.default.temporaryDirectory.appending(path: "nebula-real-models")

    private func installedLibrary() async throws -> ModelLibrary {
        let library = ModelLibrary(root: Self.root, hub: HubClient(), transport: ForegroundTransport(), integrity: IntegrityChecker())
        await library.restore()
        await library.download(Self.model)
        for _ in 0..<1200 {
            if await library.directory(for: Self.model.id) != nil { return library }
            if case .failed(let failure) = await library.currentDownloads().first?.phase { throw failure }
            try await Task.sleep(for: .milliseconds(500))
        }
        throw AgentFailure(.timeout, "download")
    }

    @Test func downloadsVerifiesLoadsAndAnswers() async throws {
        let library = try await installedLibrary()
        let metrics = MetricsStore()
        let runtime = ModelRuntime(backends: [MLXInferenceBackend()], monitor: PlainMonitor(), metrics: metrics) { await library.directory(for: $0) }
        let conversation = UUID()

        func ask(_ turns: [ChatTurn]) async throws -> String {
            var text = ""
            let request = GenerationRequest(turns: turns, maxTokens: 60, contextTokens: 2048, temperature: 0, conversationID: conversation)
            for try await event in try await runtime.generate(request, with: Self.model) {
                if case .text(let piece) = event { text += piece }
            }
            return text
        }

        var turns = [ChatTurn(.system, "Answer in one short sentence."), ChatTurn(.user, "What is the capital of France?")]
        let first = try await ask(turns)
        #expect(first.contains("Paris"), "\(first)")
        #expect(!first.contains("<think>"), "Hidden reasoning must not reach the reader")

        turns += [ChatTurn(.assistant, first), ChatTurn(.user, "ما هي عاصمة مصر؟ أجب بالعربية.")]
        let second = try await ask(turns)
        #expect(second.unicodeScalars.contains(where: TextNormalizer.isArabic), "\(second)")

        let runs = await metrics.generations
        #expect(runs.count == 2)
        #expect(runs[1].promptTokens < runs[0].promptTokens + 40, "The second question reuses the cached conversation")
        for run in runs {
            print("REAL INFERENCE ttft=\(run.timeToFirstToken) tps=\(run.tokensPerSecond) prompt=\(run.promptTokens) out=\(run.generatedTokens)")
        }
        print("REAL INFERENCE load=\(await metrics.loadTimes[Self.model.id] ?? -1) first=\(first) second=\(second)")
        await runtime.unload(stoppingGeneration: true)
    }
}

/// Background sessions need an app bundle, which a test process does not have.
private struct ForegroundTransport: DownloadTransport {
    func download(_ request: URLRequest, to destination: URL, progress: @escaping @Sendable (Int64) -> Void) async throws {
        let (file, response) = try await URLSession.shared.download(for: request)
        try HubClient.check(response)
        try? FileManager.default.removeItem(at: destination)
        try FileManager.default.moveItem(at: file, to: destination)
    }
    func discardPartial(for destination: URL) async {}
}
