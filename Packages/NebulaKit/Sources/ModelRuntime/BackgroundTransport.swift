#if canImport(Darwin)
import AgentCore
import Foundation

/// Downloads through a background URLSession, so a model keeps arriving while the phone is locked.
/// Partial data survives a pause, a lost connection and a relaunch.
public final class BackgroundTransport: NSObject, DownloadTransport, URLSessionDownloadDelegate, @unchecked Sendable {
    // Unchecked: `waiting` and `completion` are only touched while holding `lock`; `session` is set once in init.

    private struct Waiter {
        let continuation: CheckedContinuation<Void, any Error>
        let progress: @Sendable (Int64) -> Void
    }

    private let lock = NSLock()
    private var waiting: [String: Waiter] = [:]
    private var completion: (@Sendable () -> Void)?
    private var session: URLSession!  // Needs `self` as its delegate, so it can only be set after super.init.

    public init(identifier: String = "app.nebula.agent.models") {
        super.init()
        let configuration = URLSessionConfiguration.background(withIdentifier: identifier)
        configuration.isDiscretionary = false
        configuration.sessionSendsLaunchEvents = true
        configuration.allowsExpensiveNetworkAccess = true
        configuration.allowsConstrainedNetworkAccess = false
        session = URLSession(configuration: configuration, delegate: self, delegateQueue: nil)
    }

    /// iOS hands this over when it wakes the app for finished downloads.
    public func setBackgroundCompletion(_ handler: @escaping @Sendable () -> Void) {
        lock.withLock { completion = handler }
    }

    public func download(_ request: URLRequest, to destination: URL, progress: @escaping @Sendable (Int64) -> Void) async throws {
        let running = await session.allTasks.compactMap { $0 as? URLSessionDownloadTask }.first { $0.taskDescription == destination.path }
        let resume = Self.resumeFile(destination)
        let task: URLSessionDownloadTask
        if let running {
            task = running
        } else if let data = try? Data(contentsOf: resume) {
            task = session.downloadTask(withResumeData: data)
            try? FileManager.default.removeItem(at: resume)
        } else {
            task = session.downloadTask(with: request)
        }
        task.taskDescription = destination.path
        try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { continuation in
                lock.withLock { waiting[destination.path] = Waiter(continuation: continuation, progress: progress) }
                task.resume()
                if Task.isCancelled { Self.suspendDownload(task, resume: resume) }
            }
        } onCancel: {
            Self.suspendDownload(task, resume: resume)
        }
    }

    public func discardPartial(for destination: URL) async {
        for task in await session.allTasks where task.taskDescription == destination.path { task.cancel() }
        try? FileManager.default.removeItem(at: Self.resumeFile(destination))
    }

    private static func suspendDownload(_ task: URLSessionDownloadTask, resume: URL) {
        task.cancel { data in
            if let data { try? data.write(to: resume, options: .atomic) }
        }
    }

    private static func resumeFile(_ destination: URL) -> URL { destination.appendingPathExtension("resume") }

    private func finish(_ path: String, _ result: Result<Void, any Error>) {
        let waiter = lock.withLock { waiting.removeValue(forKey: path) }
        waiter?.continuation.resume(with: result)
    }

    public func urlSession(_ session: URLSession, downloadTask: URLSessionDownloadTask, didFinishDownloadingTo location: URL) {
        guard let path = downloadTask.taskDescription else { return }
        do {
            if let response = downloadTask.response { try HubClient.check(response) }
            // iOS deletes `location` as soon as this method returns.
            let destination = URL(fileURLWithPath: path)
            try? FileManager.default.removeItem(at: destination)
            try FileManager.default.createDirectory(at: destination.deletingLastPathComponent(), withIntermediateDirectories: true)
            try FileManager.default.moveItem(at: location, to: destination)
            finish(path, .success(()))
        } catch {
            finish(path, .failure(error))
        }
    }

    public func urlSession(
        _ session: URLSession, downloadTask: URLSessionDownloadTask, didWriteData bytesWritten: Int64, totalBytesWritten: Int64,
        totalBytesExpectedToWrite: Int64
    ) {
        guard let path = downloadTask.taskDescription else { return }
        lock.withLock { waiting[path] }?.progress(totalBytesWritten)
    }

    public func urlSession(_ session: URLSession, task: URLSessionTask, didCompleteWithError error: (any Error)?) {
        guard let error, let path = task.taskDescription else { return }
        if let data = (error as? URLError)?.downloadTaskResumeData {
            try? data.write(to: Self.resumeFile(URL(fileURLWithPath: path)), options: .atomic)
        }
        finish(path, .failure(error))
    }

    public func urlSessionDidFinishEvents(forBackgroundURLSession session: URLSession) {
        let handler = lock.withLock {
            defer { completion = nil }
            return completion
        }
        if let handler { DispatchQueue.main.async(execute: handler) }
    }
}
#endif
