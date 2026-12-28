import AgentCore
import Foundation
import ModelRuntime

#if canImport(FoundationNetworking)
import FoundationNetworking
#endif

// Used by tests only. The app target never links this module.

public final class Recorder<Value: Sendable>: @unchecked Sendable {
    // Unchecked: `items` is only touched while holding `lock`.
    private let lock = NSLock()
    private var items: [Value] = []

    public init() {}
    public func add(_ value: Value) { lock.withLock { items.append(value) } }
    public var all: [Value] { lock.withLock { items } }
    public var count: Int { all.count }
}

/// A tool whose behaviour a test writes in a closure.
public struct FakeTool: AgentTool {
    public let descriptor: ToolDescriptor
    public let calls = Recorder<JSONValue>()
    private let run: @Sendable (JSONValue, Int, ToolContext) async throws -> ToolOutput
    private let check: (@Sendable (ToolOutput) async -> VerificationResult)?
    private let existing: (@Sendable (JSONValue) async -> ToolOutput?)?

    public init(
        _ descriptor: ToolDescriptor, existing: (@Sendable (JSONValue) async -> ToolOutput?)? = nil,
        verify: (@Sendable (ToolOutput) async -> VerificationResult)? = nil,
        run: @escaping @Sendable (JSONValue, Int, ToolContext) async throws -> ToolOutput
    ) {
        self.descriptor = descriptor
        self.existing = existing
        self.check = verify
        self.run = run
    }

    public func execute(_ input: JSONValue, context: ToolContext) async throws -> ToolOutput {
        calls.add(input)
        return try await run(input, calls.count, context)
    }

    public func verify(input: JSONValue, output: ToolOutput, context: ToolContext) async -> VerificationResult {
        if let check { return await check(output) }
        return output.evidence.isEmpty ? .unverifiable("no evidence") : .verified(output.evidence)
    }

    public func existingEffect(for input: JSONValue, context: ToolContext) async -> ToolOutput? { await existing?(input) }
}

extension ToolDescriptor {
    public static func fake(
        _ id: String, input: [SchemaField] = [], output: [SchemaField] = [], risk: RiskLevel = .readOnly, permissions: [PermissionKind] = [],
        timeout: TimeInterval = 5, isIdempotent: Bool = false, verification: VerificationMethod = .outputCheck,
        category: ToolCategory = .device, isConfirmedBySystem: Bool = false, alternatives: [ToolAlternative] = []
    ) -> ToolDescriptor {
        ToolDescriptor(
            id: id, summary: "Test tool \(id).", category: category, input: ObjectSchema(input), output: ObjectSchema(output),
            permissions: permissions, risk: risk, timeout: timeout, verification: verification,
            isConfirmedBySystem: isConfirmedBySystem, isIdempotent: isIdempotent, alternatives: alternatives)
    }
}

public struct FakeTools: ToolProviding {
    private let tools: [String: any AgentTool]
    public init(_ tools: [any AgentTool]) {
        self.tools = Dictionary(tools.map { ($0.descriptor.id, $0) }, uniquingKeysWith: { first, _ in first })
    }
    public func tool(_ id: String) async -> (any AgentTool)? { tools[id] }
    public func descriptors() async -> [ToolDescriptor] { tools.values.map(\.descriptor).sorted { $0.id < $1.id } }
}

public actor FakePermissions: PermissionChecking {
    private var statuses: [PermissionKind: PermissionStatus]
    private let answer: PermissionStatus
    public private(set) var requests: [PermissionKind] = []

    public init(_ statuses: [PermissionKind: PermissionStatus] = [:], answer: PermissionStatus = .granted) {
        self.statuses = statuses
        self.answer = answer
    }

    public func status(of permission: PermissionKind) -> PermissionStatus { statuses[permission] ?? .granted }

    public func request(_ permission: PermissionKind) -> PermissionStatus {
        requests.append(permission)
        statuses[permission] = answer
        return answer
    }
}

public struct FakeApprovals: ApprovalRequesting {
    public let requests = Recorder<ApprovalRequest>()
    private let answer: @Sendable (ApprovalRequest) async -> Bool
    public init(_ answer: @escaping @Sendable (ApprovalRequest) async -> Bool = { _ in true }) { self.answer = answer }
    public func requestApproval(_ request: ApprovalRequest) async -> Bool {
        requests.add(request)
        return await answer(request)
    }
}

/// Answers prompts from a script, one entry per call. The last entry repeats.
public struct ScriptedGenerator: TextGenerating {
    public let requests = Recorder<TextRequest>()
    private let answers: [String]
    private let isAvailable: Bool

    public init(_ answers: [String], isAvailable: Bool = true) {
        self.answers = answers
        self.isAvailable = isAvailable
    }

    public func canGenerate(_ request: TextRequest) async -> Bool { isAvailable }

    public func generate(_ request: TextRequest) async throws -> AsyncThrowingStream<TextEvent, any Error> {
        requests.add(request)
        let text = answers[min(requests.count, answers.count) - 1]
        return AsyncThrowingStream { continuation in
            for piece in text.split(separator: " ", omittingEmptySubsequences: false) { continuation.yield(.text(piece + " ")) }
            continuation.yield(.finished(tokens: text.count / 4))
            continuation.finish()
        }
    }
}

public struct FixedResources: ResourceMonitoring {
    private let value: ResourceSnapshot
    public init(_ value: ResourceSnapshot = ResourceSnapshot(availableMemory: 5_500_000_000)) { self.value = value }
    public func snapshot() async -> ResourceSnapshot { value }
}

public struct MockBackend: InferenceBackend {
    public let id: BackendID
    public let events: Recorder<String>
    private let answer: String
    private let tokenDelay: UInt64

    public init(id: BackendID = .mlx, answer: String = "one two three", tokenDelay: UInt64 = 0, events: Recorder<String> = Recorder()) {
        self.id = id
        self.answer = answer
        self.tokenDelay = tokenDelay
        self.events = events
    }

    public func availability() async -> BackendAvailability { .available }

    public func load(_ model: ModelDescriptor, directory: URL?) async throws -> any LoadedModel {
        events.add("load \(model.id)")
        return Model(id: model.id, answer: answer, tokenDelay: tokenDelay, events: events)
    }

    private struct Model: LoadedModel {
        let id: String
        let answer: String
        let tokenDelay: UInt64
        let events: Recorder<String>

        func generate(_ request: GenerationRequest) async throws -> AsyncThrowingStream<GenerationEvent, any Error> {
            events.add("generate \(id)")
            let words = answer.split(separator: " ")
            return AsyncThrowingStream { continuation in
                let task = Task {
                    do {
                        for word in words {
                            if tokenDelay > 0 { try await Task.sleep(nanoseconds: tokenDelay) }
                            try Task.checkCancellation()
                            continuation.yield(.text("\(word) "))
                        }
                        continuation.yield(.finished(promptTokens: 10, generatedTokens: words.count, tokensPerSecond: 50, peakMemory: nil))
                        continuation.finish()
                    } catch {
                        events.add("stopped \(id)")
                        continuation.finish(throwing: error)
                    }
                }
                continuation.onTermination = { _ in task.cancel() }
            }
        }

        func unload() async { events.add("unload \(id)") }
    }
}

public struct FakeHub: HubListing {
    private let files: [HubFile]
    public init(_ files: [HubFile]) { self.files = files }
    public func snapshot(of repository: String) async throws -> HubSnapshot { HubSnapshot(repository: repository, revision: "abc", files: files) }
    public func request(for file: HubFile, in snapshot: HubSnapshot) async throws -> URLRequest {
        guard let url = URL(string: "https://example.invalid/\(file.path)") else { throw URLError(.badURL) }
        return URLRequest(url: url)
    }
}

/// Writes prepared bytes to disk, or fails, or waits until it is cancelled.
public struct FakeTransport: DownloadTransport {
    public enum Behaviour: Sendable { case deliver(Data), fail(URLError.Code), hang }
    public let requested = Recorder<String>()
    private let behaviour: @Sendable (String, Int) -> Behaviour

    public init(_ behaviour: @escaping @Sendable (_ file: String, _ call: Int) -> Behaviour) { self.behaviour = behaviour }

    public func download(_ request: URLRequest, to destination: URL, progress: @escaping @Sendable (Int64) -> Void) async throws {
        let name = destination.lastPathComponent
        requested.add(name)
        switch behaviour(name, requested.all.filter { $0 == name }.count) {
        case .deliver(let data):
            progress(Int64(data.count))
            try data.write(to: destination)
        case .fail(let code): throw URLError(code)
        case .hang: try await Task.sleep(nanoseconds: 60_000_000_000)
        }
    }

    public func discardPartial(for destination: URL) async {}
}

public struct FakeIntegrity: IntegrityChecking {
    private let rejected: Set<String>
    public init(rejecting rejected: Set<String> = []) { self.rejected = rejected }
    public func matches(_ file: URL, _ expected: HubFile) async throws -> Bool { !rejected.contains(expected.path) }
}
