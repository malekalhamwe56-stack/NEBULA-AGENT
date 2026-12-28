import Foundation

public enum FailureClass: String, Codable, CaseIterable, Sendable {
    case permissionDenied
    case approvalDenied
    case timeout
    case network
    case invalidInput
    case unsupported
    case notFound
    case resourceExhausted
    case verificationFailed
    /// A side effect may or may not have happened. Never retried blindly.
    case uncertainOutcome
    case cancelled
    case loopDetected
    case budgetExceeded
    case unknown
}

public struct AgentFailure: Error, Hashable, Codable, Sendable, CustomStringConvertible {
    public let kind: FailureClass
    public let message: String

    public init(_ kind: FailureClass, _ message: String) {
        self.kind = kind
        self.message = message
    }

    public var description: String { "\(kind.rawValue): \(message)" }

    public static func classify(_ error: any Error) -> AgentFailure {
        switch error {
        case let failure as AgentFailure:
            return failure
        case let violation as SchemaViolation:
            return AgentFailure(.invalidInput, violation.description)
        case is CancellationError:
            return AgentFailure(.cancelled, "Cancelled")
        case let error as URLError:
            switch error.code {
            case .cancelled: return AgentFailure(.cancelled, "Cancelled")
            case .timedOut: return AgentFailure(.timeout, "The server took too long to answer.")
            case .unsupportedURL, .badURL: return AgentFailure(.invalidInput, "The address is not valid.")
            case .fileDoesNotExist: return AgentFailure(.notFound, "The file does not exist.")
            default: return AgentFailure(.network, error.localizedDescription)
            }
        default:
            return AgentFailure(.unknown, String(describing: error))
        }
    }
}

/// Runs `operation` against a deadline. The loser is cancelled, so operations must honour
/// cancellation; one that does not will hold the caller until it returns.
public func withDeadline<T: Sendable>(
    _ seconds: TimeInterval,
    operation: @escaping @Sendable () async throws -> T
) async throws -> T {
    try await withThrowingTaskGroup(of: T.self) { group in
        group.addTask { try await operation() }
        group.addTask {
            try await Task.sleep(nanoseconds: UInt64(max(0, seconds) * 1_000_000_000))
            throw AgentFailure(.timeout, "No answer after \(Int(seconds.rounded(.up))) s")
        }
        defer { group.cancelAll() }
        guard let first = try await group.next() else {
            throw AgentFailure(.unknown, "The operation ended without a result")
        }
        return first
    }
}
