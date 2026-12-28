import AgentCore
import Foundation

/// Identifiers of the built-in tools, in one place so the planner and the tools cannot drift apart.
public enum ToolID {
    public static let remindersCreate = "reminders.create"
    public static let remindersUpdate = "reminders.update"
    public static let remindersComplete = "reminders.complete"
    public static let remindersList = "reminders.list"
    public static let calendarCreate = "calendar.create"
    public static let calendarUpdate = "calendar.update"
    public static let calendarList = "calendar.list"
    public static let contactsSearch = "contacts.search"
    public static let phoneCall = "phone.call"
    public static let messageCompose = "message.compose"
    public static let mailCompose = "mail.compose"
    public static let mapsNavigate = "maps.navigate"
    public static let webOpen = "web.open"
    public static let webSearch = "web.search"
    public static let webExtract = "web.extract"
    public static let webFillForm = "web.fill_form"
    public static let webSubmitForm = "web.submit_form"
    public static let clipboardRead = "clipboard.read"
    public static let clipboardWrite = "clipboard.write"
    public static let shortcutsRun = "shortcuts.run"
    public static let appOpen = "app.open"
    public static let documentExtract = "document.extract"
    public static let imageAnalyze = "image.analyze"
    public static let imageCompare = "image.compare"
    public static let textAnalyze = "text.analyze"
    public static let textTranslate = "text.translate"
    public static let reportSave = "report.save"
    public static let filesList = "files.list"
    public static let filesDelete = "files.delete"
    public static let memorySearch = "memory.search"
}

public struct ToolIntent: Hashable, Sendable {
    public let toolID: String
    public let arguments: JSONValue

    public init(_ toolID: String, _ arguments: JSONValue) {
        self.toolID = toolID
        self.arguments = arguments
    }
}

/// Something iOS does not let any app do. The UI explains it and offers the alternative.
public enum UnsupportedRequest: String, Codable, CaseIterable, Sendable {
    case controlOtherApps, readOtherAppMessages, toggleSystemSettings, backgroundScreenshots, silentSending, purchases,
        timers
}

public enum RoutedIntent: Hashable, Sendable {
    case tools([ToolIntent])
    case needsDetail(toolID: String, missing: [String])
    case unsupported(UnsupportedRequest)
    case none
}

/// Handles everyday commands with plain rules, in English, Arabic and Levantine.
/// No model runs for these, so they are instant and work before any model is downloaded.
public struct IntentRouter: Sendable {
    private let parser = MomentParser()

    public init() {}

    public func route(_ command: String, now: Date, calendar: Calendar) -> RoutedIntent {
        let (base, corrections) = CorrectionSplitter.split(command)
        let input = Phrase(base)
        guard !input.tokens.isEmpty else { return .none }
        if let request = unsupported(input) { return .unsupported(request) }

        var moment = parser.parse(input.tokens)
        for correction in corrections {
            let later = parser.parse(correction)
            moment = MomentParser.Result(
                moment: moment.moment.overridden(by: later.moment), consumed: moment.consumed)
        }
        let date = moment.moment.resolve(now: now, calendar: calendar)
        let context = Context(moment: moment, date: date, calendar: calendar, now: now)

        for rule in rules {
            let result = rule(input, context)
            if result != .none { return result }
        }
        return .none
    }

    private struct Context {
        let moment: MomentParser.Result
        let date: Date?
        let calendar: Calendar
        let now: Date

        func iso(_ date: Date) -> JSONValue { .string(ISODate.string(date, timeZone: calendar.timeZone)) }
    }

    private var rules: [(Phrase, Context) -> RoutedIntent] {
        [translate, lists, reminder, event, messageOrMail, call, clipboard, shortcut, navigate, open, search, contact]
    }

    // MARK: Limits of iOS

    private func unsupported(_ input: Phrase) -> UnsupportedRequest? {
        if input.has(["wifi", "wi-fi", "bluetooth", "airplane mode", "الواي فاي", "واي فاي", "البلوتوث", "وضع الطيران"]),
            input.has(["turn on", "turn off", "enable", "disable", "switch off", "switch on", "شغل", "طفي", "اطفي", "سكر", "فعل", "عطل"])
        {
            return .toggleSystemSettings
        }
        if input.has(["read", "show", "اقرا", "اقرالي", "فرجيني"]),
            input.has(["whatsapp messages", "my whatsapp", "my messages", "my texts", "رسائل الواتساب", "رسايل الواتساب", "رسايلي", "رسائلي"])
        {
            return .readOtherAppMessages
        }
        if input.has(["tap", "press", "click", "scroll", "اضغط", "كبس", "انقر"]), input.has(["in", "inside", "app", "تطبيق", "جوا", "برنامج"]) {
            return .controlOtherApps
        }
        if input.has(["set a timer", "start a timer", "timer for", "set an alarm", "شغل مؤقت", "حط مؤقت", "حط منبه", "شغل منبه"]) {
            return .timers
        }
        if input.has(["without asking me", "without confirmation", "without asking", "بدون ما تسالني", "بدون تاكيد"]),
            input.has(["send", "email", "text", "ابعت", "ارسل"])
        {
            return .silentSending
        }
        if input.startsWith(["buy", "purchase", "اشتري", "اشتريلي"]) { return .purchases }
        return nil
    }

    // MARK: Rules

    private func translate(_ input: Phrase, _ context: Context) -> RoutedIntent {
        guard let end = input.end(of: ["translate", "ترجملي", "ترجمي", "ترجم"], onlyAtStart: true) else { return .none }
        let rest = Phrase(input.tokens[end...].map(\.raw).joined(separator: " "))
        let targets: [(String, [String])] = [
            ("ar", ["to arabic", "into arabic", "in arabic", "الى العربيه", "على العربي", "للعربيه", "للعربي", "بالعربي"]),
            ("en", ["to english", "into english", "in english", "الى الانجليزيه", "على الانجليزي", "للانجليزيه", "للانجليزي", "بالانجليزي"]),
        ]
        var words = rest.tokens.map(\.raw)
        var target: String?
        for (code, phrases) in targets {
            guard let range = phrases.lazy.compactMap({ rest.range(of: $0) }).first else { continue }
            target = code
            words.removeSubrange(range)
            break
        }
        let text = words.joined(separator: " ").trimmingCharacters(in: CharacterSet(charactersIn: " :\"“”«»"))
        guard !text.isEmpty else { return .needsDetail(toolID: ToolID.textTranslate, missing: ["text"]) }
        let opposite = LanguageDetector.detect(text) == .english ? "ar" : "en"
        return .tools([ToolIntent(ToolID.textTranslate, ["text": .string(text), "to": .string(target ?? opposite)])])
    }

    private func lists(_ input: Phrase, _ context: Context) -> RoutedIntent {
        let asks = input.has([
            "show", "list", "what's", "whats", "what is", "what are", "what do i have", "check", "read me", "my schedule", "my agenda",
            "شو", "شوف", "شوفلي", "اعرض", "اعرضلي", "فرجيني", "ورجيني", "ما هي", "اقرالي", "عندي", "مواعيدي", "تذكيراتي", "جدولي",
        ])
        guard asks, !input.has(["remind me", "ذكرني", "فكرني"]) else { return .none }
        let wantsEvents = input.has([
            "calendar", "schedule", "agenda", "events", "meetings", "appointments", "do i have", "التقويم", "تقويمي", "الرزنامه",
            "رزنامتي", "مواعيدي", "المواعيد", "مواعيد", "اجتماعاتي", "جدولي", "شو عندي",
        ])
        let wantsReminders = input.has(["reminders", "to-do", "todos", "tasks", "تذكيراتي", "التذكيرات", "تذكيرات", "مهامي", "المهام"])
        var intents: [ToolIntent] = []
        if wantsEvents {
            let start = context.date.map(context.calendar.startOfDay) ?? context.calendar.startOfDay(for: context.now)
            let days = input.has(["week", "الاسبوع", "هالاسبوع"]) && context.moment.moment.day == nil ? 7 : 1
            intents.append(ToolIntent(ToolID.calendarList, ["from": context.iso(start), "days": .int(days)]))
        }
        if wantsReminders { intents.append(ToolIntent(ToolID.remindersList, ["include_completed": false])) }
        return intents.isEmpty ? .none : .tools(intents)
    }

    private func reminder(_ input: Phrase, _ context: Context) -> RoutedIntent {
        guard
            let end = input.end(of: [
                "remind me to", "remind me about", "remind me that", "remind me", "create a reminder", "add a reminder", "set a reminder",
                "make a reminder", "new reminder", "create reminder", "add reminder", "set reminder", "ذكرني", "فكرني", "نبهني",
                "اعمل تذكير", "اعملي تذكير", "اعمللي تذكير", "سوي تذكير", "ضيف تذكير", "حط تذكير", "حطلي تذكير", "انشئ تذكير",
                "اضف تذكير", "تذكير جديد", "تذكير",
            ])
        else { return .none }
        let title = input.title(from: end, skipping: context.moment.consumed, dropping: ["to", "for", "about", "that", "انو", "انه", "اني", "ب", "بخصوص", "عن", "ل"])
        guard !title.isEmpty else { return .needsDetail(toolID: ToolID.remindersCreate, missing: ["title"]) }
        var arguments: [String: JSONValue] = ["title": .string(title)]
        if let date = context.date {
            arguments["due"] = context.iso(date)
            arguments["has_time"] = .bool(context.moment.moment.hasTime)
        }
        return .tools([ToolIntent(ToolID.remindersCreate, .object(arguments))])
    }

    private func event(_ input: Phrase, _ context: Context) -> RoutedIntent {
        guard
            let end = input.end(of: [
                "add to my calendar", "schedule a meeting", "schedule an appointment", "schedule an event", "schedule", "create an event",
                "add an event", "new event", "create a meeting", "add a meeting", "add an appointment", "ضيف موعد", "اضف موعد", "اعمل موعد",
                "حط موعد", "حطلي موعد", "سجل موعد", "سجلي موعد", "انشئ موعد", "ضيف اجتماع", "اعمل اجتماع", "حط اجتماع", "احجز موعد",
            ])
        else { return .none }
        var title = input.title(from: end, skipping: context.moment.consumed, dropping: ["to", "for", "about", "called", "بعنوان", "عن", "ل"])
        if title.isEmpty || ["with", "مع"].contains(where: { title.lowercased().hasPrefix($0 + " ") }) {
            let noun = input.has(["meeting", "اجتماع"]) ? (input.isArabic ? "اجتماع" : "Meeting") : (input.isArabic ? "موعد" : "Appointment")
            title = title.isEmpty ? "" : "\(noun) \(title)"
        }
        var missing: [String] = []
        if title.isEmpty { missing.append("title") }
        if context.date == nil { missing.append("start") }
        guard missing.isEmpty, let date = context.date else {
            return .needsDetail(toolID: ToolID.calendarCreate, missing: missing)
        }
        return .tools([
            ToolIntent(
                ToolID.calendarCreate,
                [
                    "title": .string(title), "start": context.iso(date), "all_day": .bool(!context.moment.moment.hasTime),
                    "duration_minutes": 60,
                ])
        ])
    }

    private func messageOrMail(_ input: Phrase, _ context: Context) -> RoutedIntent {
        let mail = input.end(of: ["send an email to", "write an email to", "email to", "email", "ابعت ايميل ل", "ابعت ايميل", "ارسل ايميل", "اكتب ايميل", "ارسل بريد"], onlyAtStart: true)
        let text = input.end(of: ["send a message to", "send message to", "text", "message", "ابعت رساله", "ابعتلي رساله", "ارسل رساله", "ابعت", "راسل"], onlyAtStart: true)
        guard let end = mail ?? text else { return .none }
        let toolID = mail != nil ? ToolID.mailCompose : ToolID.messageCompose
        let rest = Array(input.tokens[end...])
        let separators: Set<String> = mail != nil
            ? ["saying", "that", "about", "قله", "قلها", "قلو", "بخصوص", "عن", "انو", "انه"]
            : ["saying", "that", "قله", "قلها", "قلو", "قللو", "انو", "انه", "نصها"]
        guard let cut = rest.firstIndex(where: { separators.contains($0.normal) || $0.raw.hasSuffix(":") }) else {
            return rest.isEmpty ? .none : .needsDetail(toolID: toolID, missing: ["body"])
        }
        let endsWithColon = rest[cut].raw.hasSuffix(":") && !separators.contains(rest[cut].normal)
        let name = rest[..<(endsWithColon ? cut + 1 : cut)].map(\.raw).joined(separator: " ")
        let recipient = Self.cleanName(name)
        let body = rest[(cut + 1)...].map(\.raw).joined(separator: " ")
        guard !recipient.isEmpty, !body.isEmpty else { return .needsDetail(toolID: toolID, missing: recipient.isEmpty ? ["recipient"] : ["body"]) }
        return .tools([ToolIntent(toolID, ["recipient": .string(recipient), "body": .string(body)])])
    }

    private func call(_ input: Phrase, _ context: Context) -> RoutedIntent {
        guard let end = input.end(of: ["call", "phone", "ring", "اتصل", "دقلي", "دق", "رن", "احكي مع"], onlyAtStart: true) else { return .none }
        let name = Self.cleanName(input.tokens[end...].map(\.raw).joined(separator: " "))
        guard !name.isEmpty else { return .needsDetail(toolID: ToolID.phoneCall, missing: ["recipient"]) }
        return .tools([ToolIntent(ToolID.phoneCall, ["recipient": .string(name)])])
    }

    private func clipboard(_ input: Phrase, _ context: Context) -> RoutedIntent {
        if input.has(["clipboard", "الحافظه", "بالحافظه"]), !input.startsWith(["copy", "انسخ", "انسخلي"]) {
            return .tools([ToolIntent(ToolID.clipboardRead, [:])])
        }
        guard let end = input.end(of: ["copy", "انسخلي", "انسخ"], onlyAtStart: true) else { return .none }
        let text = input.title(from: end, skipping: [], dropping: [":"])
        return text.isEmpty ? .none : .tools([ToolIntent(ToolID.clipboardWrite, ["text": .string(text)])])
    }

    private func shortcut(_ input: Phrase, _ context: Context) -> RoutedIntent {
        guard
            let end = input.end(of: ["run the shortcut", "run shortcut", "run my shortcut", "شغل اختصار", "شغل الاختصار", "نفذ اختصار", "شغللي اختصار"])
        else { return .none }
        let name = input.title(from: end, skipping: [], dropping: ["called", "named", "اسمه"])
        return name.isEmpty
            ? .needsDetail(toolID: ToolID.shortcutsRun, missing: ["name"])
            : .tools([ToolIntent(ToolID.shortcutsRun, ["name": .string(name)])])
    }

    private func navigate(_ input: Phrase, _ context: Context) -> RoutedIntent {
        guard
            let end = input.end(of: [
                "navigate to", "directions to", "take me to", "drive to", "get me to", "route to", "خدني على", "خدني ع", "خذني الى", "وديني على", "وديني ع",
                "الطريق الى", "الطريق ل", "كيف بروح على", "كيف بروح ع", "دلني على",
            ])
        else { return .none }
        let place = input.title(from: end, skipping: [], dropping: ["the"])
        return place.isEmpty
            ? .needsDetail(toolID: ToolID.mapsNavigate, missing: ["destination"])
            : .tools([ToolIntent(ToolID.mapsNavigate, ["destination": .string(place)])])
    }

    private func open(_ input: Phrase, _ context: Context) -> RoutedIntent {
        guard let end = input.end(of: ["open", "launch", "go to", "افتحلي", "افتح", "فوت على"], onlyAtStart: true) else { return .none }
        let rest = input.tokens[end...].map(\.raw).joined(separator: " ").trimmingCharacters(in: .whitespaces)
        if let url = Self.webAddress(rest) { return .tools([ToolIntent(ToolID.webOpen, ["url": .string(url)])]) }
        let tail = Phrase(rest)
        if let app = KnownApp.allCases.first(where: { tail.has($0.names) }), tail.tokens.count <= 3 {
            return .tools([ToolIntent(ToolID.appOpen, ["app": .string(app.rawValue)])])
        }
        return .none
    }

    private func search(_ input: Phrase, _ context: Context) -> RoutedIntent {
        guard
            let end = input.end(of: [
                "search the web for", "search the internet for", "search online for", "search for", "search", "google", "look up", "ابحث في الانترنت عن", "ابحث عن", "ابحث", "دورلي على",
                "دور على", "دورلي ع", "دور ع", "فتشلي على", "فتش عن", "فتش على",
            ], onlyAtStart: true)
        else { return .none }
        if input.has(["compare", "report", "summarize", "summary", "قارن", "تقرير", "لخص", "ملخص"]) { return .none }
        let query = input.title(from: end, skipping: [], dropping: [])
        return query.isEmpty
            ? .needsDetail(toolID: ToolID.webSearch, missing: ["query"])
            : .tools([ToolIntent(ToolID.webSearch, ["query": .string(query)])])
    }

    private func contact(_ input: Phrase, _ context: Context) -> RoutedIntent {
        let arabic = input.end(of: ["شو رقم", "اعطيني رقم", "عطيني رقم", "ما هو رقم", "رقم"], onlyAtStart: true)
        if let end = arabic ?? input.end(of: ["find contact", "find the contact", "contact details for", "number for", "phone number of"]) {
            let name = Self.cleanName(input.tokens[end...].map(\.raw).joined(separator: " "))
            return name.isEmpty ? .none : .tools([ToolIntent(ToolID.contactsSearch, ["query": .string(name)])])
        }
        if input.has(["number"]), let end = input.end(of: ["what's", "what is"], onlyAtStart: true),
            let owner = input.tokens[end...].first(where: { $0.normal.hasSuffix("'s") })
        {
            return .tools([ToolIntent(ToolID.contactsSearch, ["query": .string(String(owner.raw.dropLast(2)))])])
        }
        return .none
    }

    // MARK: Helpers

    static func cleanName(_ text: String) -> String {
        var name = text.trimmingCharacters(in: CharacterSet(charactersIn: " :،,.؟?!-"))
        for prefix in ["to ", "على ", "الى ", "إلى ", "لـ", "لعند ", "ل ", "ب"] where name.hasPrefix(prefix) {
            // "بسام" keeps its ب; "بأحمد" after "اتصل" loses it.
            if prefix == "ب", !["بأ", "با", "بع", "بم"].contains(where: name.hasPrefix) { continue }
            name = String(name.dropFirst(prefix.count))
            break
        }
        if name.hasPrefix("ل"), name.count > 3, !["لي", "لؤ", "لا", "لو", "لب"].contains(where: name.hasPrefix) {
            name = String(name.dropFirst())
        }
        return name.trimmingCharacters(in: .whitespaces)
    }

    static func webAddress(_ text: String) -> String? {
        let candidate = text.trimmingCharacters(in: .whitespaces)
        guard !candidate.contains(" "), candidate.contains(".") else { return nil }
        let full = candidate.lowercased().hasPrefix("http") ? candidate : "https://\(candidate)"
        guard let url = URL(string: full), let host = url.host(), host.contains("."), ["http", "https"].contains(url.scheme) else {
            return nil
        }
        return full
    }
}

/// Apps with a documented public URL scheme. Opening is all iOS allows; nothing here can act inside them.
public enum KnownApp: String, CaseIterable, Sendable {
    case whatsapp, telegram, youtube, spotify, instagram, maps, googlemaps, music, settings

    public var names: [String] {
        switch self {
        case .whatsapp: ["whatsapp", "واتساب", "واتس اب", "الواتس"]
        case .telegram: ["telegram", "تلغرام", "تليغرام", "تيليجرام"]
        case .youtube: ["youtube", "يوتيوب"]
        case .spotify: ["spotify", "سبوتيفاي"]
        case .instagram: ["instagram", "انستغرام", "انستا", "انستقرام"]
        case .googlemaps: ["google maps", "خرائط جوجل", "خرايط غوغل"]
        case .maps: ["maps", "الخرائط", "الخرايط", "خرائط"]
        case .music: ["music", "الموسيقى"]
        case .settings: ["settings", "الاعدادات"]
        }
    }

    /// `nil` for Settings, which opens through the system's own settings address for this app.
    public var scheme: String? {
        switch self {
        case .whatsapp: "whatsapp://"
        case .telegram: "tg://"
        case .youtube: "youtube://"
        case .spotify: "spotify://"
        case .instagram: "instagram://"
        case .googlemaps: "comgooglemaps://"
        case .maps: "maps://"
        case .music: "music://"
        case .settings: nil
        }
    }
}

/// A command split into words, with phrase lookup that understands attached Arabic particles.
struct Phrase {
    let tokens: [TextToken]
    let isArabic: Bool

    init(_ text: String) {
        tokens = TextNormalizer.tokens(text)
        isArabic = LanguageDetector.detect(text) != .english
    }

    func has(_ phrases: [String]) -> Bool { phrases.contains { range(of: $0) != nil } }

    func startsWith(_ phrases: [String]) -> Bool { end(of: phrases, onlyAtStart: true) != nil }

    /// Index just after the first phrase found. Phrases are tried in order, so longer ones go first.
    func end(of phrases: [String], onlyAtStart: Bool = false) -> Int? {
        for phrase in phrases {
            guard let range = range(of: phrase) else { continue }
            if onlyAtStart, range.lowerBound > politeness { continue }
            return range.upperBound
        }
        return nil
    }

    /// How many opening words are only courtesy, such as "please" or "لو سمحت".
    private var politeness: Int {
        let filler: Set<String> = [
            "please", "can", "could", "you", "would", "hey", "ok", "okay", "nebula", "and", "then", "just", "i", "want", "to", "من", "فضلك", "لو", "سمحت",
            "بليز", "ممكن", "بدي", "فيك", "يا", "نيبولا", "ارجوك", "طيب", "و", "تم", "بعدين",
        ]
        return tokens.prefix { filler.contains($0.normal) }.count
    }

    func range(of phrase: String) -> Range<Int>? {
        let words = TextNormalizer.words(phrase)
        guard !words.isEmpty, words.count <= tokens.count else { return nil }
        for start in 0...(tokens.count - words.count)
        where words.indices.allSatisfy({ tokens[start + $0].matches(words[$0]) }) {
            return start..<(start + words.count)
        }
        return nil
    }

    /// The words after `start` that did not name a date, without leading connectors.
    func title(from start: Int, skipping consumed: Set<Int>, dropping leading: Set<String>) -> String {
        guard start < tokens.count else { return "" }
        var words = tokens.indices.filter { $0 >= start && !consumed.contains($0) }.map { tokens[$0] }
        while let first = words.first, leading.contains(first.normal) { words.removeFirst() }
        while let last = words.last, ["for", "on", "at", "to", "ل", "ب"].contains(last.normal) { words.removeLast() }
        return words.map(\.raw).joined(separator: " ")
            .trimmingCharacters(in: CharacterSet(charactersIn: " .,،:؛;!؟?…\"“”"))
    }
}

/// "…tomorrow, actually make it Friday": finds where a speaker changes their mind.
public enum CorrectionSplitter {
    private static let markers = [
        "actually make it", "actually", "no wait", "wait no", "i mean", "scratch that", "make it", "make that", "لا قصدي", "قصدي", "لا لا", "لا خليها",
        "لا خليه", "خليها", "خليه", "بالاحرى", "لا استنى", "لا مو", "غيرها ل", "غيرها", "عفوا",
    ]

    public static func split(_ text: String) -> (base: String, corrections: [String]) {
        let tokens = TextNormalizer.tokens(text)
        var cuts: [Range<Int>] = []
        var index = 1
        while index < tokens.count {
            if let length = markerLength(at: index, in: tokens) {
                cuts.append(index..<(index + length))
                index += length
            } else {
                index += 1
            }
        }
        guard let first = cuts.first else { return (text, []) }
        func join(_ range: Range<Int>) -> String { tokens[range].map(\.raw).joined(separator: " ") }
        let parts = cuts.enumerated().map { position, cut in
            join(cut.upperBound..<(position + 1 < cuts.count ? cuts[position + 1].lowerBound : tokens.count))
        }.filter { !$0.isEmpty }
        // "actually" at the very end, or a marker with nothing after it, corrects nothing.
        return parts.isEmpty ? (text, []) : (join(0..<first.lowerBound), parts)
    }

    /// A message that is only a correction, such as "no, make it Friday".
    public static func isCorrection(_ text: String) -> Bool {
        let tokens = TextNormalizer.tokens(text)
        guard !tokens.isEmpty, tokens.count <= 10 else { return false }
        return (0..<min(2, tokens.count)).contains { markerLength(at: $0, in: tokens) != nil }
    }

    private static func markerLength(at index: Int, in tokens: [TextToken]) -> Int? {
        for marker in markers {
            let words = TextNormalizer.words(marker)
            guard index + words.count <= tokens.count else { continue }
            if words.indices.allSatisfy({ tokens[index + $0].normal == words[$0] }) { return words.count }
        }
        return nil
    }
}
