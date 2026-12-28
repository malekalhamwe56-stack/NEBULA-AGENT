import AgentCore
import Foundation

/// How a language will be recognized, decided from what this phone reports, never assumed.
public struct SpeechPlan: Hashable, Sendable {
    public enum Engine: String, Hashable, Sendable {
        /// iOS 26 SpeechAnalyzer: long-form, on the device.
        case transcriber
        /// The keyboard's dictation model through SpeechAnalyzer, on the device.
        case dictation
        /// SFSpeechRecognizer: on the device for some languages, Apple's servers for the others.
        case recognizer
    }

    public let engine: Engine
    public let locale: Locale
    public let isOnDevice: Bool

    public init(engine: Engine, locale: Locale, isOnDevice: Bool) {
        self.engine = engine
        self.locale = locale
        self.isOnDevice = isOnDevice
    }
}

public struct SpeechSupport: Hashable, Sendable {
    public var transcriber: [Locale]
    public var dictation: [Locale]
    public var recognizer: [Locale]
    public var recognizerOnDevice: [Locale]

    public init(transcriber: [Locale] = [], dictation: [Locale] = [], recognizer: [Locale] = [], recognizerOnDevice: [Locale] = []) {
        self.transcriber = transcriber
        self.dictation = dictation
        self.recognizer = recognizer
        self.recognizerOnDevice = recognizerOnDevice
    }

    /// Levantine locales first, then the closest widely supported Arabic.
    static let arabicPreference = ["SY", "LB", "JO", "PS", "SA", "AE", "EG"]
    static let englishPreference = ["US", "GB", "AU"]

    /// On-device engines win. A server engine is offered only when nothing on the device covers the language.
    public func plan(for language: CommandLanguage) -> SpeechPlan? {
        if let locale = best(transcriber, language) { return SpeechPlan(engine: .transcriber, locale: locale, isOnDevice: true) }
        if let locale = best(dictation, language) { return SpeechPlan(engine: .dictation, locale: locale, isOnDevice: true) }
        if let locale = best(recognizerOnDevice, language) { return SpeechPlan(engine: .recognizer, locale: locale, isOnDevice: true) }
        if let locale = best(recognizer, language) { return SpeechPlan(engine: .recognizer, locale: locale, isOnDevice: false) }
        return nil
    }

    private func best(_ locales: [Locale], _ language: CommandLanguage) -> Locale? {
        let code = language == .english ? "en" : "ar"
        let order = language == .english ? Self.englishPreference : Self.arabicPreference
        return locales.filter { $0.language.languageCode?.identifier == code }.min { rank($0, order) < rank($1, order) }
    }

    private func rank(_ locale: Locale, _ order: [String]) -> Int {
        let region = locale.region?.identifier ?? locale.language.region?.identifier ?? ""
        return order.firstIndex(of: region) ?? order.count
    }
}

public enum VoiceState: String, Sendable {
    case idle, preparing, listening, finishing, speaking, failed
}

/// Decides from sound levels when someone starts talking over the agent. It adapts to the room,
/// so a fan or a café does not count as speech.
public struct VoiceActivityDetector: Sendable {
    private var noise: Float = 0.01
    private var loudFrames = 0
    private let requiredFrames: Int

    public init(requiredFrames: Int = 4) {
        self.requiredFrames = requiredFrames
    }

    /// Feed one level per audio buffer (0...1). True once speech has clearly begun.
    public mutating func feed(_ level: Float) -> Bool {
        if level > max(0.035, noise * 3.2) {
            loudFrames += 1
        } else {
            loudFrames = 0
            noise = noise * 0.95 + level * 0.05
        }
        return loudFrames >= requiredFrames
    }

    public mutating func reset() { loudFrames = 0 }
}
