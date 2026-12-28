#if os(iOS)
import AgentCore
import AgentPlanner
import EventKit
import Foundation

/// All access to Calendar and Reminders goes through this actor. EventKit objects never leave it.
actor EventStore {
    private let store = EKEventStore()

    struct Item: Sendable {
        let id: String
        let title: String
        let date: Date?
        let end: Date?
        let hasTime: Bool
        let isCompleted: Bool
        let listName: String

        var json: JSONValue {
            var value: [String: JSONValue] = [
                "id": .string(id), "title": .string(title), "has_time": .bool(hasTime), "completed": .bool(isCompleted), "list": .string(listName),
            ]
            if let date { value["date"] = .string(ISODate.string(date, timeZone: .current)) }
            if let end { value["end"] = .string(ISODate.string(end, timeZone: .current)) }
            return .object(value)
        }
    }

    // MARK: Events

    func events(from start: Date, days: Int) -> [Item] {
        store.refreshSourcesIfNecessary()
        guard let end = Calendar.current.date(byAdding: .day, value: days, to: start) else { return [] }
        return store.events(matching: store.predicateForEvents(withStart: start, end: end, calendars: nil))
            .sorted { $0.startDate < $1.startDate }.map(Self.item)
    }

    func event(_ id: String) -> Item? { store.event(withIdentifier: id).map(Self.item) }

    /// An event with the same title and start that was made in the last hour.
    func recentEvent(title: String, start: Date) -> Item? {
        let predicate = store.predicateForEvents(withStart: start.addingTimeInterval(-60), end: start.addingTimeInterval(86_460), calendars: nil)
        return store.events(matching: predicate).first { event in
            event.title == title && abs(event.startDate.timeIntervalSince(start)) < 60 && Self.isRecent(event.creationDate)
        }.map(Self.item)
    }

    func createEvent(title: String, start: Date, minutes: Int, allDay: Bool, location: String?, notes: String?) throws -> Item {
        guard let calendar = store.defaultCalendarForNewEvents else { throw AgentFailure(.unsupported, "There is no calendar to add to") }
        let event = EKEvent(eventStore: store)
        event.calendar = calendar
        event.title = title
        event.startDate = start
        event.endDate = allDay ? start : start.addingTimeInterval(Double(minutes) * 60)
        event.isAllDay = allDay
        event.location = location
        event.notes = notes
        if !allDay { event.addAlarm(EKAlarm(relativeOffset: -900)) }
        try store.save(event, span: .thisEvent, commit: true)
        return Self.item(event)
    }

    func updateEvent(_ id: String, start: Date, allDay: Bool) throws -> Item {
        guard let event = store.event(withIdentifier: id) else { throw AgentFailure(.notFound, "The event no longer exists") }
        let length = event.endDate.timeIntervalSince(event.startDate)
        event.isAllDay = allDay
        event.startDate = start
        event.endDate = allDay ? start : start.addingTimeInterval(length > 0 ? length : 3600)
        try store.save(event, span: .thisEvent, commit: true)
        return Self.item(event)
    }

    // MARK: Reminders

    func reminders(includeCompleted: Bool) async -> [Item] {
        let predicate = includeCompleted
            ? store.predicateForReminders(in: nil)
            : store.predicateForIncompleteReminders(withDueDateStarting: nil, ending: nil, calendars: nil)
        let items: [Item] = await withCheckedContinuation { continuation in
            store.fetchReminders(matching: predicate) { @Sendable found in continuation.resume(returning: (found ?? []).map(Self.item)) }
        }
        return items.sorted { ($0.date ?? .distantFuture) < ($1.date ?? .distantFuture) }
    }

    func reminder(_ id: String) -> Item? { (store.calendarItem(withIdentifier: id) as? EKReminder).map(Self.item) }

    func recentReminder(title: String, due: Date?) async -> Item? {
        let candidates = await reminders(includeCompleted: false).filter { $0.title == title && $0.date == due }
        return candidates.first { Self.isRecent(store.calendarItem(withIdentifier: $0.id)?.creationDate) }
    }

    func createReminder(title: String, due: Date?, hasTime: Bool, notes: String?) throws -> Item {
        guard let list = store.defaultCalendarForNewReminders() else { throw AgentFailure(.unsupported, "There is no reminder list to add to") }
        let reminder = EKReminder(eventStore: store)
        reminder.calendar = list
        reminder.title = title
        reminder.notes = notes
        Self.setDue(due, hasTime: hasTime, on: reminder)
        try store.save(reminder, commit: true)
        return Self.item(reminder)
    }

    func updateReminder(_ id: String, due: Date, hasTime: Bool) throws -> Item {
        guard let reminder = store.calendarItem(withIdentifier: id) as? EKReminder else { throw AgentFailure(.notFound, "The reminder no longer exists") }
        Self.setDue(due, hasTime: hasTime, on: reminder)
        try store.save(reminder, commit: true)
        return Self.item(reminder)
    }

    func completeReminder(_ id: String) throws -> Item {
        guard let reminder = store.calendarItem(withIdentifier: id) as? EKReminder else { throw AgentFailure(.notFound, "The reminder no longer exists") }
        reminder.isCompleted = true
        try store.save(reminder, commit: true)
        return Self.item(reminder)
    }

    private static func setDue(_ due: Date?, hasTime: Bool, on reminder: EKReminder) {
        reminder.alarms?.forEach(reminder.removeAlarm)
        guard let due else { return reminder.dueDateComponents = nil }
        let fields: Set<Calendar.Component> = hasTime ? [.year, .month, .day, .hour, .minute] : [.year, .month, .day]
        reminder.dueDateComponents = Calendar.current.dateComponents(fields, from: due)
        if hasTime { reminder.addAlarm(EKAlarm(absoluteDate: due)) }
    }

    private static func isRecent(_ date: Date?) -> Bool { date.map { Date().timeIntervalSince($0) < 3600 } ?? false }

    private static func item(_ event: EKEvent) -> Item {
        Item(
            id: event.eventIdentifier ?? event.calendarItemIdentifier, title: event.title ?? "", date: event.startDate, end: event.endDate,
            hasTime: !event.isAllDay, isCompleted: false, listName: event.calendar?.title ?? "")
    }

    private static func item(_ reminder: EKReminder) -> Item {
        Item(
            id: reminder.calendarItemIdentifier, title: reminder.title ?? "", date: reminder.dueDateComponents.flatMap { Calendar.current.date(from: $0) },
            end: nil, hasTime: reminder.dueDateComponents?.hour != nil, isCompleted: reminder.isCompleted, listName: reminder.calendar?.title ?? "")
    }
}

enum CalendarTools {
    private static let itemOutput = ObjectSchema([
        SchemaField("id", .string, "Record id"), SchemaField("title", .string, "Title"), SchemaField("date", .dateTime, "Date", required: false),
        SchemaField("end", .dateTime, "End", required: false), SchemaField("has_time", .boolean, "Has a time"),
        SchemaField("completed", .boolean, "Done"), SchemaField("list", .string, "Calendar or list"),
    ])
    private static let listOutput = ObjectSchema([
        SchemaField("items", .array(.object(itemOutput)), "Items"), SchemaField("count", .integer(nil), "Number of items"),
    ])

    private static func evidence(_ item: EventStore.Item) -> [Evidence] {
        [Evidence(kind: .systemRecord, summary: "\(item.title) · \(item.listName)", reference: item.id)]
    }

    private static func list(_ items: [EventStore.Item], source: String) -> ToolOutput {
        ToolOutput(
            ["items": .array(items.map(\.json)), "count": .int(items.count)],
            evidence: [Evidence(kind: .systemRecord, summary: "\(source): \(items.count)")])
    }

    static func make() -> [any AgentTool] {
        let store = EventStore()

        let listEvents = NativeTool(
            ToolDescriptor(
                id: ToolID.calendarList, summary: "Lists calendar events for one or more days.", category: .calendar,
                input: ObjectSchema([SchemaField("from", .dateTime, "First day"), SchemaField("days", .integer(1...31), "Number of days")]),
                output: listOutput, permissions: [.calendars], risk: .readOnly, verification: .readBack)
        ) { input, _ in
            list(await store.events(from: try input.requiredDate("from"), days: input["days"]?.intValue ?? 1), source: "Calendar")
        }

        let createEvent = NativeTool(
            ToolDescriptor(
                id: ToolID.calendarCreate, summary: "Adds an event to the default calendar.", category: .calendar,
                input: ObjectSchema([
                    SchemaField("title", .string, "Title"), SchemaField("start", .dateTime, "Start"),
                    SchemaField("duration_minutes", .integer(5...1440), "Length in minutes", required: false),
                    SchemaField("all_day", .boolean, "All-day event", required: false),
                    SchemaField("location", .string, "Place", required: false), SchemaField("notes", .string, "Notes", required: false),
                ]), output: itemOutput, permissions: [.calendars], risk: .reversible, cancellation: .afterCurrentCall, verification: .readBack),
            find: { input in
                guard let title = input["title"]?.stringValue, let start = input["start"]?.dateValue,
                    let item = await store.recentEvent(title: title, start: start)
                else { return nil }
                return ToolOutput(item.json, evidence: evidence(item))
            },
            verify: { input, output in
                guard let id = output.value["id"]?.stringValue, let item = await store.event(id) else {
                    return .failed("The event is not in Calendar")
                }
                guard let start = input["start"]?.dateValue, let date = item.date, item.title == input["title"]?.stringValue,
                    abs(date.timeIntervalSince(start)) < 86_400
                else { return .failed("Calendar holds different details") }
                return .verified(evidence(item))
            }
        ) { input, _ in
            let item = try await store.createEvent(
                title: input.required("title"), start: input.requiredDate("start"), minutes: input["duration_minutes"]?.intValue ?? 60,
                allDay: input["all_day"]?.boolValue ?? false, location: input["location"]?.stringValue, notes: input["notes"]?.stringValue)
            return ToolOutput(item.json, evidence: evidence(item))
        }

        let updateEvent = NativeTool(
            ToolDescriptor(
                id: ToolID.calendarUpdate, summary: "Moves an existing event to another time.", category: .calendar,
                input: ObjectSchema([
                    SchemaField("id", .string, "Event id"), SchemaField("start", .dateTime, "New start"),
                    SchemaField("all_day", .boolean, "All-day event", required: false),
                ]), output: itemOutput, permissions: [.calendars], risk: .reversible, cancellation: .afterCurrentCall, verification: .readBack,
                isIdempotent: true)
        ) { input, _ in
            let item = try await store.updateEvent(input.required("id"), start: input.requiredDate("start"), allDay: input["all_day"]?.boolValue ?? false)
            return ToolOutput(item.json, evidence: evidence(item))
        }

        let listReminders = NativeTool(
            ToolDescriptor(
                id: ToolID.remindersList, summary: "Lists reminders.", category: .calendar,
                input: ObjectSchema([SchemaField("include_completed", .boolean, "Also show finished ones", required: false)]), output: listOutput,
                permissions: [.reminders], risk: .readOnly, verification: .readBack)
        ) { input, _ in
            list(await store.reminders(includeCompleted: input["include_completed"]?.boolValue ?? false), source: "Reminders")
        }

        let createReminder = NativeTool(
            ToolDescriptor(
                id: ToolID.remindersCreate, summary: "Adds a reminder, with an alert when it has a time.", category: .calendar,
                input: ObjectSchema([
                    SchemaField("title", .string, "What to remember"), SchemaField("due", .dateTime, "When", required: false),
                    SchemaField("has_time", .boolean, "Alert at the exact time", required: false), SchemaField("notes", .string, "Notes", required: false),
                ]), output: itemOutput, permissions: [.reminders], risk: .reversible, cancellation: .afterCurrentCall, verification: .readBack),
            find: { input in
                guard let title = input["title"]?.stringValue, let item = await store.recentReminder(title: title, due: input["due"]?.dateValue) else { return nil }
                return ToolOutput(item.json, evidence: evidence(item))
            },
            verify: { input, output in
                guard let id = output.value["id"]?.stringValue, let item = await store.reminder(id) else {
                    return .failed("The reminder is not in Reminders")
                }
                guard item.title == input["title"]?.stringValue else { return .failed("Reminders holds a different title") }
                if let due = input["due"]?.dateValue {
                    let precision: Calendar.Component = input["has_time"]?.boolValue == false ? .day : .minute
                    guard let date = item.date, Calendar.current.isDate(date, equalTo: due, toGranularity: precision) else {
                        return .failed("Reminders holds a different date")
                    }
                }
                return .verified(evidence(item))
            }
        ) { input, _ in
            let item = try await store.createReminder(
                title: input.required("title"), due: input["due"]?.dateValue, hasTime: input["has_time"]?.boolValue ?? true,
                notes: input["notes"]?.stringValue)
            return ToolOutput(item.json, evidence: evidence(item))
        }

        let updateReminder = NativeTool(
            ToolDescriptor(
                id: ToolID.remindersUpdate, summary: "Changes when an existing reminder is due.", category: .calendar,
                input: ObjectSchema([
                    SchemaField("id", .string, "Reminder id"), SchemaField("due", .dateTime, "New date"),
                    SchemaField("has_time", .boolean, "Alert at the exact time", required: false),
                ]), output: itemOutput, permissions: [.reminders], risk: .reversible, cancellation: .afterCurrentCall, verification: .readBack,
                isIdempotent: true)
        ) { input, _ in
            let item = try await store.updateReminder(input.required("id"), due: input.requiredDate("due"), hasTime: input["has_time"]?.boolValue ?? true)
            return ToolOutput(item.json, evidence: evidence(item))
        }

        let completeReminder = NativeTool(
            ToolDescriptor(
                id: ToolID.remindersComplete, summary: "Marks a reminder as done.", category: .calendar,
                input: ObjectSchema([SchemaField("id", .string, "Reminder id")]), output: itemOutput, permissions: [.reminders], risk: .reversible,
                cancellation: .afterCurrentCall, verification: .readBack, isIdempotent: true),
            verify: { input, _ in
                guard let id = input["id"]?.stringValue, let item = await store.reminder(id), item.isCompleted else {
                    return .failed("The reminder is still open")
                }
                return .verified(evidence(item))
            }
        ) { input, _ in
            let item = try await store.completeReminder(input.required("id"))
            return ToolOutput(item.json, evidence: evidence(item))
        }

        return [listEvents, createEvent, updateEvent, listReminders, createReminder, updateReminder, completeReminder]
    }
}
#endif
