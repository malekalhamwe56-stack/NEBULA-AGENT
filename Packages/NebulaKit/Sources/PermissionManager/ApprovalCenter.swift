import AgentCore
import Foundation
import Observation

/// Holds a task until the person has seen the exact action and answered.
@MainActor
@Observable
public final class ApprovalCenter: ApprovalRequesting {
    public private(set) var pending: [ApprovalRequest] = []
    @ObservationIgnored private var continuations: [UUID: CheckedContinuation<Bool, Never>] = [:]

    public nonisolated init() {}

    public nonisolated func requestApproval(_ request: ApprovalRequest) async -> Bool {
        await withTaskCancellationHandler {
            await wait(for: request)
        } onCancel: {
            Task { @MainActor in self.answer(request.id, approved: false) }
        }
    }

    private func wait(for request: ApprovalRequest) async -> Bool {
        guard !Task.isCancelled else { return false }
        return await withCheckedContinuation { continuation in
            continuations[request.id] = continuation
            pending.append(request)
        }
    }

    public func answer(_ id: UUID, approved: Bool) {
        pending.removeAll { $0.id == id }
        continuations.removeValue(forKey: id)?.resume(returning: approved)
    }

    /// The stop button, or a correction that makes the open question out of date.
    public func denyAll(for taskID: UUID? = nil) {
        for request in pending where taskID == nil || request.taskID == taskID { answer(request.id, approved: false) }
    }
}
