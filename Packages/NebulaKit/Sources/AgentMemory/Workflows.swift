import AgentCore
import AgentPlanner
import Foundation
import Persistence

/// A sequence the person saved. It runs when they say or tap it; iOS gives apps no way to run it unattended.
public struct Workflow: Hashable, Codable, Sendable, Identifiable {
    public struct Input: Hashable, Codable, Sendable, Identifiable {
        public var id: String
        public var prompt: String
        public init(id: String, prompt: String) {
            self.id = id
            self.prompt = prompt
        }
    }

    public enum Condition: Hashable, Codable, Sendable {
        case hours(from: Int, to: Int)
        case weekdays([Int])
        case online
    }

    public struct Step: Hashable, Codable, Sendable, Identifiable {
        public var id: String
        public var toolID: String
        /// May contain `{"$input": "id"}`, `{"$date": "today"}` and references to earlier steps.
        public var arguments: JSONValue
        public var dependsOn: [String]
        public init(id: String, toolID: String, arguments: JSONValue, dependsOn: [String] = []) {
            self.id = id
            self.toolID = toolID
            self.arguments = arguments
            self.dependsOn = dependsOn
        }
    }

    public let id: UUID
    public var name: String
    public var triggers: [String]
    public var inputs: [Input]
    public var conditions: [Condition]
    public var steps: [Step]
    public var isEnabled: Bool
    public var createdAt: Date

    public init(
        id: UUID = UUID(), name: String, triggers: [String], inputs: [Input] = [], conditions: [Condition] = [], steps: [Step],
        isEnabled: Bool = true, createdAt: Date = Date()
    ) {
        self.id = id
        self.name = name
        self.triggers = triggers
        self.inputs = inputs
        self.conditions = conditions
        self.steps = steps
        self.isEnabled = isEnabled
        self.createdAt = createdAt
    }

    /// Conditions that do not hold right now, so the UI can say why nothing ran.
    public func unmetConditions(now: Date, calendar: Calendar, isOnline: Bool) -> [Condition] {
        conditions.filter { condition in
            switch condition {
            case .hours(let from, let to):
                let hour = calendar.component(.hour, from: now)
                return !(from <= to ? (from..<to).contains(hour) : hour >= from || hour < to)
            case .weekdays(let days): return !days.contains(calendar.component(.weekday, from: now))
            case .online: return !isOnline
            }
        }
    }

    public func makeGraph(inputs values: [String: String], now: Date, calendar: Calendar) throws -> TaskGraph {
        let steps = try steps.map { step in
            TaskStep(
                id: step.id, toolID: step.toolID, arguments: try fill(step.arguments, values, now, calendar),
                dependsOn: step.dependsOn)
        }
        return try TaskGraph(steps)
    }

    private func fill(_ value: JSONValue, _ inputs: [String: String], _ now: Date, _ calendar: Calendar) throws -> JSONValue {
        switch value {
        case .object(let object):
            if let name = object["$input"]?.stringValue {
                guard let text = inputs[name], !text.isEmpty else { throw AgentFailure(.invalidInput, "Missing input \(name)") }
                return .string(text)
            }
            if object["$date"]?.stringValue == "today" {
                return .string(ISODate.string(calendar.startOfDay(for: now), timeZone: calendar.timeZone))
            }
            return .object(try object.mapValues { try fill($0, inputs, now, calendar) })
        case .array(let items): return .array(try items.map { try fill($0, inputs, now, calendar) })
        default: return value
        }
    }
}

public enum WorkflowLearner {
    /// Turns a finished task into a workflow. Only proven steps are kept, and today's date stays "today".
    public static func learn(from record: AgentTaskRecord, name: String, trigger: String, calendar: Calendar) throws -> Workflow {
        guard record.phase == .succeeded else {
            throw AgentFailure(.invalidInput, "Only a task that succeeded can become a workflow")
        }
        let kept = record.graph.steps.filter { $0.state == .succeeded }
        let keptIDs = Set(kept.map(\.id))
        let steps = kept.map { step in
            Workflow.Step(
                id: step.id, toolID: step.toolID, arguments: generalize(step.arguments, day: record.createdAt, calendar),
                dependsOn: step.dependsOn.filter(keptIDs.contains))
        }
        return Workflow(name: name, triggers: [trigger], steps: steps)
    }

    private static func generalize(_ value: JSONValue, day: Date, _ calendar: Calendar) -> JSONValue {
        switch value {
        case .object(let object): return .object(object.mapValues { generalize($0, day: day, calendar) })
        case .array(let items): return .array(items.map { generalize($0, day: day, calendar) })
        case .string:
            if let date = value.dateValue, date == calendar.startOfDay(for: day) { return ["$date": "today"] }
            return value
        default: return value
        }
    }

    /// Reads "every time I say morning routine, show my calendar and reminders".
    public static func definition(in command: String) -> (trigger: String, action: String)? {
        let normal = TextNormalizer.normalize(command)
        let openings = ["every time i say", "whenever i say", "when i say", "كل ما اقول", "كل ما قول", "لما اقول", "لما قول", "كلما قلت", "عندما اقول"]
        guard let opening = openings.first(where: { normal.contains($0) }) else { return nil }
        let words = TextNormalizer.tokens(command)
        let marker = TextNormalizer.words(opening)
        guard let start = words.indices.first(where: { index in
            marker.indices.allSatisfy { index + $0 < words.count && words[index + $0].normal == marker[$0] }
        }) else { return nil }
        let rest = Array(words[(start + marker.count)...])
        let quotes = CharacterSet(charactersIn: "\"“”«»'‘’،,: ")
        guard let cut = rest.firstIndex(where: { $0.raw.hasSuffix(",") || $0.raw.hasSuffix("،") }), cut + 1 < rest.count else { return nil }
        let trigger = rest[...cut].map(\.raw).joined(separator: " ").trimmingCharacters(in: quotes)
        let action = rest[(cut + 1)...].map(\.raw).joined(separator: " ")
        return trigger.isEmpty || action.isEmpty ? nil : (trigger, action)
    }
}

public actor WorkflowStore {
    private let workflows: Repository<Workflow>

    public init(store: any DocumentStore) {
        workflows = Repository(store, collection: "workflows")
    }

    public func all() async throws -> [Workflow] { try await workflows.all() }

    public func save(_ workflow: Workflow) async throws {
        try await workflows.save(workflow, id: workflow.id.uuidString, date: workflow.createdAt)
    }

    public func delete(_ id: UUID) async throws { try await workflows.delete(id.uuidString) }

    /// The whole command must be the trigger, so a phrase inside a longer sentence never fires one by accident.
    public func match(_ command: String) async throws -> Workflow? {
        let said = Self.key(command)
        guard !said.isEmpty else { return nil }
        return try await all().first { $0.isEnabled && $0.triggers.contains { Self.key($0) == said } }
    }

    private static func key(_ text: String) -> String { TextNormalizer.words(text).joined(separator: " ") }
}

public struct ConversationMessage: Hashable, Codable, Sendable, Identifiable {
    public enum Author: String, Codable, Sendable { case user, agent }

    public let id: UUID
    public let author: Author
    public var text: String
    public let date: Date
    public var taskID: UUID?

    public init(id: UUID = UUID(), author: Author, text: String, date: Date = Date(), taskID: UUID? = nil) {
        self.id = id
        self.author = author
        self.text = text
        self.date = date
        self.taskID = taskID
    }
}

public struct Conversation: Hashable, Codable, Sendable, Identifiable {
    public let id: UUID
    public var messages: [ConversationMessage]
    /// What the older, dropped turns were about.
    public var summary: String?
    public let createdAt: Date
    public var updatedAt: Date

    public init(id: UUID = UUID(), messages: [ConversationMessage] = [], createdAt: Date = Date()) {
        self.id = id
        self.messages = messages
        self.createdAt = createdAt
        self.updatedAt = createdAt
    }

    public var title: String { messages.first { $0.author == .user }?.text ?? "" }

    /// The newest turns that fit the budget, oldest first. One character counts as a third of a token,
    /// which is on the safe side for Arabic.
    public func recentTurns(tokenBudget: Int) -> [ChatTurn] {
        var remaining = tokenBudget * 3
        var turns: [ChatTurn] = []
        for message in messages.reversed() where !message.text.isEmpty {
            remaining -= message.text.count
            guard remaining > 0 || turns.isEmpty else { break }
            turns.append(ChatTurn(message.author == .user ? .user : .assistant, message.text))
        }
        return turns.reversed()
    }
}

public actor ConversationStore {
    private let conversations: Repository<Conversation>

    public init(store: any DocumentStore) {
        conversations = Repository(store, collection: "conversations")
    }

    public func all() async throws -> [Conversation] { try await conversations.all() }

    public func save(_ conversation: Conversation) async throws {
        try await conversations.save(conversation, id: conversation.id.uuidString, date: conversation.updatedAt)
    }

    public func delete(_ id: UUID) async throws { try await conversations.delete(id.uuidString) }

    public func deleteAll() async throws { try await conversations.deleteAll() }
}
