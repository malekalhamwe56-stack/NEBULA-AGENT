import AgentCore
import Foundation

/// Runs a Shortcut that the person made, through Apple's documented x-callback address, and waits for
/// the Shortcuts app to report back. The person sees the switch; nothing runs behind their back.
@MainActor
public final class ShortcutBridge {
    public enum Outcome: Hashable, Sendable {
        case finished(String?)
        case cancelled
        case failed(String)
    }

    public nonisolated static let scheme = "nebula"
    private var waiting: [String: CheckedContinuation<Outcome, Never>] = [:]
    /// Answers that arrived before anyone waited for them.
    private var early: [String: Outcome] = [:]
    private var active: Set<String> = []
    private let open: @MainActor (URL) async -> Bool

    public init(open: @escaping @MainActor (URL) async -> Bool) {
        self.open = open
    }

    public nonisolated static func url(name: String, input: String?, token: String) -> URL? {
        var components = URLComponents()
        components.scheme = "shortcuts"
        components.host = "x-callback-url"
        components.path = "/run-shortcut"
        var items = [URLQueryItem(name: "name", value: name)]
        if let input {
            items.append(URLQueryItem(name: "input", value: "text"))
            items.append(URLQueryItem(name: "text", value: input))
        }
        for result in ["success", "cancel", "error"] {
            items.append(URLQueryItem(name: "x-\(result)", value: "\(scheme)://shortcut/\(result)?token=\(token)"))
        }
        components.queryItems = items
        // URLComponents leaves "+" alone, but Shortcuts reads it as a space.
        components.percentEncodedQuery = components.percentEncodedQuery?.replacingOccurrences(of: "+", with: "%2B")
        return components.url
    }

    public func run(name: String, input: String?) async throws -> Outcome {
        let token = UUID().uuidString
        guard let url = Self.url(name: name, input: input, token: token) else { throw AgentFailure(.invalidInput, "The shortcut name is not valid") }
        active.insert(token)
        defer { active.remove(token) }
        return try await withTaskCancellationHandler {
            async let outcome = wait(for: token)
            guard await open(url) else {
                finish(token, .failed("unavailable"))
                _ = await outcome
                throw AgentFailure(.unsupported, "The Shortcuts app is not installed")
            }
            return await outcome
        } onCancel: {
            Task { @MainActor in self.finish(token, .cancelled) }
        }
    }

    /// Returns true when the address was an answer from Shortcuts. An unknown token is ignored, so
    /// another app cannot fake a result.
    public func handle(_ url: URL) -> Bool {
        guard url.scheme == Self.scheme, url.host() == "shortcut" else { return false }
        let items = URLComponents(url: url, resolvingAgainstBaseURL: false)?.queryItems ?? []
        guard let token = items.first(where: { $0.name == "token" })?.value else { return true }
        switch url.lastPathComponent {
        case "success": finish(token, .finished(items.first { $0.name == "result" }?.value))
        case "cancel": finish(token, .cancelled)
        default: finish(token, .failed(items.first { $0.name == "errorMessage" }?.value ?? "error"))
        }
        return true
    }

    private func wait(for token: String) async -> Outcome {
        if let outcome = early.removeValue(forKey: token) { return outcome }
        return await withCheckedContinuation { waiting[token] = $0 }
    }

    private func finish(_ token: String, _ outcome: Outcome) {
        guard active.contains(token) else { return }
        if let continuation = waiting.removeValue(forKey: token) { continuation.resume(returning: outcome) } else { early[token] = outcome }
    }
}
