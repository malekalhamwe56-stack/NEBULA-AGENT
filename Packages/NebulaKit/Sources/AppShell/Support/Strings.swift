#if os(iOS)
import AgentCore
import SwiftUI

public enum AppLanguage: String, CaseIterable, Codable, Sendable {
    case system, arabic, english

    var resolved: CommandLanguage {
        switch self {
        case .arabic: .arabic
        case .english: .english
        case .system: Locale.preferredLanguages.first?.hasPrefix("ar") == true ? .arabic : .english
        }
    }
}

/// Looks texts up in the language chosen inside the app, which may differ from the phone's.
struct Strings: Sendable {
    let language: CommandLanguage
    private let bundle: Bundle

    init(_ language: CommandLanguage) {
        self.language = language.reply
        let code = language.reply == .arabic ? "ar" : "en"
        bundle = Bundle.module.path(forResource: code, ofType: "lproj").flatMap(Bundle.init(path:)) ?? .module
    }

    var locale: Locale { Locale(identifier: language == .arabic ? "ar" : "en") }
    var direction: LayoutDirection { language == .arabic ? .rightToLeft : .leftToRight }

    func callAsFunction(_ key: String) -> String { bundle.localizedString(forKey: key, value: nil, table: nil) }

    func callAsFunction(_ key: String, _ arguments: any CVarArg...) -> String {
        String(format: self(key), locale: locale, arguments: arguments)
    }

    /// Nil when the key has no translation, so callers can fall back to plain text.
    func optional(_ key: String) -> String? {
        let text = self(key)
        return text == key ? nil : text
    }

    func bytes(_ count: Int64) -> String { count.formatted(.byteCount(style: .file).locale(locale)) }

    func number(_ value: Double, digits: Int = 1) -> String { value.formatted(.number.precision(.fractionLength(0...digits)).locale(locale)) }

    func seconds(_ value: TimeInterval) -> String {
        value < 60
            ? Duration.seconds(value).formatted(.units(allowed: [.seconds], width: .abbreviated, fractionalPart: .show(length: value < 10 ? 1 : 0)).locale(locale))
            : Duration.seconds(value).formatted(.units(allowed: [.minutes, .seconds], width: .abbreviated).locale(locale))
    }

    func date(_ date: Date, hasTime: Bool) -> String {
        let base = Date.FormatStyle(locale: locale).weekday(.wide).day().month(.wide)
        return date.formatted(hasTime ? base.hour().minute() : base)
    }
}

extension EnvironmentValues {
    @Entry var strings = Strings(.english)
}
#endif
