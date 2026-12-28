#if os(iOS)
import AVFoundation
import AgentCore
import Foundation
import Observation
import Speech

/// The microphone and the voice. It listens only between `startListening` and `stop`, and the
/// interface shows that state for as long as it lasts.
@MainActor
@Observable
public final class VoiceEngine {
    public private(set) var state: VoiceState = .idle
    public private(set) var transcript = ""
    /// 0...1, for the orb.
    public private(set) var level: Float = 0
    public private(set) var plan: SpeechPlan?
    public private(set) var failure: AgentFailure?
    public private(set) var inputName: String?
    /// The person agreed that Apple's servers may recognize a language this phone cannot.
    @ObservationIgnored public var allowsServerRecognition = false
    /// Keep the microphone open while the agent speaks, so it can be interrupted by voice.
    @ObservationIgnored public var allowsBargeIn = true
    @ObservationIgnored public var onFinal: ((String) -> Void)?
    @ObservationIgnored public var onBargeIn: (() -> Void)?

    @ObservationIgnored private let engine = AVAudioEngine()
    @ObservationIgnored private let input = SpeechInput()
    @ObservationIgnored private let speaker = Speaker()
    @ObservationIgnored private var listening: Task<Void, Never>?
    @ObservationIgnored private var support: SpeechSupport?
    @ObservationIgnored private var feed: AsyncStream<AudioChunk>.Continuation?
    @ObservationIgnored private var detector = VoiceActivityDetector()
    @ObservationIgnored private var isTapInstalled = false
    @ObservationIgnored private var observers: [any NSObjectProtocol] = []
    @ObservationIgnored private var failedEngines: Set<SpeechPlan.Engine> = []

    public init() {
        speaker.onFinish = { [weak self] in self?.speechEnded() }
        observeSession()
    }

    // MARK: Listening

    public func speechPlan(for language: CommandLanguage) async -> SpeechPlan? {
        var known: SpeechSupport
        if let support { known = support } else { known = await SpeechInput.support() }
        support = known
        // An engine that listed a language but could not deliver it is not offered again.
        if failedEngines.contains(.transcriber) { known.transcriber = [] }
        if failedEngines.contains(.dictation) { known.dictation = [] }
        return known.plan(for: language)
    }

    public func startListening(_ language: CommandLanguage) {
        guard state != .listening, state != .preparing else { return }
        speaker.stop()
        listening?.cancel()
        failure = nil
        transcript = ""
        state = .preparing
        listening = Task { await listen(language) }
    }

    /// Push-to-talk was released: finish the sentence and deliver it.
    public func finishListening() {
        guard state == .listening else { return cancelListening() }
        state = .finishing
        feed?.finish()
        feed = nil
        stopMicrophone()
        Task { await input.finish() }
    }

    public func cancelListening() {
        listening?.cancel()
        listening = nil
        feed?.finish()
        feed = nil
        stopMicrophone()
        Task { await input.cancel() }
        if state != .speaking { state = .idle }
    }

    private func listen(_ language: CommandLanguage) async {
        do {
            guard await AVAudioApplication.requestRecordPermission() else { throw AgentFailure(.permissionDenied, "microphone") }
            let plan = try await readyPlan(language)
            self.plan = plan
            if plan.engine == .recognizer, await !SpeechInput.authorize() { throw AgentFailure(.permissionDenied, "speechRecognition") }
            try Task.checkCancellation()
            let (audio, continuation) = AsyncStream<AudioChunk>.makeStream(bufferingPolicy: .bufferingNewest(64))
            feed = continuation
            let format = try startMicrophone()
            let events = try await input.start(plan, audio: audio, format: format)
            try Task.checkCancellation()
            state = .listening
            var last = ""
            for try await event in events {
                switch event {
                case .partial(let text):
                    last = text
                    transcript = text
                case .final(let text):
                    last = text.isEmpty ? last : text
                }
            }
            guard !Task.isCancelled else { return }
            stopMicrophone()
            state = .idle
            let text = last.trimmingCharacters(in: .whitespacesAndNewlines)
            transcript = text
            if !text.isEmpty { onFinal?(text) }
        } catch {
            guard !Task.isCancelled else { return }
            stopMicrophone()
            // Recognition reports "no speech" as an error; words that did arrive still count.
            if state == .finishing, !transcript.isEmpty {
                state = .idle
                onFinal?(transcript)
                return
            }
            failure = AgentFailure.classify(error)
            state = .failed
        }
    }

    /// Falls through to the next engine when iOS promises a language and then cannot install it.
    private func readyPlan(_ language: CommandLanguage) async throws -> SpeechPlan {
        while true {
            guard let plan = await speechPlan(for: language) else {
                throw AgentFailure(.unsupported, "This phone cannot recognize \(language.rawValue) speech")
            }
            guard plan.isOnDevice || allowsServerRecognition else {
                self.plan = plan
                throw AgentFailure(.permissionDenied, "server-speech")
            }
            do {
                try await SpeechInput.prepare(plan)
                return plan
            } catch {
                try Task.checkCancellation()
                guard plan.engine != .recognizer else { throw error }
                failedEngines.insert(plan.engine)
            }
        }
    }

    // MARK: Speaking

    /// Speaks sentence by sentence as the answer arrives.
    public func speak(_ sentence: String) {
        guard state != .listening, state != .preparing else { return }
        if state != .speaking {
            do { try configureSession() } catch { return }
            state = .speaking
            detector = VoiceActivityDetector()
            // With echo cancellation on, the microphone hears the person and not the phone.
            if allowsBargeIn, AVAudioApplication.shared.recordPermission == .granted { _ = try? startMicrophone() }
        }
        speaker.speak(sentence)
    }

    public func finishSpeaking() { speaker.markComplete() }

    public func stopSpeaking() {
        speaker.stop()
        if state == .speaking { speechEnded() }
    }

    public func stop() {
        stopSpeaking()
        cancelListening()
        state = .idle
        deactivateSession()
    }

    private func speechEnded() {
        guard state == .speaking else { return }
        stopMicrophone()
        state = .idle
        deactivateSession()
    }

    // MARK: Audio

    private func configureSession() throws {
        let session = AVAudioSession.sharedInstance()
        try session.setCategory(.playAndRecord, mode: .voiceChat, options: [.allowBluetoothHFP, .allowBluetoothA2DP, .defaultToSpeaker, .duckOthers])
        try session.setActive(true)
        inputName = session.currentRoute.inputs.first?.portName
    }

    private func deactivateSession() {
        guard state == .idle else { return }
        try? AVAudioSession.sharedInstance().setActive(false, options: .notifyOthersOnDeactivation)
    }

    private func startMicrophone() throws -> AVAudioFormat {
        try configureSession()
        let node = engine.inputNode
        if !engine.isRunning, !node.isVoiceProcessingEnabled {
            // Echo cancellation and noise suppression. Some routes refuse it; plain input still works.
            try? node.setVoiceProcessingEnabled(true)
        }
        let format = node.outputFormat(forBus: 0)
        guard format.sampleRate > 0, format.channelCount > 0 else { throw AgentFailure(.unsupported, "No microphone is available") }
        if !isTapInstalled {
            let sink = LevelSink { [weak self] chunk, level in
                Task { @MainActor in self?.received(chunk, level: level) }
            }
            node.installTap(onBus: 0, bufferSize: 1024, format: format, block: sink.block)
            isTapInstalled = true
        }
        if !engine.isRunning {
            engine.prepare()
            try engine.start()
        }
        return format
    }

    private func received(_ chunk: AudioChunk, level newLevel: Float) {
        level = level * 0.6 + newLevel * 0.4
        if state == .speaking {
            if detector.feed(newLevel) {
                detector.reset()
                stopSpeaking()
                onBargeIn?()
            }
        } else {
            feed?.yield(chunk)
        }
    }

    private func stopMicrophone() {
        if isTapInstalled {
            engine.inputNode.removeTap(onBus: 0)
            isTapInstalled = false
        }
        if engine.isRunning { engine.stop() }
        level = 0
    }

    private func observeSession() {
        let center = NotificationCenter.default
        observers.append(
            center.addObserver(forName: AVAudioSession.interruptionNotification, object: nil, queue: .main) { [weak self] note in
                let began = (note.userInfo?[AVAudioSessionInterruptionTypeKey] as? UInt) == AVAudioSession.InterruptionType.began.rawValue
                MainActor.assumeIsolated { if began { self?.stop() } }
            })
        observers.append(
            center.addObserver(forName: AVAudioSession.routeChangeNotification, object: nil, queue: .main) { [weak self] _ in
                MainActor.assumeIsolated { self?.inputName = AVAudioSession.sharedInstance().currentRoute.inputs.first?.portName }
            })
    }
}

/// Builds the tap callback outside any actor, because it runs on the audio thread.
private struct LevelSink: Sendable {
    let deliver: @Sendable (AudioChunk, Float) -> Void

    var block: AVAudioNodeTapBlock {
        { buffer, _ in deliver(AudioChunk(buffer: buffer), Self.level(of: buffer)) }
    }

    private static func level(of buffer: AVAudioPCMBuffer) -> Float {
        guard let samples = buffer.floatChannelData?[0], buffer.frameLength > 0 else { return 0 }
        var sum: Float = 0
        for index in 0..<Int(buffer.frameLength) { sum += samples[index] * samples[index] }
        return min(1, (sum / Float(buffer.frameLength)).squareRoot() * 6)
    }
}

/// Speaks mixed Arabic and English with a voice for each.
@MainActor
private final class Speaker: NSObject, AVSpeechSynthesizerDelegate {
    var onFinish: (() -> Void)?
    private let synthesizer = AVSpeechSynthesizer()
    private var waiting = 0
    private var isComplete = false

    override init() {
        super.init()
        synthesizer.delegate = self
        synthesizer.usesApplicationAudioSession = true
    }

    func speak(_ text: String) {
        isComplete = false
        for run in LanguageDetector.runs(text) {
            let utterance = AVSpeechUtterance(string: run.text)
            utterance.voice = Self.voice(for: run.language)
            utterance.prefersAssistiveTechnologySettings = true
            waiting += 1
            synthesizer.speak(utterance)
        }
    }

    func markComplete() {
        isComplete = true
        finishIfDone()
    }

    func stop() {
        waiting = 0
        isComplete = false
        synthesizer.stopSpeaking(at: .immediate)
    }

    private func finishIfDone() {
        guard isComplete, waiting == 0 else { return }
        isComplete = false
        onFinish?()
    }

    private static func voice(for language: CommandLanguage) -> AVSpeechSynthesisVoice? {
        let prefix = language == .english ? "en" : "ar"
        let voices = AVSpeechSynthesisVoice.speechVoices().filter { $0.language.hasPrefix(prefix) }
        return voices.max { $0.quality.rawValue < $1.quality.rawValue } ?? AVSpeechSynthesisVoice(language: prefix == "en" ? "en-US" : "ar-001")
    }

    nonisolated func speechSynthesizer(_ synthesizer: AVSpeechSynthesizer, didFinish utterance: AVSpeechUtterance) {
        Task { @MainActor in
            waiting = max(0, waiting - 1)
            finishIfDone()
        }
    }
}
#endif
