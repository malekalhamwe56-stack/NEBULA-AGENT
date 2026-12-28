import Foundation

// The seams between modules. Every one of them has a fake in TestSupport.

public protocol ToolProviding: Sendable {
    func tool(_ id: String) async -> (any AgentTool)?
    func descriptors() async -> [ToolDescriptor]
}

public enum PermissionStatus: String, Codable, Sendable {
    case notDetermined, granted, limited, denied, restricted
    /// iOS asks at the moment of use, so there is nothing to grant up front.
    case askedByIOS

    public var allowsUse: Bool { self == .granted || self == .limited || self == .askedByIOS }
}

public protocol PermissionChecking: Sendable {
    func status(of permission: PermissionKind) async -> PermissionStatus
    /// Shows the system prompt if it has never been shown. Returns the resulting status.
    func request(_ permission: PermissionKind) async -> PermissionStatus
}

public struct ApprovalRequest: Hashable, Sendable, Identifiable {
    public let id: UUID
    public let taskID: UUID
    public let stepID: String
    public let tool: ToolDescriptor
    /// The exact values that will be used. What the person sees is what runs.
    public let arguments: JSONValue
    /// The values include text taken from a web page, document or screenshot.
    public let containsUntrustedContent: Bool

    public init(
        id: UUID = UUID(), taskID: UUID, stepID: String, tool: ToolDescriptor, arguments: JSONValue,
        containsUntrustedContent: Bool
    ) {
        self.id = id
        self.taskID = taskID
        self.stepID = stepID
        self.tool = tool
        self.arguments = arguments
        self.containsUntrustedContent = containsUntrustedContent
    }
}

public protocol ApprovalRequesting: Sendable {
    func requestApproval(_ request: ApprovalRequest) async -> Bool
}

public protocol CheckpointStoring: Sendable {
    func save(_ record: AgentTaskRecord) async throws
    func load(_ id: UUID) async throws -> AgentTaskRecord?
    func all() async throws -> [AgentTaskRecord]
    func delete(_ id: UUID) async throws
}

public enum LedgerEntry: Hashable, Codable, Sendable {
    case started(Date)
    case committed(ToolOutput)
}

public protocol IdempotencyLedger: Sendable {
    func entry(for key: String) async throws -> LedgerEntry?
    func markStarted(_ key: String, at date: Date) async throws
    func commit(_ key: String, output: ToolOutput) async throws
    /// Only for failures that are known to have had no effect.
    func clear(_ key: String) async throws
}

public struct ChatTurn: Hashable, Codable, Sendable {
    public enum Role: String, Codable, Sendable { case system, user, assistant }
    public let role: Role
    public let text: String

    public init(_ role: Role, _ text: String) {
        self.role = role
        self.text = text
    }
}

public enum ReasoningNeed: Int, Codable, Comparable, Sendable {
    case light, standard, deep
    public static func < (lhs: ReasoningNeed, rhs: ReasoningNeed) -> Bool { lhs.rawValue < rhs.rawValue }
}

public struct TextRequest: Sendable {
    public var turns: [ChatTurn]
    public var need: ReasoningNeed
    public var language: CommandLanguage
    public var maxTokens: Int
    public var temperature: Double
    public var imageURL: URL?
    /// Turns with the same id share a prompt cache where the backend supports it.
    public var conversationID: UUID?

    public init(
        turns: [ChatTurn], need: ReasoningNeed = .standard, language: CommandLanguage = .english,
        maxTokens: Int = 800, temperature: Double = 0.4, imageURL: URL? = nil, conversationID: UUID? = nil
    ) {
        self.turns = turns
        self.need = need
        self.language = language
        self.maxTokens = maxTokens
        self.temperature = temperature
        self.imageURL = imageURL
        self.conversationID = conversationID
    }
}

public enum TextEvent: Sendable, Hashable {
    case text(String)
    case finished(tokens: Int)
}

public protocol TextGenerating: Sendable {
    /// Which model would answer this, or nil when none is installed that can.
    func canGenerate(_ request: TextRequest) async -> Bool
    func generate(_ request: TextRequest) async throws -> AsyncThrowingStream<TextEvent, any Error>
}

extension TextGenerating {
    public func complete(_ request: TextRequest) async throws -> (text: String, tokens: Int) {
        var text = ""
        var tokens = 0
        for try await event in try await generate(request) {
            try Task.checkCancellation()
            switch event {
            case .text(let chunk): text += chunk
            case .finished(let count): tokens = count
            }
        }
        try Task.checkCancellation()
        return (text, tokens)
    }
}
