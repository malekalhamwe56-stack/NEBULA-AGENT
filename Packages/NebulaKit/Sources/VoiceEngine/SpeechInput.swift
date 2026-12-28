#if os(iOS)
import AVFoundation
import AgentCore
import Foundation
import Speech

public enum SpeechEvent: Hashable, Sendable {
    /// The whole utterance so far. Later events may still change it.
    case partial(String)
    case final(String)
}

/// Turns microphone buffers into text with whichever engine the plan names.
actor SpeechInput {
    private var finishInput: (@Sendable () async -> Void)?
    private var worker: Task<Void, Never>?

    static func support() async -> SpeechSupport {
        let recognizers = SFSpeechRecognizer.supportedLocales()
        return SpeechSupport(
            transcriber: SpeechTranscriber.isAvailable ? await SpeechTranscriber.supportedLocales : [],
            dictation: await DictationTranscriber.supportedLocales, recognizer: Array(recognizers),
            recognizerOnDevice: recognizers.filter { ["ar", "en"].contains($0.language.languageCode?.identifier ?? "") }
                .filter { SFSpeechRecognizer(locale: $0)?.supportsOnDeviceRecognition == true })
    }

    /// Only the older recognizer needs its own permission. iOS shows the question once.
    static func authorize() async -> Bool {
        await withCheckedContinuation { continuation in
            SFSpeechRecognizer.requestAuthorization { @Sendable status in continuation.resume(returning: status == .authorized) }
        }
    }

    /// Downloads Apple's speech model for the language if it is missing. Throws when iOS lists a
    /// language it cannot deliver, which has happened with Arabic, so the caller can fall back.
    static func prepare(_ plan: SpeechPlan) async throws {
        let module: (any SpeechModule)? =
            switch plan.engine {
            case .transcriber: SpeechTranscriber(locale: plan.locale, preset: .progressiveTranscription)
            case .dictation: DictationTranscriber(locale: plan.locale, preset: .progressiveLongDictation)
            case .recognizer: nil
            }
        guard let module else { return }
        if let request = try await AssetInventory.assetInstallationRequest(supporting: [module]) { try await request.downloadAndInstall() }
        guard await AssetInventory.status(forModules: [module]) == .installed else {
            throw AgentFailure(.unsupported, "The speech model for \(plan.locale.identifier) is not available")
        }
    }

    func start(_ plan: SpeechPlan, audio: AsyncStream<AudioChunk>, format: AVAudioFormat) async throws -> AsyncThrowingStream<SpeechEvent, any Error> {
        switch plan.engine {
        case .transcriber:
            let module = SpeechTranscriber(locale: plan.locale, preset: .progressiveTranscription)
            let results = AsyncThrowingStream<(String, Bool), any Error> { continuation in
                let task = Task {
                    do {
                        for try await result in module.results { continuation.yield((String(result.text.characters), result.isFinal)) }
                        continuation.finish()
                    } catch { continuation.finish(throwing: error) }
                }
                continuation.onTermination = { _ in task.cancel() }
            }
            return try await analyze(module, results: results, audio: audio, format: format)
        case .dictation:
            let module = DictationTranscriber(locale: plan.locale, preset: .progressiveLongDictation)
            let results = AsyncThrowingStream<(String, Bool), any Error> { continuation in
                let task = Task {
                    do {
                        for try await result in module.results { continuation.yield((String(result.text.characters), result.isFinal)) }
                        continuation.finish()
                    } catch { continuation.finish(throwing: error) }
                }
                continuation.onTermination = { _ in task.cancel() }
            }
            return try await analyze(module, results: results, audio: audio, format: format)
        case .recognizer:
            return try recognize(plan, audio: audio)
        }
    }

    /// No more audio: deliver what is left, then end the stream.
    func finish() async {
        await finishInput?()
        finishInput = nil
    }

    func cancel() {
        worker?.cancel()
        worker = nil
        finishInput = nil
    }

    // MARK: SpeechAnalyzer

    private func analyze(
        _ module: any SpeechModule, results: AsyncThrowingStream<(String, Bool), any Error>, audio: AsyncStream<AudioChunk>, format: AVAudioFormat
    ) async throws -> AsyncThrowingStream<SpeechEvent, any Error> {
        let analyzer = SpeechAnalyzer(modules: [module])
        guard let target = await SpeechAnalyzer.bestAvailableAudioFormat(compatibleWith: [module]) else {
            throw AgentFailure(.unsupported, "No audio format fits the speech model")
        }
        let (input, feed) = AsyncStream<AnalyzerInput>.makeStream()
        let converter = try BufferConverter(from: format, to: target)
        worker = Task {
            for await chunk in audio {
                if Task.isCancelled { break }
                if let buffer = converter.convert(chunk.buffer) { feed.yield(AnalyzerInput(buffer: buffer)) }
            }
            feed.finish()
        }
        try await analyzer.start(inputSequence: input)
        finishInput = {
            feed.finish()
            try? await analyzer.finalizeAndFinishThroughEndOfInput()
        }
        return AsyncThrowingStream { continuation in
            let task = Task {
                var settled = ""
                do {
                    for try await (text, isFinal) in results {
                        if isFinal {
                            settled += text
                            continuation.yield(.partial(settled))
                        } else {
                            continuation.yield(.partial(settled + text))
                        }
                    }
                    continuation.yield(.final(settled))
                    continuation.finish()
                } catch { continuation.finish(throwing: error) }
            }
            continuation.onTermination = { reason in
                task.cancel()
                if case .cancelled = reason { Task { await analyzer.cancelAndFinishNow() } }
            }
        }
    }

    // MARK: SFSpeechRecognizer

    private func recognize(_ plan: SpeechPlan, audio: AsyncStream<AudioChunk>) throws -> AsyncThrowingStream<SpeechEvent, any Error> {
        guard let recognizer = SFSpeechRecognizer(locale: plan.locale), recognizer.isAvailable else {
            throw AgentFailure(.unsupported, "Speech recognition for \(plan.locale.identifier) is not available now")
        }
        let session = RecognizerSession(onDevice: plan.isOnDevice)
        worker = Task {
            for await chunk in audio {
                if Task.isCancelled { break }
                session.append(chunk.buffer)
            }
            session.endAudio()
        }
        finishInput = { session.endAudio() }
        return AsyncThrowingStream { continuation in
            session.start(with: recognizer) { result in
                switch result {
                case .success(let event):
                    continuation.yield(event)
                    if case .final = event { continuation.finish() }
                case .failure(let error): continuation.finish(throwing: error)
                }
            }
            continuation.onTermination = { _ in session.cancel() }
        }
    }
}

/// Buffers cross from the audio thread once and are never written to again.
struct AudioChunk: @unchecked Sendable {
    let buffer: AVAudioPCMBuffer
}

/// Speech's request and task objects are not Sendable; every use goes through the lock.
private final class RecognizerSession: @unchecked Sendable {
    private let lock = NSLock()
    private let request = SFSpeechAudioBufferRecognitionRequest()
    private var task: SFSpeechRecognitionTask?
    private var hasEnded = false

    init(onDevice: Bool) {
        request.shouldReportPartialResults = true
        request.requiresOnDeviceRecognition = onDevice
        request.addsPunctuation = true
        request.taskHint = .dictation
    }

    func start(with recognizer: SFSpeechRecognizer, handler: @escaping @Sendable (Result<SpeechEvent, any Error>) -> Void) {
        let started = recognizer.recognitionTask(with: request) { @Sendable result, error in
            if let result {
                let text = result.bestTranscription.formattedString
                handler(.success(result.isFinal ? .final(text) : .partial(text)))
            } else if let error {
                handler(.failure(error))
            }
        }
        lock.withLock { task = started }
    }

    func append(_ buffer: AVAudioPCMBuffer) { lock.withLock { if !hasEnded { request.append(buffer) } } }

    func endAudio() {
        lock.withLock {
            guard !hasEnded else { return }
            hasEnded = true
            request.endAudio()
        }
    }

    func cancel() { lock.withLock { task?.cancel() } }
}

/// Converts the microphone format to the one the speech model wants. Used by one task only.
private final class BufferConverter: @unchecked Sendable {
    private let converter: AVAudioConverter
    private let target: AVAudioFormat

    init(from source: AVAudioFormat, to target: AVAudioFormat) throws {
        guard let converter = AVAudioConverter(from: source, to: target) else {
            throw AgentFailure(.unsupported, "The microphone format cannot be converted")
        }
        converter.primeMethod = .none
        self.converter = converter
        self.target = target
    }

    func convert(_ buffer: AVAudioPCMBuffer) -> AVAudioPCMBuffer? {
        if buffer.format == target { return buffer }
        let capacity = AVAudioFrameCount(Double(buffer.frameLength) * target.sampleRate / buffer.format.sampleRate + 16)
        guard let output = AVAudioPCMBuffer(pcmFormat: target, frameCapacity: capacity) else { return nil }
        let source = OneBuffer(buffer)
        var error: NSError?
        let status = converter.convert(to: output, error: &error) { _, state in
            guard let next = source.take() else {
                state.pointee = .noDataNow
                return nil
            }
            state.pointee = .haveData
            return next
        }
        return status == .error || output.frameLength == 0 ? nil : output
    }

    /// The converter asks for input synchronously, on the same thread, until there is none.
    private final class OneBuffer: @unchecked Sendable {
        private var buffer: AVAudioPCMBuffer?
        init(_ buffer: AVAudioPCMBuffer) { self.buffer = buffer }
        func take() -> AVAudioPCMBuffer? {
            defer { buffer = nil }
            return buffer
        }
    }
}
#endif
