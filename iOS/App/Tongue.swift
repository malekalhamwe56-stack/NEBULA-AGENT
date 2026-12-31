// Added in this copy of Mobile Dive (Apache 2.0). See NOTICE.
import Foundation

/// The app's own words in the language iOS opened it in. The code keeps every
/// sentence in English, so checks, logs and reports stay the same, and a
/// sentence is turned over right before somebody reads or hears it.
///
/// Words in SwiftUI titles are looked up by SwiftUI in the same file. This is
/// for the rest: errors, steps, notifications and spoken answers.
func tr(_ text: String) -> String { Tongue.current?.say(text) ?? text }

struct Tongue: @unchecked Sendable {
    private let whole: [String: String]
    /// "%lld taps on %@": sentences with something filled in.
    private let shapes: [(find: NSRegularExpression, say: String)]

    static let current: Tongue? = {
        guard Bundle.main.preferredLocalizations.first?.hasPrefix("ar") == true,
              let file = Bundle.main.url(forResource: "Localizable", withExtension: "strings", subdirectory: nil, localization: "ar"),
              let data = try? Data(contentsOf: file), let words = (try? PropertyListSerialization.propertyList(from: data, format: nil)) as? [String: String] else { return nil }
        return Tongue(words)
    }()

    init(_ words: [String: String]) {
        whole = words
        // The most telling sentence first, so "%@ price" can't take what "Your %@ price" means.
        let open = words.filter { $0.key.contains("%@") || $0.key.contains("%lld") }
            .sorted { (Self.fixed($0.key), $0.key) > (Self.fixed($1.key), $1.key) }
        shapes = open.compactMap { key, say in
            guard Self.fixed(key) > 2 else { return nil }
            let shape = NSRegularExpression.escapedPattern(for: key.replacingOccurrences(of: "%%", with: "%"))
                .replacingOccurrences(of: "%@", with: "(.+?)").replacingOccurrences(of: "%lld", with: "(-?\\d+)")
            return (try? NSRegularExpression(pattern: "^" + shape + "$", options: .dotMatchesLineSeparators)).map { ($0, say) }
        }
    }
    private static func fixed(_ key: String) -> Int {
        key.replacingOccurrences(of: "%@", with: "").replacingOccurrences(of: "%lld", with: "").count { $0.isLetter }
    }

    func say(_ text: String) -> String {
        if let known = whole[text] { return known }
        for (find, say) in shapes {
            guard let found = find.firstMatch(in: text, range: NSRange(text.startIndex..., in: text)) else { continue }
            let parts = (1..<found.numberOfRanges).map { Range(found.range(at: $0), in: text).map { self.say(String(text[$0])) } ?? "" }
            return Self.fill(say, parts)
        }
        return text
    }
    /// `%@`, `%lld` and, where the order differs, `%2$@`.
    private static func fill(_ say: String, _ parts: [String]) -> String {
        var out = "", rest = say[...], next = 0
        while let mark = rest.firstIndex(of: "%") {
            out += rest[..<mark]
            rest = rest[rest.index(after: mark)...]
            if rest.first == "%" { out += "%"; rest.removeFirst(); continue }
            var place = next
            if let digit = rest.first?.wholeNumberValue, rest.dropFirst().first == "$" { place = digit - 1; rest = rest.dropFirst(2) } else { next += 1 }
            if parts.indices.contains(place) { out += parts[place] }
            rest = rest.hasPrefix("lld") ? rest.dropFirst(3) : rest.dropFirst()
        }
        return out + rest
    }
}

/// The language its owner speaks to Local and to Claude. The other two find
/// out by themselves.
enum SpokenTongue: String, CaseIterable, Identifiable, Sendable {
    case automatic = "", arabic = "ar", english = "en"
    var id: String { rawValue }
    static let slot = "flight.tongue"
    static var chosen: Self { UserDefaults.standard.string(forKey: slot).flatMap(Self.init) ?? .automatic }

    /// What to ask iOS for, best first. Arabic is offered for some countries
    /// only, so a phone set to another one still gets it.
    static var wanted: [Locale] {
        let own = Locale.current, code = own.language.languageCode
        switch chosen {
        case .automatic: return code == .arabic ? [own] + arab : [own]
        case .arabic: return (code == .arabic ? [own] : []) + arab
        case .english: return (code == .english ? [own] : []) + [Locale(identifier: "en-US")]
        }
    }
    private static let arab = ["ar-SA", "ar-AE"].map(Locale.init(identifier:))
    static var code: Locale.LanguageCode? { wanted.first?.language.languageCode }
}
