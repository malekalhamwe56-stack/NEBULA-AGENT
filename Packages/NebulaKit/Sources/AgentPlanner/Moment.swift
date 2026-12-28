import AgentCore
import Foundation

/// The day and the time a phrase names, kept apart so that "actually, make it Friday" can change
/// the day and keep the hour.
public struct Moment: Hashable, Sendable {
    public enum Day: Hashable, Sendable {
        case offset(Int)
        /// 1 is Sunday, as in `Calendar`.
        case weekday(Int, weeksLater: Int)
        case date(month: Int, day: Int, year: Int?)
        case exact(year: Int, month: Int, day: Int)
    }

    public struct Time: Hashable, Sendable {
        public var hour: Int
        public var minute: Int
        /// The person did not say morning or evening.
        public var isAmbiguous: Bool

        public init(hour: Int, minute: Int, isAmbiguous: Bool = false) {
            self.hour = hour
            self.minute = minute
            self.isAmbiguous = isAmbiguous
        }
    }

    public var day: Day?
    public var time: Time?
    /// "in 20 minutes": counted from now, and it wins over day and time.
    public var delay: TimeInterval?

    public init(day: Day? = nil, time: Time? = nil, delay: TimeInterval? = nil) {
        self.day = day
        self.time = time
        self.delay = delay
    }

    public var isEmpty: Bool { day == nil && time == nil && delay == nil }
    public var hasTime: Bool { time != nil || delay != nil }

    /// Later words win, field by field.
    public func overridden(by later: Moment) -> Moment {
        if later.delay != nil { return later }
        return Moment(day: later.day ?? day, time: later.time ?? time, delay: later.isEmpty ? delay : nil)
    }

    public init(date: Date, hasTime: Bool, calendar: Calendar) {
        let parts = calendar.dateComponents([.year, .month, .day, .hour, .minute], from: date)
        day = .exact(year: parts.year ?? 2000, month: parts.month ?? 1, day: parts.day ?? 1)
        time = hasTime ? Time(hour: parts.hour ?? 0, minute: parts.minute ?? 0) : nil
        delay = nil
    }

    public func resolve(now: Date, calendar: Calendar) -> Date? {
        if let delay { return now.addingTimeInterval(delay) }
        guard !isEmpty else { return nil }
        let today = calendar.startOfDay(for: now)
        let base: Date?
        switch day {
        case nil:
            base = today
        case .offset(let days):
            base = calendar.date(byAdding: .day, value: days, to: today)
        case .weekday(let weekday, let weeksLater):
            let current = calendar.component(.weekday, from: today)
            var distance = (weekday - current + 7) % 7
            if distance == 0 { distance = 7 }
            base = calendar.date(byAdding: .day, value: distance + weeksLater * 7, to: today)
        case .date(let month, let dayNumber, let year):
            let thisYear = calendar.component(.year, from: now)
            var parts = DateComponents(year: year ?? thisYear, month: month, day: dayNumber)
            var date = calendar.date(from: parts)
            if year == nil, let candidate = date, candidate < today {
                parts.year = thisYear + 1
                date = calendar.date(from: parts)
            }
            base = date
        case .exact(let year, let month, let dayNumber):
            base = calendar.date(from: DateComponents(year: year, month: month, day: dayNumber))
        }
        guard let base else { return nil }
        guard var time else { return base }
        if time.isAmbiguous, time.hour < 7 { time.hour += 12 }
        guard let date = calendar.date(bySettingHour: time.hour, minute: time.minute, second: 0, of: base) else {
            return nil
        }
        if day == nil, date <= now {
            // "at 9" said at ten in the morning means tonight if that is still open, otherwise tomorrow.
            if time.isAmbiguous, time.hour < 12, let evening = calendar.date(byAdding: .hour, value: 12, to: date),
                evening > now
            {
                return evening
            }
            return calendar.date(byAdding: .day, value: 1, to: date)
        }
        return date
    }
}

/// Reads dates and times in English, Modern Standard Arabic and Levantine.
public struct MomentParser: Sendable {
    public init() {}

    public struct Result: Hashable, Sendable {
        public let moment: Moment
        /// Positions of the words that named the moment, so a title can be read from the rest.
        public let consumed: Set<Int>
    }

    public func parse(_ text: String) -> Result { parse(TextNormalizer.tokens(text)) }

    public func parse(_ tokens: [TextToken]) -> Result {
        var scan = Scan(tokens: tokens)
        scan.readDelay()
        if scan.moment.delay == nil {
            scan.readDay()
            scan.readTime()
        }
        scan.absorbConnectors()
        return Result(moment: scan.moment, consumed: scan.consumed)
    }
}

private struct Scan {
    let tokens: [TextToken]
    var moment = Moment()
    var consumed = Set<Int>()

    init(tokens: [TextToken]) { self.tokens = tokens }

    private func word(_ index: Int, isIn set: Set<String>) -> Bool {
        tokens.indices.contains(index) && !consumed.contains(index) && !tokens[index].forms.isDisjoint(with: set)
    }

    private func number(at index: Int) -> Int? {
        guard tokens.indices.contains(index), !consumed.contains(index) else { return nil }
        let token = tokens[index]
        if let value = Int(token.normal) { return value }
        // "عال5" and "ل5" carry the digit inside the word.
        let digits = token.normal.drop { !$0.isNumber }
        if TextNormalizer.isArabic(token.normal.unicodeScalars.first ?? "a"), let value = Int(digits) { return value }
        return token.forms.compactMap { Lexicon.numbers[$0] }.first
    }

    mutating func readDelay() {
        for index in tokens.indices where word(index, isIn: ["in", "after", "بعد", "خلال", "within"]) {
            if word(index + 1, isIn: ["half", "نص", "نصف"]) {
                let unit = word(index + 2, isIn: ["an", "a"]) ? index + 3 : index + 2
                if word(unit, isIn: Lexicon.hour) { return delay(1800, index...unit) }
            }
            if word(index + 1, isIn: ["ربع", "quarter"]), word(index + 2, isIn: Lexicon.hour) {
                return delay(900, index...(index + 2))
            }
            if word(index + 1, isIn: ["ساعتين"]) { return delay(7200, index...(index + 1)) }
            if word(index + 1, isIn: ["دقيقتين"]) { return delay(120, index...(index + 1)) }
            if word(index + 1, isIn: ["يومين"]) { return day(.offset(2), index...(index + 1)) }
            if word(index + 1, isIn: ["اسبوعين"]) { return day(.offset(14), index...(index + 1)) }
            var cursor = index + 1
            var count = number(at: cursor)
            if count != nil {
                cursor += 1
            } else if word(cursor, isIn: ["a", "an"]) {
                count = 1
                cursor += 1
            } else {
                count = 1
            }
            guard let count else { continue }
            if word(cursor, isIn: Lexicon.minute) { return delay(Double(count) * 60, index...cursor) }
            if word(cursor, isIn: Lexicon.hour) {
                var seconds = Double(count) * 3600
                var end = cursor
                if word(cursor + 1, isIn: ["ونص", "نص"]) {
                    seconds += 1800
                    end += 1
                }
                return delay(seconds, index...end)
            }
            if word(cursor, isIn: Lexicon.dayUnit) { return day(.offset(count), index...cursor) }
            if word(cursor, isIn: Lexicon.weekUnit) { return day(.offset(count * 7), index...cursor) }
        }
    }

    private mutating func delay(_ seconds: TimeInterval, _ range: ClosedRange<Int>) {
        moment.delay = seconds
        consumed.formUnion(range)
    }

    private mutating func day(_ value: Moment.Day, _ range: ClosedRange<Int>) {
        moment.day = value
        consumed.formUnion(range)
    }

    mutating func readDay() {
        guard moment.day == nil else { return }
        for index in tokens.indices {
            if word(index, isIn: ["بعد"]), word(index + 1, isIn: Lexicon.tomorrow) {
                return day(.offset(2), index...(index + 1))
            }
            if word(index, isIn: ["day"]), word(index + 1, isIn: ["after"]), word(index + 2, isIn: ["tomorrow"]) {
                let start = index > 0 && word(index - 1, isIn: ["the"]) ? index - 1 : index
                return day(.offset(2), start...(index + 2))
            }
            if word(index, isIn: Lexicon.tomorrow) { return day(.offset(1), index...index) }
            if word(index, isIn: ["today", "اليوم", "هاليوم"]) {
                // In "يوم الجمعة" the word for day is only a label.
                if tokens[index].normal != "يوم" { return day(.offset(0), index...index) }
            }
            if word(index, isIn: ["tonight", "الليله", "هالليله"]) {
                moment.time = moment.time ?? Moment.Time(hour: 20, minute: 0)
                return day(.offset(0), index...index)
            }
            if let weekday = tokens[index].forms.compactMap({ Lexicon.weekdays[$0] }).first, !consumed.contains(index) {
                // "الاحد" and "الاثنين" are days; the bare number words "احد" and "اثنين" are not.
                var start = index
                var end = index
                var weeks = 0
                if index > 0, word(index - 1, isIn: ["next", "on", "this", "يوم", "نهار"]) {
                    start = index - 1
                }
                if word(index + 1, isIn: ["الجاي", "الجايه", "القادم", "القادمه", "المقبل", "المقبله"]) { end = index + 1 }
                if word(index + 1, isIn: ["بعد"]), word(index + 2, isIn: ["الجاي", "القادم"]) {
                    weeks = 1
                    end = index + 2
                }
                return day(.weekday(weekday, weeksLater: weeks), start...end)
            }
            if word(index, isIn: ["next"]), word(index + 1, isIn: ["week"]) { return day(.offset(7), index...(index + 1)) }
            if word(index, isIn: ["الاسبوع"]), word(index + 1, isIn: ["الجاي", "القادم", "المقبل"]) {
                return day(.offset(7), index...(index + 1))
            }
            if readCalendarDate(at: index) { return }
        }
    }

    private mutating func readCalendarDate(at index: Int) -> Bool {
        let slashed = tokens[index].normal.split(separator: "/").compactMap { Int($0) }
        if tokens[index].normal.contains("/"), slashed.count >= 2, (1...31).contains(slashed[0]), (1...12).contains(slashed[1]) {
            let year = slashed.count > 2 ? (slashed[2] < 100 ? 2000 + slashed[2] : slashed[2]) : nil
            day(.date(month: slashed[1], day: slashed[0], year: year), index...index)
            return true
        }
        guard let (month, length) = month(at: index) else { return false }
        if let number = ordinal(at: index - 1), (1...31).contains(number) {
            day(.date(month: month, day: number, year: year(at: index + length)), (index - 1)...(index + length - 1))
            return true
        }
        if let number = ordinal(at: index + length), (1...31).contains(number) {
            day(.date(month: month, day: number, year: nil), index...(index + length))
            return true
        }
        return false
    }

    private func month(at index: Int) -> (Int, Int)? {
        guard tokens.indices.contains(index) else { return nil }
        if tokens.indices.contains(index + 1) {
            let pair = tokens[index].normal + " " + tokens[index + 1].normal
            if let month = Lexicon.months[pair] { return (month, 2) }
        }
        return Lexicon.months[tokens[index].normal].map { ($0, 1) }
    }

    private func ordinal(at index: Int) -> Int? {
        guard tokens.indices.contains(index) else { return nil }
        let text = tokens[index].normal
        for suffix in ["st", "nd", "rd", "th"] where text.hasSuffix(suffix) { return Int(text.dropLast(2)) }
        return Int(text)
    }

    private func year(at index: Int) -> Int? {
        guard tokens.indices.contains(index), let year = Int(tokens[index].normal), (2020...2100).contains(year) else {
            return nil
        }
        return year
    }

    mutating func readTime() {
        guard let (value, range) = findClock() else {
            if let (hour, index) = dayPart(in: tokens.indices) {
                moment.time = Moment.Time(hour: hour.typical, minute: 0)
                consumed.insert(index)
                if index > 0, word(index - 1, isIn: ["in", "the", "at"]) { consumed.insert(index - 1) }
            }
            return
        }
        var time = value
        var end = range.upperBound
        let half: Set<String> = ["ونص", "ونصف", "نص", "نصف"]
        if word(end + 1, isIn: half) {
            time.minute = 30
            end += 1
        } else if word(end + 1, isIn: ["وربع"]) || (word(end + 1, isIn: ["ربع"])) {
            time.minute = 15
            end += 1
        } else if word(end + 1, isIn: ["وتلت", "وثلث"]) {
            time.minute = 20
            end += 1
        } else if word(end + 1, isIn: ["الا"]), word(end + 2, isIn: ["ربع", "تلت", "ثلث"]) {
            time.hour -= 1
            time.minute = word(end + 2, isIn: ["ربع"]) ? 45 : 40
            end += 2
        }
        if word(end + 1, isIn: ["o'clock"]) { end += 1 }
        consumed.formUnion(range.lowerBound...end)
        let nearby = tokens.indices.filter { $0 > range.lowerBound - 3 && $0 <= end + 3 }
        if time.isAmbiguous, let (part, index) = dayPart(in: nearby) {
            if part.isAfternoon, time.hour < 12 { time.hour += 12 }
            if !part.isAfternoon, time.hour == 12 { time.hour = 0 }
            time.isAmbiguous = false
            consumed.insert(index)
            if index > 0, word(index - 1, isIn: ["in", "the", "at"]) { consumed.insert(index - 1) }
            if index > 1, word(index - 2, isIn: ["in"]) { consumed.insert(index - 2) }
        }
        moment.time = time
    }

    private func findClock() -> (Moment.Time, ClosedRange<Int>)? {
        for index in tokens.indices where !consumed.contains(index) {
            let text = tokens[index].normal
            let introduced = word(index - 1, isIn: ["at", "الساعه", "ساعه", "عال", "ع", "على", "around", "by"])
            let start = introduced ? index - 1 : index
            for (suffix, afternoon) in [("am", false), ("pm", true)] where text.hasSuffix(suffix) {
                if let time = clock(String(text.dropLast(2))) { return (fixed(time, afternoon: afternoon), start...index) }
            }
            if text.contains(":"), let time = clock(text) { return (time, start...index) }
            guard let hour = number(at: index), (0...23).contains(hour) else { continue }
            if word(index + 1, isIn: ["am", "a.m"]) {
                return (fixed(Moment.Time(hour: hour, minute: 0), afternoon: false), start...(index + 1))
            }
            if word(index + 1, isIn: ["pm", "p.m"]) {
                return (fixed(Moment.Time(hour: hour, minute: 0), afternoon: true), start...(index + 1))
            }
            let glued = text.hasPrefix("عال") || text.hasPrefix("ع") && text.contains(where: \.isNumber)
            let followed = dayPart(in: [index + 1].filter(tokens.indices.contains)) != nil
            if introduced || glued || followed {
                // "بكرا الساعة 5": the word before is only "على" when a number follows it as an hour.
                return (Moment.Time(hour: hour, minute: 0, isAmbiguous: hour <= 12 && hour > 0), start...index)
            }
        }
        return nil
    }

    private func clock(_ text: String) -> Moment.Time? {
        let parts = text.split(separator: ":").map(String.init)
        guard let first = parts.first, let hour = Int(first), (0...23).contains(hour) else { return nil }
        guard parts.count > 1 else { return Moment.Time(hour: hour, minute: 0, isAmbiguous: hour <= 12 && hour > 0) }
        guard let minute = Int(parts[1]), (0...59).contains(minute) else { return nil }
        return Moment.Time(hour: hour, minute: minute, isAmbiguous: hour <= 12 && hour > 0 && first.count == 1)
    }

    private func fixed(_ time: Moment.Time, afternoon: Bool) -> Moment.Time {
        var hour = time.hour % 12
        if afternoon { hour += 12 }
        return Moment.Time(hour: hour, minute: time.minute)
    }

    private func dayPart<S: Sequence>(in indices: S) -> (Lexicon.DayPart, Int)? where S.Element == Int {
        for index in indices where tokens.indices.contains(index) && !consumed.contains(index) {
            if let part = tokens[index].forms.compactMap({ Lexicon.dayParts[$0] }).first { return (part, index) }
        }
        return nil
    }

    /// Small words such as "for", "on" and "at" that only introduced the moment.
    mutating func absorbConnectors() {
        for index in consumed where index > 0 && !consumed.contains(index - 1) {
            if ["for", "on", "at", "by", "يوم", "نهار", "ل", "ب", "ع"].contains(tokens[index - 1].normal) {
                consumed.insert(index - 1)
            }
        }
    }
}

private enum Lexicon {
    struct DayPart: Hashable {
        let typical: Int
        var isAfternoon: Bool { typical >= 12 }
    }

    static let tomorrow: Set<String> = ["tomorrow", "tmrw", "tmr", "بكرا", "بكره", "غدا", "الغد", "باكر"]
    static let hour: Set<String> = ["hour", "hours", "hr", "hrs", "ساعه", "ساعات"]
    static let minute: Set<String> = ["minute", "minutes", "min", "mins", "دقيقه", "دقايق"]
    static let dayUnit: Set<String> = ["day", "days", "يوم", "ايام"]
    static let weekUnit: Set<String> = ["week", "weeks", "اسبوع", "اسابيع"]

    static let numbers: [String: Int] = [
        "one": 1, "two": 2, "three": 3, "four": 4, "five": 5, "six": 6, "seven": 7, "eight": 8, "nine": 9,
        "ten": 10, "eleven": 11, "twelve": 12, "fifteen": 15, "twenty": 20, "thirty": 30,
        "واحده": 1, "وحده": 1, "تنتين": 2, "ثنتين": 2, "تلاته": 3, "ثلاثه": 3, "تلات": 3, "ثلاث": 3, "اربعه": 4,
        "اربع": 4, "خمسه": 5, "خمس": 5, "سته": 6, "ست": 6, "سبعه": 7, "سبع": 7, "تمانيه": 8, "ثمانيه": 8, "تمن": 8,
        "تسعه": 9, "تسع": 9, "عشره": 10, "عشر": 10, "احدعش": 11, "حدعش": 11, "طنعش": 12, "اطنعش": 12, "اتنعش": 12,
        "عشرين": 20, "تلاتين": 30, "ثلاثين": 30,
    ]

    static let weekdays: [String: Int] = [
        "sunday": 1, "monday": 2, "tuesday": 3, "wednesday": 4, "thursday": 5, "friday": 6, "saturday": 7,
        "sun": 1, "mon": 2, "tue": 3, "wed": 4, "thu": 5, "fri": 6,
        "الاحد": 1, "الاثنين": 2, "التنين": 2, "الاتنين": 2, "الثلاثاء": 3, "التلاتا": 3, "الثلاثا": 3, "الاربعاء": 4,
        "الاربعا": 4, "الخميس": 5, "الجمعه": 6, "السبت": 7,
        // Bare forms, for "للخميس" and "يوم خميس". "احد" is left out: on its own it means "someone".
        "اثنين": 2, "اتنين": 2, "تنين": 2, "ثلاثاء": 3, "تلاتا": 3, "اربعاء": 4, "اربعا": 4, "خميس": 5, "جمعه": 6, "سبت": 7,
    ]

    static let months: [String: Int] = [
        "january": 1, "february": 2, "march": 3, "april": 4, "may": 5, "june": 6, "july": 7, "august": 8,
        "september": 9, "october": 10, "november": 11, "december": 12,
        "jan": 1, "feb": 2, "mar": 3, "apr": 4, "jun": 6, "jul": 7, "aug": 8, "sep": 9, "oct": 10, "nov": 11, "dec": 12,
        "يناير": 1, "فبراير": 2, "مارس": 3, "ابريل": 4, "مايو": 5, "يونيو": 6, "يوليو": 7, "اغسطس": 8, "سبتمبر": 9,
        "اكتوبر": 10, "نوفمبر": 11, "ديسمبر": 12,
        "كانون الثاني": 1, "كانون التاني": 1, "شباط": 2, "اذار": 3, "نيسان": 4, "ايار": 5, "حزيران": 6, "تموز": 7,
        "اب": 8, "ايلول": 9, "تشرين الاول": 10, "تشرين الثاني": 11, "تشرين التاني": 11, "كانون الاول": 12,
    ]

    static let dayParts: [String: DayPart] = {
        let groups: [(Int, [String])] = [
            (9, ["morning", "الصبح", "صباحا", "الصباح", "صبح"]),
            (12, ["noon", "الظهر", "ظهرا"]),
            (16, ["afternoon", "العصر", "عصرا"]),
            (19, ["evening", "المسا", "المساء", "مساء", "المغرب"]),
            (21, ["night", "الليل", "ليلا", "بالليل"]),
        ]
        var result: [String: DayPart] = [:]
        for (hour, words) in groups { for word in words { result[word] = DayPart(typical: hour) } }
        return result
    }()
}
