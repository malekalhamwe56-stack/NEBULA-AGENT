import AgentCore
import Foundation

/// Applies "no, make it Friday" to a task that already exists, without ever creating a second record.
public struct CorrectionEngine: Sendable {
    public enum Outcome: Hashable, Sendable {
        /// The step had not run: its arguments were changed in place.
        case updated(AgentTaskRecord, stepID: String)
        /// The step had already run: this step edits the record it created.
        case followUp(TaskStep)
        case notUnderstood
    }

    private struct Target {
        let dateField: String
        let hasTime: (JSONValue) -> Bool
        let withTime: (inout [String: JSONValue], Bool) -> Void
        let updateTool: String
    }

    public init() {}

    public func apply(_ utterance: String, to record: AgentTaskRecord, now: Date, calendar: Calendar) -> Outcome {
        let tokens = TextNormalizer.tokens(utterance)
        let parsed = MomentParser().parse(tokens)
        guard !parsed.moment.isEmpty else { return .notUnderstood }
        // The most recent dated step is the one a person means.
        guard let step = record.graph.steps.last(where: { target(for: $0.toolID) != nil }), let target = target(for: step.toolID) else {
            return .notUnderstood
        }
        let current = step.arguments[target.dateField]?.dateValue.map {
            Moment(date: $0, hasTime: target.hasTime(step.arguments), calendar: calendar)
        }
        let merged = (current ?? Moment()).overridden(by: parsed.moment)
        guard let date = merged.resolve(now: now, calendar: calendar) else { return .notUnderstood }
        let newDate = JSONValue.string(ISODate.string(date, timeZone: calendar.timeZone))

        switch step.state {
        case .pending, .blocked, .awaitingApproval:
            guard var arguments = step.arguments.objectValue else { return .notUnderstood }
            arguments[target.dateField] = newDate
            target.withTime(&arguments, merged.hasTime)
            var updated = record
            updated.graph.update(step.id) { $0.arguments = .object(arguments) }
            updated.note(.planner, .corrected(step.id))
            return .updated(updated, stepID: step.id)
        case .succeeded, .unverified:
            guard let recordID = step.output?.value["id"]?.stringValue else { return .notUnderstood }
            var arguments: [String: JSONValue] = ["id": .string(recordID), target.dateField: newDate]
            target.withTime(&arguments, merged.hasTime)
            let number = record.graph.steps.count + 1
            return .followUp(
                TaskStep(id: "fix\(number)", toolID: target.updateTool, arguments: .object(arguments), dependsOn: [step.id]))
        case .running, .verifying, .failed, .skipped, .cancelled:
            return .notUnderstood
        }
    }

    private func target(for toolID: String) -> Target? {
        switch toolID {
        case ToolID.remindersCreate, ToolID.remindersUpdate:
            Target(
                dateField: "due", hasTime: { $0["has_time"]?.boolValue ?? true }, withTime: { $0["has_time"] = .bool($1) },
                updateTool: ToolID.remindersUpdate)
        case ToolID.calendarCreate, ToolID.calendarUpdate:
            Target(
                dateField: "start", hasTime: { !($0["all_day"]?.boolValue ?? false) }, withTime: { $0["all_day"] = .bool(!$1) },
                updateTool: ToolID.calendarUpdate)
        default: nil
        }
    }
}
