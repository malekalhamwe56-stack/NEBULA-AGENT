import AgentCore
import CoreImage
import Foundation
import ImageIO
import MLX
import MLXLLM
import MLXLMCommon
import MLXVLM
import ModelRuntime
import Tokenizers

/// Runs open-weight models on the phone's GPU through Apple's MLX.
public struct MLXInferenceBackend: InferenceBackend {
    public let id = BackendID.mlx

    public init() {}

    public func availability() async -> BackendAvailability {
        #if targetEnvironment(simulator)
        return .unavailable("MLX needs a real device: the simulator has no compatible GPU.")
        #else
        return .available
        #endif
    }

    public func load(_ model: ModelDescriptor, directory: URL?) async throws -> any LoadedModel {
        guard let directory else { throw AgentFailure(.notFound, "\(model.name) is not installed") }
        // Freed buffers go back to iOS instead of piling up in MLX's own cache.
        Memory.cacheLimit = 64 << 20
        return try await MLXModel(descriptor: model, directory: directory)
    }
}

/// One loaded model with one warm conversation.
private actor MLXModel: LoadedModel {
    private struct Warm {
        let id: UUID
        let system: String
        /// Every turn the cache already holds, the last answer included.
        var turns: [ChatTurn]
        let session: ChatSession
        let contextTokens: Int
    }

    private let descriptor: ModelDescriptor
    private let directory: URL
    private var container: ModelContainer?
    private var seesImages = false
    private var warm: Warm?

    init(descriptor: ModelDescriptor, directory: URL) async throws {
        self.descriptor = descriptor
        self.directory = directory
        // The image encoder costs memory, so it is left out until a picture arrives.
        if ModelCatalog.textArchitectures.contains(descriptor.architecture) {
            container = try await LLMModelFactory.shared.loadContainer(from: directory, using: LocalTokenizerLoader())
        } else {
            container = try await VLMModelFactory.shared.loadContainer(from: directory, using: LocalTokenizerLoader())
            seesImages = true
        }
    }

    func unload() {
        warm = nil
        container = nil
        Memory.clearCache()
    }

    func generate(_ request: GenerationRequest) async throws -> AsyncThrowingStream<GenerationEvent, any Error> {
        var image: UserInput.Image?
        if let url = request.imageURL {
            image = .ciImage(try Self.loadImage(url, maxDimension: request.imageMaxDimension))
            try await switchToVision()
        }
        guard let container else { throw AgentFailure(.resourceExhausted, "The model was unloaded") }
        guard let question = request.turns.last, question.role == .user else {
            throw AgentFailure(.invalidInput, "The last turn must come from the user")
        }
        let session = session(for: request, in: container)
        Memory.peakMemory = 0

        let source = session.streamDetails(to: question.text, images: image.map { [$0] } ?? [])
        let (stream, continuation) = AsyncThrowingStream<GenerationEvent, any Error>.makeStream()
        let work = Task {
            var answer = ""
            do {
                for try await event in source {
                    try Task.checkCancellation()
                    switch event {
                    case .chunk(let text):
                        answer += text
                        continuation.yield(.text(text))
                    case .info(let info):
                        continuation.yield(
                            .finished(
                                promptTokens: info.promptTokenCount, generatedTokens: info.generationTokenCount,
                                tokensPerSecond: info.tokensPerSecond, peakMemory: Memory.peakMemory))
                    case .reasoning, .toolCall, .rejectedToolCall, .steering:
                        // The agent plans in checked JSON, so a model's own tool syntax is never executed.
                        break
                    }
                }
                try Task.checkCancellation()
                self.remember(request, answer: answer)
                continuation.finish()
            } catch {
                self.forget()
                continuation.finish(throwing: error)
            }
        }
        continuation.onTermination = { _ in work.cancel() }
        return stream
    }

    // MARK: Prompt cache

    /// Continues the warm session when this request only adds a question to it. Anything else starts fresh.
    private func session(for request: GenerationRequest, in container: ModelContainer) -> ChatSession {
        let system = request.turns.filter { $0.role == .system }.map(\.text).joined(separator: "\n")
        let history = request.turns.dropLast().filter { $0.role != .system }
        let parameters = GenerateParameters(
            maxTokens: request.maxTokens, maxKVSize: request.contextTokens, temperature: Float(request.temperature), topP: 0.9,
            repetitionPenalty: 1.05, repetitionContextSize: 64)
        if let warm, request.imageURL == nil, warm.id == request.conversationID, warm.system == system,
            warm.contextTokens == request.contextTokens, warm.turns == Self.trimmed(history)
        {
            warm.session.generateParameters = parameters
            return warm.session
        }
        warm = nil
        let session = ChatSession(
            container, instructions: system.isEmpty ? nil : system,
            history: history.map { $0.role == .user ? .user($0.text) : .assistant($0.text) }, generateParameters: parameters,
            processing: .init(),
            // Long hidden reasoning is too slow for a phone. Templates without this switch ignore it.
            additionalContext: ["enable_thinking": false])
        if let id = request.conversationID, request.imageURL == nil {
            warm = Warm(id: id, system: system, turns: Self.trimmed(history), session: session, contextTokens: request.contextTokens)
        }
        return session
    }

    private func remember(_ request: GenerationRequest, answer: String) {
        guard let question = request.turns.last, warm?.id == request.conversationID else { return }
        warm?.turns += Self.trimmed([question, ChatTurn(.assistant, answer)])
    }

    private func forget() { warm = nil }

    private static func trimmed(_ turns: some Sequence<ChatTurn>) -> [ChatTurn] {
        turns.map { ChatTurn($0.role, $0.text.trimmingCharacters(in: .whitespacesAndNewlines)) }
    }

    // MARK: Vision

    private func switchToVision() async throws {
        guard !seesImages else { return }
        guard ModelCatalog.visionArchitectures.contains(descriptor.architecture) else {
            throw AgentFailure(.unsupported, "\(descriptor.name) cannot read images")
        }
        unload()
        container = try await VLMModelFactory.shared.loadContainer(from: directory, using: LocalTokenizerLoader())
        seesImages = true
    }

    /// Decodes at the target size, so a 48 MP photo never opens at full resolution.
    private static func loadImage(_ url: URL, maxDimension: Int) throws -> CIImage {
        let options =
            [
                kCGImageSourceCreateThumbnailFromImageAlways: true, kCGImageSourceCreateThumbnailWithTransform: true,
                kCGImageSourceThumbnailMaxPixelSize: maxDimension,
            ] as CFDictionary
        guard let source = CGImageSourceCreateWithURL(url as CFURL, nil), let image = CGImageSourceCreateThumbnailAtIndex(source, 0, options)
        else { throw AgentFailure(.invalidInput, "The image could not be read") }
        return CIImage(cgImage: image)
    }
}

/// Reads the tokenizer from the model folder. Nothing is fetched.
struct LocalTokenizerLoader: MLXLMCommon.TokenizerLoader {
    func load(from directory: URL) async throws -> any MLXLMCommon.Tokenizer {
        TokenizerBridge(upstream: try await AutoTokenizer.from(modelFolder: directory))
    }
}

private struct TokenizerBridge: MLXLMCommon.Tokenizer {
    let upstream: any Tokenizers.Tokenizer

    func encode(text: String, addSpecialTokens: Bool) -> [Int] { upstream.encode(text: text, addSpecialTokens: addSpecialTokens) }
    func decode(tokenIds: [Int], skipSpecialTokens: Bool) -> String { upstream.decode(tokens: tokenIds, skipSpecialTokens: skipSpecialTokens) }
    func convertTokenToId(_ token: String) -> Int? { upstream.convertTokenToId(token) }
    func convertIdToToken(_ id: Int) -> String? { upstream.convertIdToToken(id) }
    var bosToken: String? { upstream.bosToken }
    var eosToken: String? { upstream.eosToken }
    var unknownToken: String? { upstream.unknownToken }

    func applyChatTemplate(
        messages: [[String: any Sendable]], tools: [[String: any Sendable]]?, additionalContext: [String: any Sendable]?
    ) throws -> [Int] {
        do {
            return try upstream.applyChatTemplate(messages: messages, tools: tools, additionalContext: additionalContext)
        } catch Tokenizers.TokenizerError.missingChatTemplate {
            throw MLXLMCommon.TokenizerError.missingChatTemplate
        }
    }
}
