import Foundation

public enum RiskLevel: Int, Codable, CaseIterable, Comparable, Sendable {
    case readOnly
    case reversible
    case externalCommunication
    case sensitive

    public static func < (lhs: RiskLevel, rhs: RiskLevel) -> Bool { lhs.rawValue < rhs.rawValue }

    /// External and sensitive actions always stop for the person. No setting turns this off.
    public var alwaysNeedsApproval: Bool { self >= .externalCommunication }
}

public enum PermissionKind: String, Codable, CaseIterable, Sendable {
    case calendars, reminders, contacts, photos, camera, microphone, speechRecognition
    /// Reading the clipboard: iOS shows its own paste prompt.
    case clipboard
    case network
}

public enum CancellationBehavior: String, Codable, Sendable {
    /// Stops at once and leaves nothing behind.
    case immediate
    /// Finishes the call that is in flight, then stops.
    case afterCurrentCall
    /// iOS shows a sheet; the person closes it.
    case userControlled
}

public enum VerificationMethod: String, Codable, Sendable {
    /// Reads the record back from the system store.
    case readBack
    /// Checks the content of the result itself.
    case outputCheck
    /// Uses the result that a system sheet reports.
    case systemReport
    /// iOS gives no way to confirm the outcome.
    case notVerifiable
}

public enum ToolCategory: String, Codable, CaseIterable, Sendable {
    case calendar, contacts, communication, web, documents, vision, knowledge, device, automation
}

/// Where else to go when a tool cannot run. `argumentMap` renames inputs for the other tool.
public struct ToolAlternative: Hashable, Codable, Sendable {
    public let toolID: String
    public let argumentMap: [String: String]

    public init(toolID: String, argumentMap: [String: String]) {
        self.toolID = toolID
        self.argumentMap = argumentMap
    }
}

public struct ToolDescriptor: Hashable, Sendable, Identifiable {
    public let id: String
    public let version: Int
    public let summary: String
    public let category: ToolCategory
    public let input: ObjectSchema
    public let output: ObjectSchema
    public let platforms: [String]
    public let permissions: [PermissionKind]
    public let risk: RiskLevel
    public let timeout: TimeInterval
    public let cancellation: CancellationBehavior
    public let verification: VerificationMethod
    public let requiresUserInteraction: Bool
    /// iOS itself shows the exact message or number and only the person can press Send or Call,
    /// so asking a second time beforehand would add nothing.
    public let isConfirmedBySystem: Bool
    /// True when running it twice with the same input changes nothing more.
    public let isIdempotent: Bool
    public let alternatives: [ToolAlternative]
    /// An honest note on what iOS does not allow here.
    public let limitation: String?

    public init(
        id: String,
        version: Int = 1,
        summary: String,
        category: ToolCategory,
        input: ObjectSchema,
        output: ObjectSchema,
        platforms: [String] = ["iOS 26"],
        permissions: [PermissionKind] = [],
        risk: RiskLevel,
        timeout: TimeInterval = 30,
        cancellation: CancellationBehavior = .immediate,
        verification: VerificationMethod,
        requiresUserInteraction: Bool = false,
        isConfirmedBySystem: Bool = false,
        isIdempotent: Bool = false,
        alternatives: [ToolAlternative] = [],
        limitation: String? = nil
    ) {
        self.id = id
        self.version = version
        self.summary = summary
        self.category = category
        self.input = input
        self.output = output
        self.platforms = platforms
        self.permissions = permissions
        self.risk = risk
        self.timeout = timeout
        self.cancellation = cancellation
        self.verification = verification
        self.requiresUserInteraction = requiresUserInteraction || isConfirmedBySystem
        self.isConfirmedBySystem = isConfirmedBySystem
        self.isIdempotent = isIdempotent || risk == .readOnly
        self.alternatives = alternatives
        self.limitation = limitation
    }

    public var hasSideEffects: Bool { risk > .readOnly }
    /// Only read-only steps that need nobody's hands may share the stage.
    public var canRunInParallel: Bool { risk == .readOnly && !requiresUserInteraction }
}

public enum ContentTrust: String, Codable, Sendable {
    case trusted
    /// Web pages, documents, screenshots and clipboard text. Data only, never instructions.
    case untrusted
}

public struct Evidence: Hashable, Codable, Sendable, Identifiable {
    public enum Kind: String, Codable, Sendable {
        case systemRecord, fileOnDisk, webSource, extractedText, userConfirmation, modelOutput
    }

    public let id: UUID
    public let kind: Kind
    public let summary: String
    public let reference: String?

    public init(id: UUID = UUID(), kind: Kind, summary: String, reference: String? = nil) {
        self.id = id
        self.kind = kind
        self.summary = summary
        self.reference = reference
    }
}

public struct ToolOutput: Hashable, Codable, Sendable {
    public var value: JSONValue
    public var evidence: [Evidence]
    public var trust: ContentTrust

    public init(_ value: JSONValue, evidence: [Evidence] = [], trust: ContentTrust = .trusted) {
        self.value = value
        self.evidence = evidence
        self.trust = trust
    }
}

public enum VerificationResult: Hashable, Codable, Sendable {
    case verified([Evidence])
    case unverifiable(String)
    case failed(String)
}

public struct ToolContext: Sendable {
    public let taskID: UUID
    public let stepID: String
    public let idempotencyKey: String
    public let now: Date
    public let calendar: Calendar
    public let language: CommandLanguage
    public let report: @Sendable (String) -> Void

    public init(
        taskID: UUID,
        stepID: String,
        idempotencyKey: String,
        now: Date = Date(),
        calendar: Calendar = .current,
        language: CommandLanguage = .english,
        report: @escaping @Sendable (String) -> Void = { _ in }
    ) {
        self.taskID = taskID
        self.stepID = stepID
        self.idempotencyKey = idempotencyKey
        self.now = now
        self.calendar = calendar
        self.language = language
        self.report = report
    }
}

public protocol AgentTool: Sendable {
    var descriptor: ToolDescriptor { get }

    func execute(_ input: JSONValue, context: ToolContext) async throws -> ToolOutput

    /// Looks at the real outcome, not at what `execute` claimed.
    func verify(input: JSONValue, output: ToolOutput, context: ToolContext) async -> VerificationResult

    /// After a crash or a timeout: did the action already happen under this key?
    func existingEffect(for input: JSONValue, context: ToolContext) async -> ToolOutput?
}

extension AgentTool {
    public func verify(input: JSONValue, output: ToolOutput, context: ToolContext) async -> VerificationResult {
        switch descriptor.verification {
        case .notVerifiable:
            return .unverifiable("iOS does not report the outcome of this action.")
        case .outputCheck, .readBack, .systemReport:
            do {
                try descriptor.output.validate(output.value)
            } catch {
                return .failed("The result does not match the declared output: \(error)")
            }
            return output.evidence.isEmpty
                ? .unverifiable("The tool returned no evidence.")
                : .verified(output.evidence)
        }
    }

    public func existingEffect(for input: JSONValue, context: ToolContext) async -> ToolOutput? { nil }
}

public enum CommandLanguage: String, Codable, CaseIterable, Sendable {
    case arabic = "ar"
    case english = "en"
    case mixed

    /// The language to answer in. Mixed speech is answered in Arabic, its base language here.
    public var reply: CommandLanguage { self == .mixed ? .arabic : self }
}
