#if os(iOS)
import AgentCore
import AgentPlanner
import Foundation

/// Says what happened, from the results the tools returned and never from what the plan intended.
struct TaskNarrator {
    let t: Strings

    func toolName(_ id: String) -> String { t.optional("tool.\(id)") ?? id }

    func phase(_ phase: TaskPhase) -> String { t("phase.\(phase.rawValue)") }

    func state(_ state: StepState) -> String { t("step.\(state.rawValue)") }

    func failure(_ failure: AgentFailure) -> String {
        if let text = t.optional("failure.message.\(failure.message)") { return text }
        if failure.kind == .permissionDenied, let permission = PermissionKind(rawValue: failure.message) {
            return t("failure.permission", t("permission.\(permission.rawValue)"))
        }
        let reason = t("failure.\(failure.kind.rawValue)")
        // Details from the tools are written in English; they help, but they never stand alone.
        return failure.message.isEmpty || [.cancelled, .approvalDenied, .loopDetected].contains(failure.kind) ? reason : "\(reason)\n\(failure.message)"
    }

    /// The text shown and spoken when a task ends.
    func summary(_ record: AgentTaskRecord) -> String {
        switch record.phase {
        case .succeeded, .finishedUnverified:
            var parts = record.graph.steps.compactMap { outcome($0, in: record) }
            if parts.isEmpty { parts = [t("result.done")] }
            for step in record.graph.steps {
                if case .unverifiable(let reason) = step.verification, let step = record.graph.step(step.id), step.toolID == ToolID.textAnalyze {
                    parts.append("⚠︎ \(reason)")
                }
            }
            return parts.joined(separator: "\n\n")
        case .cancelled: return t("result.cancelled")
        case .needsUser, .failed:
            let done = record.graph.steps.compactMap { outcome($0, in: record) }
            let problem = record.failure.map(failure) ?? t("failure.unknown")
            return (done + [problem]).joined(separator: "\n\n")
        default: return ""
        }
    }

    private func outcome(_ step: TaskStep, in record: AgentTaskRecord) -> String? {
        guard step.state.allowsDependents, let value = step.output?.value else { return nil }
        // Material that a later step worked with is not repeated in the answer.
        let isMaterial = record.graph.steps.contains { $0.dependsOn.contains(step.id) }
        if isMaterial, [ToolID.documentExtract, ToolID.imageAnalyze, ToolID.webOpen, ToolID.webSearch, ToolID.textAnalyze].contains(step.toolID),
            step.toolID != ToolID.textAnalyze || record.graph.steps.contains(where: { $0.dependsOn.contains(step.id) && $0.toolID == ToolID.textTranslate })
        {
            return nil
        }
        let title = value["title"]?.stringValue ?? ""
        switch step.toolID {
        case ToolID.remindersCreate, ToolID.remindersUpdate:
            guard let date = value["date"]?.dateValue else { return t("result.reminder", title) }
            return t("result.reminder.date", title, t.date(date, hasTime: value["has_time"]?.boolValue ?? true))
        case ToolID.remindersComplete: return t("result.reminder.done", title)
        case ToolID.calendarCreate, ToolID.calendarUpdate:
            let date = value["date"]?.dateValue.map { t.date($0, hasTime: value["has_time"]?.boolValue ?? true) } ?? ""
            return t("result.event", title, date)
        case ToolID.calendarList: return list(value, heading: "result.events", empty: "result.events.none")
        case ToolID.remindersList: return list(value, heading: "result.reminders", empty: "result.reminders.none")
        case ToolID.contactsSearch:
            let people = value["people"]?.arrayValue ?? []
            guard !people.isEmpty else { return t("result.people.none") }
            return people.map { person in
                let details = ((person["phones"]?.arrayValue ?? []) + (person["emails"]?.arrayValue ?? [])).compactMap(\.stringValue)
                return "\(person["name"]?.stringValue ?? "")\n\(details.joined(separator: "\n"))"
            }.joined(separator: "\n\n")
        case ToolID.messageCompose, ToolID.mailCompose:
            return t(value["status"] == "saved" ? "result.draft" : "result.sent", value["recipient"]?.stringValue ?? "")
        case ToolID.phoneCall: return t("result.call", value["recipient"]?.stringValue ?? "")
        case ToolID.webSearch: return t("result.search", value["count"]?.intValue ?? 0) + "\n\n" + (value["text"]?.stringValue ?? "")
        case ToolID.webOpen, ToolID.webExtract:
            return [title, value["price"]?.stringValue, value["url"]?.stringValue].compactMap { $0 }.joined(separator: "\n")
        case ToolID.webFillForm: return t("result.form", (value["filled"]?.arrayValue ?? []).count)
        case ToolID.webSubmitForm: return t("result.submitted")
        case ToolID.reportSave: return t("result.report", value["file"]?.stringValue ?? "")
        case ToolID.filesList:
            let files = (value["files"]?.arrayValue ?? []).compactMap(\.stringValue)
            return files.isEmpty ? t("result.files.none") : files.joined(separator: "\n")
        case ToolID.filesDelete: return t("result.deleted", value["name"]?.stringValue ?? "")
        case ToolID.clipboardWrite: return t("result.copied")
        case ToolID.mapsNavigate: return t("result.maps", value["destination"]?.stringValue ?? "")
        case ToolID.appOpen: return t("result.opened")
        case ToolID.shortcutsRun: return [t("result.shortcut", value["name"]?.stringValue ?? ""), value["text"]?.stringValue].compactMap { $0 }.joined(separator: "\n")
        case ToolID.textAnalyze, ToolID.textTranslate, ToolID.clipboardRead, ToolID.imageAnalyze, ToolID.imageCompare, ToolID.memorySearch,
            ToolID.documentExtract:
            let text = value["text"]?.stringValue ?? ""
            return text.isEmpty ? t("result.nothing") : text.count > 6000 ? "\(text.prefix(6000))…" : text
        default: return nil
        }
    }

    private func list(_ value: JSONValue, heading: String, empty: String) -> String {
        let items = value["items"]?.arrayValue ?? []
        guard !items.isEmpty else { return t(empty) }
        let lines = items.prefix(12).map { item -> String in
            let title = item["title"]?.stringValue ?? ""
            guard let date = item["date"]?.dateValue else { return "• \(title)" }
            return "• \(title) — \(t.date(date, hasTime: item["has_time"]?.boolValue ?? true))"
        }
        return ([t(heading, items.count)] + lines).joined(separator: "\n")
    }

    /// The exact values an approval would use, in reading order.
    func fields(_ arguments: JSONValue, of tool: ToolDescriptor) -> [(label: String, value: String)] {
        tool.input.fields.compactMap { field in
            guard let value = arguments[field.name], !value.isNull else { return nil }
            let label = t.optional("field.\(field.name)") ?? field.name
            if let date = value.dateValue, case .dateTime = field.type {
                return (label, t.date(date, hasTime: arguments["has_time"]?.boolValue ?? !(arguments["all_day"]?.boolValue ?? false)))
            }
            if let flag = value.boolValue { return (label, t(flag ? "yes" : "no")) }
            if let items = value.arrayValue {
                let lines = items.map { item in item["name"].map { "\($0.plainText): \(item["value"]?.plainText ?? "")" } ?? item.plainText }
                return (label, lines.joined(separator: "\n"))
            }
            return (label, value.plainText)
        }
    }

    func message(_ body: AgentMessage.Body) -> String {
        switch body {
        case .routed(let reason): t("log.routed.\(reason)")
        case .planned(let count): t("log.planned", count)
        case .contextFound(let count): t("log.context", count)
        case .stepStarted(let step): t("log.started", step)
        case .stepFinished(let step, let state): "\(step): \(self.state(state))"
        case .retry(let step, let attempt, _): t("log.retry", step, attempt)
        case .alternative(let step, let tool): t("log.alternative", step, toolName(tool))
        case .replanned: t("log.replanned")
        case .corrected(let step): t("log.corrected", step)
        case .approval(let step, let granted): t(granted ? "log.approved" : "log.denied", step)
        case .verdict(let met, let total): t("log.verdict", met, total)
        case .suspiciousContent(let phrase): t("log.suspicious", phrase)
        case .note(let text): text
        }
    }
}
#endif
