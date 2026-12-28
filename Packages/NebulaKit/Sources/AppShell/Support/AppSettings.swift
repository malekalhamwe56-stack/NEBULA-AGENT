#if os(iOS)
import AgentCore
import ModelRuntime
import Observation
import Persistence
import SwiftUI

public enum Appearance: String, CaseIterable, Codable, Sendable {
    case system, light, dark

    var scheme: ColorScheme? {
        switch self {
        case .system: nil
        case .light: .light
        case .dark: .dark
        }
    }
}

/// Everything the person can choose. Saved as one small value in UserDefaults; the token goes to the Keychain.
@MainActor
@Observable
final class AppSettings {
    struct Values: Codable, Equatable {
        var language = AppLanguage.system
        var appearance = Appearance.system
        var voiceLanguage = CommandLanguage.arabic
        var modelChoice = ModelChoice.automatic
        var usesSystemModel = true
        var confirmsReversible = false
        var speaksAnswers = true
        var allowsBargeIn = true
        var allowsServerSpeech = false
        var semanticMemory = false
        var hasFinishedOnboarding = false
        var disabledSkills: Set<String> = []
    }

    var values: Values {
        didSet {
            guard values != oldValue else { return }
            defaults.set(try? JSONEncoder().encode(values), forKey: Self.key)
        }
    }
    /// Never saved: every launch starts with a normal session.
    var isPrivate = false

    @ObservationIgnored private let defaults: UserDefaults
    @ObservationIgnored private let keychain = Keychain()
    private static let key = "nebula.settings.v1"
    nonisolated static let tokenAccount = "huggingface-token"

    init(defaults: UserDefaults = .standard) {
        self.defaults = defaults
        values = defaults.data(forKey: Self.key).flatMap { try? JSONDecoder().decode(Values.self, from: $0) } ?? Values()
        if defaults.data(forKey: Self.key) == nil { values.voiceLanguage = AppLanguage.system.resolved }
    }

    var strings: Strings { Strings(values.language.resolved) }

    var hasToken: Bool { keychain.value(for: Self.tokenAccount) != nil }

    func setToken(_ token: String?) throws { try keychain.set(token, for: Self.tokenAccount) }
}
#endif
