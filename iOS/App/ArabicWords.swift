// Added in this copy of Mobile Dive (Apache 2.0). See NOTICE.
import Foundation

/// Short Arabic requests, said the way the rest of the app knows them. "افتح
/// الواتساب وانزل لتحت" becomes "open WhatsApp and then scroll down", which
/// needs no model. Anything else stays in Arabic for the model.
enum ArabicWords {
    static func arabic(_ text: String) -> Bool { text.unicodeScalars.contains { (0x0621...0x064A).contains($0.value) } }

    /// The whole request in English, or nil if a part of it isn't known here.
    static func english(_ words: String) -> String? {
        guard arabic(words), words.count < 120 else { return nil }
        let all = words.split { $0.isWhitespace || ".,!?؟،؛:\"“”«»…".contains($0) && !Self.inside($0) }.map(String.init)
        var parts = [[Word]](), part = [Word]()
        for piece in all {
            let word = Word(piece)
            if ["ثم", "بعدين", "وبعدين", "بعدها", "وبعدها"].contains(word.plain) { if !part.isEmpty { parts.append(part) }; part = []; continue }
            // "وانزل": and, then a verb.
            if !part.isEmpty, word.plain.hasPrefix("و"), word.plain.count > 3, verbs.contains(String(word.plain.dropFirst())) {
                parts.append(part)
                part = [Word(String(piece.drop { $0 != "و" }.dropFirst()))]
                continue
            }
            part.append(word)
        }
        if !part.isEmpty { parts.append(part) }
        guard (1...5).contains(parts.count) else { return nil }
        let said = parts.map { one(bare($0)) }
        guard !said.contains(nil) else { return nil }
        return said.compactMap { $0 }.joined(separator: " and then ")
    }
    /// Kept, because "apple.com" has it in the middle. The ends are cut in `Word`.
    private static func inside(_ sign: Character) -> Bool { sign == "." || sign == "," || sign == ":" }

    private struct Word {
        /// As it was heard, and the same without the marks and spellings that vary.
        let raw: String, plain: String
        init(_ text: String) {
            raw = String(text.drop { ".,:".contains($0) }.reversed().drop { ".,:".contains($0) }.reversed())
            plain = ArabicWords.plain(raw)
        }
    }
    static func plain(_ text: String) -> String {
        var out = ""
        for sign in text.lowercased().unicodeScalars {
            switch sign.value {
            case 0x064B...0x065F, 0x0670, 0x0640, 0x200E, 0x200F: continue
            case 0x0622, 0x0623, 0x0625, 0x0671: out.unicodeScalars.append("ا")
            case 0x0649, 0x0626: out.unicodeScalars.append("ي")
            case 0x0624: out.unicodeScalars.append("و")
            case 0x0629: out.unicodeScalars.append("ه")
            case 0x0660...0x0669: out.unicodeScalars.append(Unicode.Scalar(sign.value - 0x0660 + 48)!)
            default: out.unicodeScalars.append(sign)
            }
        }
        return out
    }

    private static let before: [[String]] = [["لو", "سمحت"], ["من", "فضلك"], ["بليز"], ["رجاء"], ["ممكن"], ["فيك"], ["فيكي"], ["بدي"], ["ياك"], ["بدي", "ياك"], ["اريد"], ["ابغي"], ["ابي"],
                                             ["عايز"], ["طيب"], ["يلا"], ["اوكي"], ["اوك"], ["هلق"], ["هلا"], ["الان"], ["ان"]]
    private static let after: [[String]] = [["لو", "سمحت"], ["من", "فضلك"], ["بليز"], ["رجاء"], ["هلق"], ["هلا"], ["الان"], ["شوي"], ["اكتر"], ["اكثر"]]
    private static func bare(_ words: [Word]) -> [Word] {
        var rest = words[...]
        while let cut = before.filter({ rest.map(\.plain).starts(with: $0) }).max(by: { $0.count < $1.count }), rest.count > cut.count { rest = rest.dropFirst(cut.count) }
        while let cut = after.first(where: { rest.map(\.plain).suffix($0.count) == $0[...] }), rest.count > cut.count { rest = rest.dropLast(cut.count) }
        return Array(rest)
    }

    private static let open = ["افتح", "افتحلي", "افتحي", "فتح", "فتحلي"]
    private static let tap = ["اضغط", "اضغطي", "اكبس", "كبوس", "انقر", "دوس", "اختار", "اختر"]
    private static let on = ["شغل", "شغلي", "شغللي", "فعل", "فعلي", "ولع"]
    private static let off = ["طفي", "اطفي", "طفيلي", "سكر", "اغلق", "عطل", "وقف", "اوقف"]
    private static let down = ["انزل", "نزل", "نزلي", "مرر", "اسحب"], up = ["اطلع", "طلع", "طلعلي", "اصعد", "ارفع"]
    private static let verbs = Set(open + tap + on + off + down + up + ["ارجع", "رجع", "روح", "احسب", "ابحث", "دور", "اطبع", "ادخل"])
    private static let onto = ["علي", "ع", "الي", "عال", "زر", "كبسه", "كلمه", "حرف", "رقم"]

    private static func one(_ words: [Word]) -> String? {
        guard let first = words.first?.plain else { return nil }
        let whole = words.map(\.plain).joined(separator: " ")
        switch whole {
        case "وقف", "اوقف", "توقف", "ستوب", "خلص", "بس", "بس خلص", "خلص وقف", "لا وقف", "لا لا", "كفي", "الغي", "الغاء", "انسي", "انساها", "ما بدي": return "stop"
        case "سكر الخط", "سكر الاتصال", "سكر المكالمه", "انهي الاتصال", "انهي المكالمه", "انهاء المكالمه", "انهاء الاتصال", "اقفل الخط", "اغلق الخط", "مع السلامه", "باي", "باي باي": return "hang up"
        case "ارجع", "رجوع", "ارجع لورا", "ارجع للخلف", "ارجع خطوه", "رجعني", "رجع", "رجع لورا": return "go back"
        case "الشاشه الرييسيه", "الرييسيه", "روح علي الشاشه الرييسيه", "روح علي الرييسيه", "ارجع علي الشاشه الرييسيه", "ارجع علي الرييسيه", "ارجع للشاشه الرييسيه", "ارجع للرييسيه", "افتح الشاشه الرييسيه": return "go home"
        case "اضغط انتر", "اكبس انتر", "اضغط ادخال", "اضغط علي انتر", "اكبس علي انتر": return "press enter"
        case "الوضع الفاتح", "شغل الوضع الفاتح", "طفي الوضع الداكن", "طفي الدارك مود": return "switch to light mode"
        default: break
        }
        let rest = Array(words.dropFirst()), next = rest.map(\.plain).joined(separator: " ")
        if down.contains(first), ["", "تحت", "لتحت", "لاسفل", "للاسفل", "الصفحه", "الصفحه لتحت", "الشاشه لتحت"].contains(next), first != "اسحب" || !next.isEmpty { return "scroll down" }
        if up.contains(first) || ["مرر", "اسحب"].contains(first), ["", "فوق", "لفوق", "لاعلي", "للاعلي", "الصفحه لفوق", "الشاشه لفوق"].contains(next), !["مرر", "اسحب", "ارفع"].contains(first) || !next.isEmpty { return "scroll up" }
        if let sum = sum(words) { return "calculate " + sum }
        if on.contains(first) || open.contains(first), let setting = switches[article(next)] { return "turn on " + setting }
        if off.contains(first), let setting = switches[article(next)] { return "turn off " + setting }
        if ["ابحث", "دور", "دورلي", "فتش"].contains(first), let query = query(rest) { return "search google for " + query }
        if first == "اطبع" || first == "اكتب" && rest.first?.plain == "كلمه" {
            let text = rest.drop { $0.plain == "كلمه" }.map(\.raw).joined(separator: " ")
            return text.isEmpty ? nil : "type " + text
        }
        // "روح على الإعدادات" and "ادخل على الواتساب" open it too.
        let goes = ["روح", "ادخل", "انتقل", "فوت"].contains(first)
        if open.contains(first) || goes || on.contains(first) && ["تطبيق", "برنامج"].contains(rest.first?.plain ?? "") {
            var name = rest[...]
            if goes { guard let way = name.first?.plain, ["علي", "ع", "الي"].contains(way) else { return nil }; name = name.dropFirst() }
            if let page = name.first?.plain, ["اعدادات", "صفحه"].contains(page), let place = pages[article(name.dropFirst().map(\.plain).joined(separator: " "))] { return "open \(place) settings" }
            name = name.drop { ["تطبيق", "برنامج", "التطبيق", "البرنامج", "موقع", "صفحه"].contains($0.plain) }
            guard (1...3).contains(name.count) else { return nil }
            let plain = name.map(\.plain).joined(separator: " ")
            if let app = apps[article(plain)] { return "open " + app }
            // A short name that isn't in the list, such as an app of its owner's country.
            return goes || name.contains(where: { verbs.contains($0.plain) || little.contains($0.plain) }) ? nil : "open " + name.map(\.raw).joined(separator: " ")
        }
        if tap.contains(first) {
            var name = rest.drop { onto.contains($0.plain) }
            // "عالإعدادات" is one word.
            if let joined = name.first, joined.plain.hasPrefix("عال"), joined.plain.count > 4, joined.raw.hasPrefix("ع") { name = [Word(String(joined.raw.dropFirst()))] + name.dropFirst() }
            guard (1...5).contains(name.count), !name.contains(where: { little.contains($0.plain) }) else { return nil }
            return "tap " + name.map(\.raw).joined(separator: " ")
        }
        return nil
    }
    /// Words that point at something, or make the sentence longer than a name.
    private static let little: Set<String> = ["هاد", "هاي", "هذا", "هذه", "هي", "هو", "اول", "ثاني", "تاني", "اخر", "كل", "مرتين", "مرات", "اللي", "يلي", "في", "من", "عن", "مع", "تحت", "فوق", "جنب", "لما", "حتي", "عشان", "لي", "الي"]
    /// "البلوتوث" and "بلوتوث" are the same.
    private static func article(_ name: String) -> String { name.split(separator: " ").map { $0.hasPrefix("ال") && $0.count > 4 ? String($0.dropFirst(2)) : String($0) }.joined(separator: " ") }

    private static func query(_ words: [Word]) -> String? {
        let web = ["جوجل", "غوغل", "قوقل", "النت", "نت", "الانترنت", "انترنت", "الويب", "google"]
        func net(_ word: Word) -> Bool { web.contains(word.plain) || ["ب", "ع", "بال", "عال"].contains { word.plain.hasPrefix($0) && web.contains(String(word.plain.dropFirst($0.count))) } }
        guard words.contains(where: net) else { return nil }
        let rest = words.filter { !net($0) }.drop { ["علي", "ع", "عن", "في", "ب"].contains($0.plain) }
        var text = Array(rest)
        while let last = text.last, ["علي", "ع", "في", "ب"].contains(last.plain) { text.removeLast() }
        return text.isEmpty ? nil : text.map(\.raw).joined(separator: " ")
    }

    /// "كم 47 ضرب 29", with nothing else in it.
    private static func sum(_ words: [Word]) -> String? {
        var rest = words.map(\.plain)[...]
        while let word = rest.first, ["احسب", "احسبلي", "كم", "قديش", "شو", "ما", "هو", "ناتج", "حاصل", "يساوي", "بيساوي", "بيطلع"].contains(word) { rest = rest.dropFirst() }
        while let word = rest.last, ["يساوي", "بيساوي", "كم", "قديش", "بيطلع"].contains(word) { rest = rest.dropLast() }
        let signs = ["ضرب": "times", "في": "times", "ب": "times", "×": "times", "x": "times", "*": "times", "زايد": "plus", "زاد": "plus", "+": "plus", "ناقص": "minus", "-": "minus", "تقسيم": "divided by", "قسمه": "divided by", "علي": "divided by", "÷": "divided by", "/": "divided by"]
        var text = rest.joined(separator: " ")
        for (long, short) in [("مضروب في", "ضرب"), ("ضرب في", "ضرب"), ("مقسوم علي", "تقسيم"), ("تقسيم علي", "تقسيم"), ("قسمه علي", "تقسيم")] { text = text.replacingOccurrences(of: long, with: short) }
        text = text.replacingOccurrences(of: "(?<=\\d) ?([+*×÷/-]) ?(?=\\d)", with: " $1 ", options: .regularExpression)
        var out = [String](), signed = false
        for word in text.split(separator: " ").map(String.init) {
            if let sign = signs[word] { guard !out.isEmpty else { return nil }; out.append(sign); signed = true; continue }
            let number = word.replacingOccurrences(of: ",", with: "").replacingOccurrences(of: "٫", with: ".")
            guard Double(number) != nil else { return nil }
            out.append(number)
        }
        return signed && out.count >= 3 ? out.joined(separator: " ") : nil
    }

    /// The names are written the way `plain` and `article` leave them.
    private static let switches = ["بلوتوث": "bluetooth", "واي فاي": "wi-fi", "وايفاي": "wi-fi", "وضع داكن": "dark mode", "دارك مود": "dark mode", "وضع ليلي": "dark mode", "وضع مظلم": "dark mode", "وضع طيران": "airplane mode",
        "نمط طيران": "airplane mode", "وضع توفير طاقه": "low power mode", "توفير طاقه": "low power mode", "توفير بطاريه": "low power mode", "نمط طاقه منخفضه": "low power mode", "وضع صامت": "silent mode", "صامت": "silent mode", "سايلنت": "silent mode",
        "بيانات خلويه": "cellular data", "بيانات جوال": "cellular data", "داتا": "cellular data", "نقطه اتصال": "personal hotspot", "نقطه اتصال شخصيه": "personal hotspot", "هوتسبوت": "personal hotspot", "هوت سبوت": "personal hotspot",
        "خدمات موقع": "location services", "موقع": "location services", "لوكيشن": "location services"]
    private static let pages = ["بلوتوث": "bluetooth", "واي فاي": "wi-fi", "وايفاي": "wi-fi", "بطاريه": "battery", "شاشه": "display", "اضاءه": "brightness", "صوت": "sound", "اصوات": "sounds", "اشعارات": "notifications", "بيانات خلويه": "cellular",
        "نقطه اتصال": "hotspot", "عام": "general", "عامه": "general", "تركيز": "focus", "تخزين": "storage", "مساحه": "storage", "تحديث": "software update", "تحديثات": "software update", "حول": "about", "موقع": "location", "خلفيه": "wallpaper",
        "مركز تحكم": "control center", "سيري": "siri", "تسهيلات استخدام": "accessibility"]
    private static let apps: [String: String] = {
        var out = ["حاسبه": "Calculator", "اله حاسبه": "Calculator", "كالكوليتر": "Calculator", "منبه": "Clock", "ايميل": "Mail", "تلفون": "Phone", "هاتف": "Phone", "استوديو": "Photos", "مسجات": "Messages", "فيس": "Facebook", "انستا": "Instagram",
                   "تويتر": "X", "اكس": "X", "ملاحظه": "Notes", "كروم": "Chrome", "جيميل": "Gmail", "تلجرام": "Telegram", "ماب": "Maps", "خريطه": "Maps", "طقس": "Weather", "ابل ستور": "App Store", "متجر": "App Store", "ستور": "App Store"]
        for (english, arabic) in names { out[article(plain(arabic))] = english }
        return out
    }()
    /// What the same app is called on an English and on an Arabic Home Screen.
    private static let names: KeyValuePairs = [
        "Settings": "الإعدادات", "Camera": "الكاميرا", "Photos": "الصور", "Calculator": "الحاسبة", "Clock": "الساعة", "Maps": "الخرائط", "Safari": "سفاري", "Messages": "الرسائل", "Phone": "الهاتف", "Music": "الموسيقى",
        "Notes": "الملاحظات", "Calendar": "التقويم", "Mail": "البريد", "Weather": "الطقس", "Files": "الملفات", "Reminders": "التذكيرات", "Contacts": "جهات الاتصال", "Wallet": "المحفظة", "Health": "صحتي", "Translate": "الترجمة", "Shortcuts": "الاختصارات",
        "App Store": "آب ستور", "FaceTime": "فيس تايم", "WhatsApp": "واتساب", "Instagram": "إنستغرام", "YouTube": "يوتيوب", "TikTok": "تيك توك", "Facebook": "فيسبوك", "Messenger": "ماسنجر", "Telegram": "تلغرام", "Snapchat": "سناب شات", "Google": "غوغل",
        "Google Maps": "خرائط غوغل", "Netflix": "نتفلكس", "Spotify": "سبوتيفاي", "Uber": "أوبر", "ChatGPT": "شات جي بي تي", "Claude": "كلود",
    ]
    /// The name to try when the phone has no app under the first one.
    static func twin(_ name: String) -> String? {
        if arabic(name) { return apps[article(plain(name))] }
        return names.first { $0.key.caseInsensitiveCompare(name) == .orderedSame }?.value
    }
}
