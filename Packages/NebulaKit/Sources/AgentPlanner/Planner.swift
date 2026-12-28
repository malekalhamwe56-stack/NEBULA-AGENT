import AgentCore
import Foundation

public struct Attachment: Hashable, Codable, Sendable, Identifiable {
    public enum Kind: String, Codable, Sendable { case document, image }
    public let id: String
    public let name: String
    public let kind: Kind
    public let url: URL

    public init(id: String, name: String, kind: Kind, url: URL) {
        self.id = id
        self.name = name
        self.kind = kind
        self.url = url
    }
}

public struct PlanningContext: Sendable {
    public var tools: [ToolDescriptor]
    public var attachments: [Attachment]
    /// Preferences and facts the person approved, already filtered for relevance.
    public var memories: [String]
    public var now: Date
    public var calendar: Calendar

    public init(
        tools: [ToolDescriptor], attachments: [Attachment] = [], memories: [String] = [], now: Date = Date(),
        calendar: Calendar = .current
    ) {
        self.tools = tools
        self.attachments = attachments
        self.memories = memories
        self.now = now
        self.calendar = calendar
    }
}

public struct Plan: Hashable, Sendable {
    public var goal: GoalSpec
    public var graph: TaskGraph
    public var tokensUsed: Int

    public init(goal: GoalSpec, graph: TaskGraph, tokensUsed: Int = 0) {
        self.goal = goal
        self.graph = graph
        self.tokensUsed = tokensUsed
    }

    /// Every step must be proven. This is the floor; a planner may add more checks.
    public static func defaultCriteria(for graph: TaskGraph, tools: [ToolDescriptor]) -> [SuccessCriterion] {
        let summaries = Dictionary(tools.map { ($0.id, $0.summary) }, uniquingKeysWith: { first, _ in first })
        return graph.steps.map { step in
            SuccessCriterion(
                id: "verified-\(step.id)", summary: summaries[step.toolID] ?? step.toolID, check: .stepVerified(step.id))
        }
    }
}

public enum PlanningOutcome: Hashable, Sendable {
    case plan(Plan)
    case needsDetail(toolID: String, missing: [String])
    case unsupported(UnsupportedRequest)
    /// The model wants to ask something first.
    case question(String)
    /// No action is needed, only an answer.
    case conversation
}

public protocol Planning: Sendable {
    func plan(_ command: String, context: PlanningContext) async throws -> PlanningOutcome
    func replan(_ record: AgentTaskRecord, failure: AgentFailure, context: PlanningContext) async throws -> [TaskStep]?
}

/// What a command needs, judged by plain rules before any model is loaded.
public struct CommandProfile: Hashable, Sendable {
    public enum Kind: String, Sendable { case action, multiStep, conversation }
    public var kind: Kind
    public var need: ReasoningNeed
    public var language: CommandLanguage

    public static func judge(_ command: String, attachments: [Attachment] = []) -> CommandProfile {
        let language = LanguageDetector.detect(command)
        let phrase = Phrase(command)
        let work = phrase.has([
            "compare", "summarize", "summarise", "report", "extract", "analyze", "analyse", "research", "translate", "find the cheapest", "save",
            "قارن", "لخص", "لخصلي", "تقرير", "استخرج", "حلل", "حللي", "ترجم", "ترجملي", "احفظ", "ارخص", "بحث",
        ])
        let connectors = phrase.tokens.filter { ["then", "ثم", "وبعدين", "بعدين", "وبعدها"].contains($0.normal) }.count
        if work, !attachments.isEmpty || connectors > 0 || phrase.tokens.count > 8 {
            return CommandProfile(kind: .multiStep, need: .deep, language: language)
        }
        if connectors > 0 { return CommandProfile(kind: .multiStep, need: .standard, language: language) }
        if work { return CommandProfile(kind: .multiStep, need: .standard, language: language) }
        let need: ReasoningNeed = phrase.tokens.count <= 6 ? .light : (phrase.tokens.count > 40 ? .deep : .standard)
        return CommandProfile(kind: .conversation, need: need, language: language)
    }
}

/// Turns everyday commands into plans without a model.
public struct DeterministicPlanner: Planning {
    private let router = IntentRouter()

    public init() {}

    public func plan(_ command: String, context: PlanningContext) async throws -> PlanningOutcome {
        let language = LanguageDetector.detect(command)
        if let documents = try documentPlan(command, context: context, language: language) { return documents }

        let segments = Self.segments(command)
        var intents: [ToolIntent] = []
        for segment in segments {
            switch router.route(segment, now: context.now, calendar: context.calendar) {
            case .tools(let found): intents += found
            case .needsDetail(let toolID, let missing) where segments.count == 1:
                return .needsDetail(toolID: toolID, missing: missing)
            case .unsupported(let request): return .unsupported(request)
            case .needsDetail, .none:
                // One unclear part means a model must read the whole command.
                return .conversation
            }
        }
        let known = Dictionary(context.tools.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
        guard !intents.isEmpty, intents.allSatisfy({ known[$0.toolID] != nil }) else { return .conversation }

        var steps: [TaskStep] = []
        var lastSideEffect: String?
        for (index, intent) in intents.enumerated() {
            let id = "s\(index + 1)"
            let hasSideEffects = known[intent.toolID]?.hasSideEffects ?? true
            // The spoken order matters once something changes the world.
            let dependsOn = hasSideEffects ? steps.last.map { [$0.id] } ?? [] : lastSideEffect.map { [$0] } ?? []
            steps.append(TaskStep(id: id, toolID: intent.toolID, arguments: intent.arguments, dependsOn: dependsOn))
            if hasSideEffects { lastSideEffect = id }
        }
        let graph = try TaskGraph(steps)
        let goal = GoalSpec(
            command: command, language: language, criteria: Plan.defaultCriteria(for: graph, tools: context.tools))
        return .plan(Plan(goal: goal, graph: graph))
    }

    /// Reading attached files, working on them together, and saving a report always has the same shape,
    /// so it is built here instead of being guessed by a model. The model only writes the analysis.
    private func documentPlan(_ command: String, context: PlanningContext, language: CommandLanguage) throws -> PlanningOutcome? {
        let phrase = Phrase(command)
        guard !context.attachments.isEmpty else { return nil }
        let known = Set(context.tools.map(\.id))
        var steps: [TaskStep] = []
        for (index, attachment) in context.attachments.enumerated() {
            let toolID = attachment.kind == .image ? ToolID.imageAnalyze : ToolID.documentExtract
            guard known.contains(toolID) else { return nil }
            steps.append(TaskStep(id: "read\(index + 1)", toolID: toolID, arguments: ["file": .string(attachment.url.absoluteString)]))
        }
        if Self.wantsOnlyTheText(phrase) {
            let graph = try TaskGraph(steps)
            let goal = GoalSpec(command: command, language: language, criteria: Plan.defaultCriteria(for: graph, tools: context.tools))
            return .plan(Plan(goal: goal, graph: graph))
        }
        guard known.contains(ToolID.textAnalyze) else { return nil }
        let reads = steps.map(\.id)
        let output: CommandLanguage =
            phrase.has(["arabic", "بالعربي", "العربيه", "عربي"]) ? .arabic
            : phrase.has(["in english", "بالانجليزي", "الانجليزيه", "انجليزي"]) ? .english : language.reply
        steps.append(
            TaskStep(
                id: "analyze", toolID: ToolID.textAnalyze,
                arguments: [
                    "instruction": .string(command),
                    "texts": .array(reads.map { StepReference.to($0, "text") }),
                    "language": .string(output.rawValue),
                ], dependsOn: reads))
        if phrase.has(["save", "report", "file", "export", "احفظ", "تقرير", "ملف", "خزن"]), known.contains(ToolID.reportSave) {
            steps.append(
                TaskStep(
                    id: "save", toolID: ToolID.reportSave,
                    arguments: [
                        "title": .string(output == .arabic ? "تقرير" : "Report"),
                        "content": StepReference.to("analyze", "text"),
                        "sources": .array(context.attachments.map { .string($0.name) }),
                    ], dependsOn: ["analyze"]))
        }
        let graph = try TaskGraph(steps)
        var criteria = Plan.defaultCriteria(for: graph, tools: context.tools)
        criteria.append(
            SuccessCriterion(id: "has-analysis", summary: command, check: .outputPresent(step: "analyze", path: "text")))
        return .plan(Plan(goal: GoalSpec(command: command, language: language, criteria: criteria), graph: graph))
    }

    /// "Read this" and "extract the text" are finished once the file has been read.
    private static func wantsOnlyTheText(_ phrase: Phrase) -> Bool {
        phrase.has(["read this", "read it", "read the text", "extract the text", "extract text", "اقرا", "اقرالي", "استخرج النص", "طلع النص", "انسخ النص"])
            && !phrase.has([
                "and", "then", "compare", "summarize", "translate", "report", "what", "why", "how", "قارن", "لخص", "ترجم", "تقرير", "شو", "ليش", "كيف", "احفظ",
            ])
    }

    public func replan(_ record: AgentTaskRecord, failure: AgentFailure, context: PlanningContext) async throws -> [TaskStep]? {
        nil
    }

    static func segments(_ command: String) -> [String] {
        let tokens = TextNormalizer.tokens(command)
        let connectors: Set<String> = ["then", "ثم", "وبعدين", "بعدين", "وبعدها"]
        var parts: [[TextToken]] = [[]]
        for token in tokens {
            if connectors.contains(token.normal) {
                parts.append([])
            } else {
                parts[parts.count - 1].append(token)
            }
        }
        return parts.filter { !$0.isEmpty }.map { part in
            var words = part.map(\.raw)
            if words.last?.lowercased() == "and" { words.removeLast() }
            return words.joined(separator: " ")
        }
    }
}

/// Asks a local model for a plan, then checks every line of it against the real tools.
public struct ModelPlanner: Planning {
    private let generator: any TextGenerating
    private let maxSteps: Int

    public init(generator: any TextGenerating, maxSteps: Int = 12) {
        self.generator = generator
        self.maxSteps = maxSteps
    }

    public func plan(_ command: String, context: PlanningContext) async throws -> PlanningOutcome {
        let language = LanguageDetector.detect(command)
        var turns = [ChatTurn(.system, PlannerPrompt.system(context)), ChatTurn(.user, command)]
        var tokens = 0
        // One repair round: the model sees exactly what was wrong with its plan.
        for attempt in 0..<2 {
            let answer = try await generator.complete(
                TextRequest(turns: turns, need: .deep, language: language, maxTokens: 900, temperature: 0.1))
            tokens += answer.tokens
            do {
                switch try PlanParser.parse(answer.text, tools: context.tools, maxSteps: maxSteps) {
                case .question(let text): return .question(text)
                case .answer: return .conversation
                case .steps(let steps):
                    let graph = try TaskGraph(steps)
                    let goal = GoalSpec(
                        command: command, language: language, criteria: Plan.defaultCriteria(for: graph, tools: context.tools))
                    return .plan(Plan(goal: goal, graph: graph, tokensUsed: tokens))
                }
            } catch {
                guard attempt == 0 else { throw AgentFailure(.invalidInput, "The model could not write a valid plan: \(error)") }
                turns.append(ChatTurn(.assistant, answer.text))
                turns.append(ChatTurn(.user, "That plan is not valid: \(error). Reply with corrected JSON only."))
            }
        }
        throw AgentFailure(.invalidInput, "The model could not write a valid plan")
    }

    public func replan(_ record: AgentTaskRecord, failure: AgentFailure, context: PlanningContext) async throws -> [TaskStep]? {
        let done = record.graph.steps.filter { $0.state.allowsDependents }
            .map { "- \($0.id): \($0.toolID) finished" }.joined(separator: "\n")
        let request = """
            Goal: \(record.goal.command)
            Finished steps, which must not be repeated:
            \(done.isEmpty ? "- none" : done)
            The last step failed (\(failure.kind.rawValue)). Plan only the remaining steps, using other tools where needed. \
            New step ids must not reuse finished ids.
            """
        let answer = try await generator.complete(
            TextRequest(
                turns: [ChatTurn(.system, PlannerPrompt.system(context)), ChatTurn(.user, request)], need: .deep,
                language: record.goal.language, maxTokens: 900, temperature: 0.1))
        guard case .steps(let steps) = try PlanParser.parse(answer.text, tools: context.tools, maxSteps: maxSteps) else {
            return nil
        }
        return steps
    }
}

enum PlannerPrompt {
    static func system(_ context: PlanningContext) -> String {
        let tools = context.tools.sorted { $0.id < $1.id }.map { tool in
            let fields = tool.input.fields.map { "\($0.name)\($0.isRequired ? "" : "?"): \(name(of: $0.type))" }
            let outputs = tool.output.fields.map(\.name)
            return "- \(tool.id)(\(fields.joined(separator: ", "))) -> \(outputs.joined(separator: ", ")). \(tool.summary)"
        }.joined(separator: "\n")
        let files = context.attachments.map { "- \($0.kind.rawValue) \"\($0.name)\": \($0.url.absoluteString)" }
        let memories = context.memories.map { "- \($0)" }
        return """
            You plan tasks for an iPhone assistant. You never perform them. Use only these tools:
            \(tools)

            Reply with JSON only, in one of these forms:
            {"steps":[{"id":"s1","tool":"tool.id","args":{},"after":[]}]}
            {"ask":"one short question, in the user's language"}
            {"answer":true}

            Rules:
            - To use the result of an earlier step, write {"$from":"s1.field"} as the value and list s1 in "after".
            - Steps without "after" may run at the same time.
            - Dates are ISO 8601. Now is \(ISODate.string(context.now, timeZone: context.calendar.timeZone)).
            - Choose {"answer":true} when no tool is needed.
            - Never invent a tool, a field, a phone number or an address.\
            \(files.isEmpty ? "" : "\n\nAttached files:\n" + files.joined(separator: "\n"))\
            \(memories.isEmpty ? "" : "\n\nWhat the user told you before:\n" + memories.joined(separator: "\n"))
            """
    }

    private static func name(of type: SchemaType) -> String {
        switch type {
        case .string: "text"
        case .choice(let options): options.joined(separator: "|")
        case .integer: "integer"
        case .number: "number"
        case .boolean: "true|false"
        case .dateTime: "date"
        case .url: "url"
        case .array(let element): "[\(name(of: element))]"
        case .object: "object"
        case .any: "any"
        }
    }
}

public enum PlanParser {
    public enum Parsed: Hashable, Sendable {
        case steps([TaskStep])
        case question(String)
        case answer
    }

    public static func parse(_ text: String, tools: [ToolDescriptor], maxSteps: Int) throws -> Parsed {
        guard let object = firstObject(in: text) else {
            throw AgentFailure(.invalidInput, "no JSON object found")
        }
        if let question = object["ask"]?.stringValue, !question.isEmpty { return .question(question) }
        if object["answer"] != nil { return .answer }
        guard let items = object["steps"]?.arrayValue, !items.isEmpty else {
            throw AgentFailure(.invalidInput, "\"steps\" is missing or empty")
        }
        guard items.count <= maxSteps else { throw AgentFailure(.budgetExceeded, "more than \(maxSteps) steps") }
        let known = Dictionary(tools.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
        let steps = try items.enumerated().map { index, item -> TaskStep in
            let id = item["id"]?.stringValue ?? "s\(index + 1)"
            guard let toolID = item["tool"]?.stringValue, let tool = known[toolID] else {
                throw AgentFailure(.unsupported, "step \(id) uses a tool that does not exist")
            }
            let arguments = item["args"] ?? [:]
            try validate(arguments, against: tool.input, step: id)
            let referenced = StepReference.references(in: arguments).map(\.stepID)
            let after = (item["after"]?.arrayValue ?? []).compactMap(\.stringValue)
            let dependsOn = (after + referenced).reduce(into: [String]()) { if !$0.contains($1) { $0.append($1) } }
            return TaskStep(id: id, toolID: toolID, arguments: arguments, dependsOn: dependsOn)
        }
        try TaskGraph.validate(steps)
        return .steps(steps)
    }

    /// Values that come from another step are checked when they exist, just before the step runs.
    static func validate(_ arguments: JSONValue, against schema: ObjectSchema, step: String) throws {
        guard let object = arguments.objectValue else { throw SchemaViolation(path: step, reason: "args must be an object") }
        let references = Set(object.filter { !StepReference.references(in: $0.value).isEmpty }.map(\.key))
        let literal = JSONValue.object(object.filter { !references.contains($0.key) })
        let known = Set(schema.fields.map(\.name))
        if let extra = references.subtracting(known).sorted().first {
            throw SchemaViolation(path: "\(step).\(extra)", reason: "unknown field")
        }
        try ObjectSchema(schema.fields.filter { !references.contains($0.name) }).validate(literal, path: step)
    }

    /// Finds the first complete JSON object, whatever the model wrote around it.
    static func firstObject(in text: String) -> JSONValue? {
        var search = text[...]
        if let end = text.range(of: "</think>", options: .backwards) { search = text[end.upperBound...] }
        while let start = search.firstIndex(of: "{") {
            if let end = matchingBrace(in: search[start...]) {
                let candidate = String(search[start...end])
                if let value = decode(candidate) { return value }
            }
            search = search[search.index(after: start)...]
        }
        return nil
    }

    private static func decode(_ text: String) -> JSONValue? {
        if let value = try? JSONValue.parse(text), value.objectValue != nil { return value }
        let repaired = text.replacingOccurrences(of: #",\s*([}\]])"#, with: "$1", options: .regularExpression)
        guard let value = try? JSONValue.parse(repaired), value.objectValue != nil else { return nil }
        return value
    }

    private static func matchingBrace(in text: Substring) -> Substring.Index? {
        var depth = 0
        var inString = false
        var escaped = false
        for index in text.indices {
            let character = text[index]
            if inString {
                if escaped { escaped = false } else if character == "\\" { escaped = true } else if character == "\"" { inString = false }
                continue
            }
            switch character {
            case "\"": inString = true
            case "{": depth += 1
            case "}":
                depth -= 1
                if depth == 0 { return index }
            default: break
            }
        }
        return nil
    }
}
