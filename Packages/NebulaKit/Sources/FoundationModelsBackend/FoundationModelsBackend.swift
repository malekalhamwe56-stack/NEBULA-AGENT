import AgentCore
import Foundation
import FoundationModels
import ModelRuntime

/// Apple's own on-device model. Optional, free, and already on the phone, but it has no Arabic,
/// so the router only offers it English requests.
public struct FoundationModelsInferenceBackend: InferenceBackend {
    public let id = BackendID.foundationModels

    public init() {}

    public func availability() async -> BackendAvailability {
        switch SystemLanguageModel.default.availability {
        case .available: .available
        case .unavailable(.deviceNotEligible): .unavailable("This device does not support Apple Intelligence.")
        case .unavailable(.appleIntelligenceNotEnabled): .unavailable("Apple Intelligence is turned off, or its language is not supported.")
        case .unavailable(.modelNotReady): .unavailable("iOS is still downloading its model.")
        case .unavailable: .unavailable("Apple's model is not available right now.")
        }
    }

    public func load(_ model: ModelDescriptor, directory: URL?) async throws -> any LoadedModel { SystemModel() }
}

private struct SystemModel: LoadedModel {
    func generate(_ request: GenerationRequest) async throws -> AsyncThrowingStream<GenerationEvent, any Error> {
        guard request.imageURL == nil else { throw AgentFailure(.unsupported, "This model reads text only") }
        guard let question = request.turns.last, question.role == .user else {
            throw AgentFailure(.invalidInput, "The last turn must come from the user")
        }
        let session = LanguageModelSession(transcript: Self.transcript(request.turns.dropLast()))
        let options = GenerationOptions(temperature: request.temperature, maximumResponseTokens: request.maxTokens)
        let (stream, continuation) = AsyncThrowingStream<GenerationEvent, any Error>.makeStream()
        let work = Task {
            let started = Date()
            do {
                var sent = ""
                for try await snapshot in session.streamResponse(to: question.text, options: options) {
                    try Task.checkCancellation()
                    // Snapshots hold the whole answer so far; the agent expects only what is new.
                    guard snapshot.content.hasPrefix(sent) else { continue }
                    let fresh = String(snapshot.content.dropFirst(sent.count))
                    if !fresh.isEmpty { continuation.yield(.text(fresh)) }
                    sent = snapshot.content
                }
                try Task.checkCancellation()
                // Apple reports no token counts here, so this is an estimate of four characters per token.
                let tokens = max(1, sent.count / 4)
                let seconds = max(0.001, Date().timeIntervalSince(started))
                continuation.yield(
                    .finished(
                        promptTokens: request.turns.reduce(0) { $0 + $1.text.count } / 4, generatedTokens: tokens,
                        tokensPerSecond: Double(tokens) / seconds, peakMemory: nil))
                continuation.finish()
            } catch let error as LanguageModelSession.GenerationError {
                continuation.finish(throwing: Self.failure(error))
            } catch {
                continuation.finish(throwing: error)
            }
        }
        continuation.onTermination = { _ in work.cancel() }
        return stream
    }

    func unload() async {}

    private static func transcript(_ turns: some Sequence<ChatTurn>) -> Transcript {
        Transcript(
            entries: turns.map { turn in
                let segments = [Transcript.Segment.text(.init(content: turn.text))]
                return switch turn.role {
                case .system: .instructions(.init(segments: segments, toolDefinitions: []))
                case .user: .prompt(.init(segments: segments))
                case .assistant: .response(.init(assetIDs: [], segments: segments))
                }
            })
    }

    private static func failure(_ error: LanguageModelSession.GenerationError) -> AgentFailure {
        switch error {
        case .exceededContextWindowSize: AgentFailure(.resourceExhausted, "The text is too long for this model")
        case .unsupportedLanguageOrLocale: AgentFailure(.unsupported, "Apple's model does not support this language")
        case .guardrailViolation, .refusal: AgentFailure(.unsupported, "Apple's model declined to answer")
        case .rateLimited, .concurrentRequests: AgentFailure(.resourceExhausted, "Apple's model is busy")
        default: AgentFailure(.unknown, error.localizedDescription)
        }
    }
}
