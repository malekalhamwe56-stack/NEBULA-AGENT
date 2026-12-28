import AgentCore
import Foundation

#if canImport(FoundationNetworking)
import FoundationNetworking
#endif

public protocol DownloadTransport: Sendable {
    /// Downloads into `destination`. When cancelled, whatever has arrived is kept for the next attempt.
    func download(_ request: URLRequest, to destination: URL, progress: @escaping @Sendable (Int64) -> Void) async throws
    func discardPartial(for destination: URL) async
}

public struct ModelDownload: Hashable, Codable, Sendable, Identifiable {
    public enum Phase: Hashable, Codable, Sendable {
        case preparing, downloading, paused, verifying, installed
        case failed(AgentFailure)
    }

    public let model: ModelDescriptor
    public var phase: Phase
    public var receivedBytes: Int64
    public var totalBytes: Int64
    public var snapshot: HubSnapshot?

    public var id: String { model.id }
    public var fraction: Double { totalBytes > 0 ? min(1, Double(receivedBytes) / Double(totalBytes)) : 0 }
    public var isActive: Bool { [.preparing, .downloading, .verifying].contains(phase) }
}

/// Installed models and running downloads. Files live in Application Support, outside iCloud backup.
public actor ModelLibrary {
    private let root: URL
    private let hub: any HubListing
    private let transport: any DownloadTransport
    private let integrity: any IntegrityChecking
    private let freeSpace: @Sendable (URL) -> Int64?
    private var downloads: [String: ModelDownload] = [:]
    private var jobs: [String: Task<Void, Never>] = [:]
    private var installed: [String: ModelDescriptor] = [:]
    private var observers: [UUID: AsyncStream<[ModelDownload]>.Continuation] = [:]

    public init(
        root: URL, hub: any HubListing, transport: any DownloadTransport, integrity: any IntegrityChecking,
        freeSpace: @escaping @Sendable (URL) -> Int64? = ModelLibrary.volumeSpace
    ) {
        self.root = root
        self.hub = hub
        self.transport = transport
        self.integrity = integrity
        self.freeSpace = freeSpace
    }

    // MARK: Reading

    /// Finds installed models and unfinished downloads from earlier launches.
    public func restore() {
        try? FileManager.default.createDirectory(at: stagingRoot, withIntermediateDirectories: true)
        var folder = root
        var values = URLResourceValues()
        values.isExcludedFromBackup = true
        try? folder.setResourceValues(values)
        for directory in children(of: root) {
            if let model = read(ModelDescriptor.self, directory.appending(path: Self.descriptorFile)) { installed[model.id] = model }
        }
        for directory in children(of: stagingRoot) {
            guard var download = read(ModelDownload.self, directory.appending(path: Self.downloadFile)) else { continue }
            if download.isActive { download.phase = .paused }
            download.receivedBytes = finishedBytes(of: download)
            downloads[download.id] = download
        }
        publish()
    }

    public func installedModels() -> [ModelDescriptor] { installed.values.sorted { $0.downloadBytes < $1.downloadBytes } }

    public func directory(for id: String) -> URL? { installed[id].map { root.appending(path: $0.folderName) } }

    public func currentDownloads() -> [ModelDownload] { downloads.values.sorted { $0.model.name < $1.model.name } }

    public func updates() -> AsyncStream<[ModelDownload]> {
        let id = UUID()
        return AsyncStream(bufferingPolicy: .bufferingNewest(1)) { continuation in
            observers[id] = continuation
            continuation.yield(currentDownloads())
            continuation.onTermination = { _ in Task { await self.removeObserver(id) } }
        }
    }

    public func usedBytes() -> Int64 {
        (children(of: root) + children(of: stagingRoot)).filter { $0 != stagingRoot }.reduce(0) { total, directory in
            total + children(of: directory).reduce(0) { $0 + Self.size(of: $1) }
        }
    }

    // MARK: Downloading

    public func download(_ model: ModelDescriptor) {
        guard installed[model.id] == nil, jobs[model.id] == nil, !model.isSystemModel else { return }
        var download = downloads[model.id] ?? ModelDownload(model: model, phase: .preparing, receivedBytes: 0, totalBytes: model.downloadBytes)
        download.phase = .preparing
        set(download)
        jobs[model.id] = Task { await self.run(model.id) }
    }

    public func pause(_ id: String) {
        guard var download = downloads[id], download.isActive else { return }
        jobs.removeValue(forKey: id)?.cancel()
        download.phase = .paused
        set(download)
    }

    /// Stops and removes everything that was fetched.
    public func cancel(_ id: String) async {
        guard let download = downloads[id] else { return }
        let job = jobs.removeValue(forKey: id)
        job?.cancel()
        await job?.value
        for file in download.snapshot?.files ?? [] { await transport.discardPartial(for: staging(download.model).appending(path: file.path)) }
        try? FileManager.default.removeItem(at: staging(download.model))
        downloads[id] = nil
        publish()
    }

    public func delete(_ id: String) throws {
        guard let model = installed.removeValue(forKey: id) else { return }
        try FileManager.default.removeItem(at: root.appending(path: model.folderName))
        publish()
    }

    private func run(_ id: String) async {
        do {
            try await fetch(id)
        } catch {
            guard !Task.isCancelled, var download = downloads[id] else { return }
            let failure = AgentFailure.classify(error)
            guard failure.kind != .cancelled else { return }
            download.phase = .failed(failure)
            set(download)
        }
        if !Task.isCancelled { jobs[id] = nil }
    }

    private func fetch(_ id: String) async throws {
        guard var download = downloads[id] else { return }
        let folder = staging(download.model)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let snapshot: HubSnapshot
        if let known = download.snapshot {
            snapshot = known
        } else {
            snapshot = try await hub.snapshot(of: id)
        }
        try Task.checkCancellation()
        download.snapshot = snapshot
        download.totalBytes = snapshot.totalBytes
        download.receivedBytes = finishedBytes(of: download)
        let needed = snapshot.totalBytes - download.receivedBytes + 500_000_000
        if let free = freeSpace(root), free < needed {
            throw AgentFailure(.resourceExhausted, "\(needed.formatted(.byteCount(style: .file))) of free space is needed")
        }
        download.phase = .downloading
        set(download)

        // The small files first: a model whose config cannot run is refused before gigabytes arrive.
        for file in snapshot.files.sorted(by: { $0.size < $1.size }) {
            try Task.checkCancellation()
            let destination = folder.appending(path: file.path)
            if Self.size(of: destination) == file.size { continue }
            let base = downloads[id]?.receivedBytes ?? 0
            let request = try await hub.request(for: file, in: snapshot)
            try await transport.download(request, to: destination) { received in
                Task { await self.progress(id, base + received) }
            }
            try Task.checkCancellation()
            guard Self.size(of: destination) == file.size else {
                try? FileManager.default.removeItem(at: destination)
                throw AgentFailure(.network, "\(file.path) arrived incomplete")
            }
            if file.path == "config.json" { try Self.requireSupported(ModelConfigFile(data: Data(contentsOf: destination))) }
            if var current = downloads[id] {
                current.receivedBytes = base + file.size
                set(current)
            }
        }

        guard var verifying = downloads[id] else { return }
        verifying.phase = .verifying
        verifying.receivedBytes = snapshot.totalBytes
        set(verifying)
        for file in snapshot.files {
            let url = folder.appending(path: file.path)
            guard try await integrity.matches(url, file) else {
                try? FileManager.default.removeItem(at: url)
                throw AgentFailure(.verificationFailed, "\(file.path) does not match its published checksum")
            }
        }
        try Task.checkCancellation()
        try install(verifying.model, from: folder, bytes: snapshot.totalBytes)
        downloads[id] = nil
        publish()
    }

    private func progress(_ id: String, _ received: Int64) {
        guard var download = downloads[id], download.phase == .downloading, received > download.receivedBytes else { return }
        download.receivedBytes = min(received, download.totalBytes)
        downloads[id] = download
        publish()
    }

    // MARK: Importing

    /// Copies a model folder that the person picked in Files, after checking that it holds only plain data.
    public func importModel(from folder: URL, name: String) throws -> ModelDescriptor {
        let files = children(of: folder)
        let config = try ModelConfigFile(data: Data(contentsOf: folder.appending(path: "config.json")))
        try Self.requireSupported(config)
        let weights = files.filter { $0.pathExtension == "safetensors" }
        guard !weights.isEmpty, weights.allSatisfy(WeightSafety.isSafetensors) else {
            throw AgentFailure(.unsupported, "The folder has no valid safetensors weights")
        }
        guard files.contains(where: { $0.lastPathComponent == "tokenizer.json" }) else {
            throw AgentFailure(.unsupported, "The folder has no tokenizer.json")
        }
        let allowed = files.filter { WeightSafety.isAllowed($0.lastPathComponent) }
        let bytes = allowed.reduce(0) { $0 + Self.size(of: $1) }
        let hasVision = config.hasVision && ModelCatalog.visionArchitectures.contains(config.architecture)
        let model = ModelDescriptor(
            id: "local/\(name)", name: name, family: config.architecture, publisher: "—", architecture: config.architecture,
            tier: bytes < 1_200_000_000 ? .fast : bytes < 2_100_000_000 ? .balanced : .quality,
            capabilities: hasVision ? [.text, .vision, .toolPlanning] : [.text, .toolPlanning], speaksArabic: true, license: "—",
            quantization: config.quantizationBits.map { "\($0)-bit" } ?? "—", downloadBytes: bytes,
            cacheBytesPerToken: config.cacheBytesPerToken ?? 150_000, maxContext: config.maxContext ?? 4096)
        guard installed[model.id] == nil else { throw AgentFailure(.invalidInput, "A model with this name is already installed") }
        let temporary = staging(model)
        try? FileManager.default.removeItem(at: temporary)
        try FileManager.default.createDirectory(at: temporary, withIntermediateDirectories: true)
        for file in allowed { try FileManager.default.copyItem(at: file, to: temporary.appending(path: file.lastPathComponent)) }
        try install(model, from: temporary, bytes: bytes)
        publish()
        return installed[model.id] ?? model
    }

    // MARK: Files

    private static let descriptorFile = "nebula-model.json"
    private static let downloadFile = "nebula-download.json"

    private var stagingRoot: URL { root.appending(path: ".staging") }
    private func staging(_ model: ModelDescriptor) -> URL { stagingRoot.appending(path: model.folderName) }

    private func install(_ model: ModelDescriptor, from folder: URL, bytes: Int64) throws {
        var model = model
        model.downloadBytes = bytes
        if let config = try? ModelConfigFile(data: Data(contentsOf: folder.appending(path: "config.json"))) {
            model.architecture = config.architecture
            model.cacheBytesPerToken = config.cacheBytesPerToken ?? model.cacheBytesPerToken
            model.maxContext = config.maxContext ?? model.maxContext
            if config.hasVision, ModelCatalog.visionArchitectures.contains(config.architecture) { model.capabilities.insert(.vision) }
            if let bits = config.quantizationBits { model.quantization = "\(bits)-bit" }
        }
        try? FileManager.default.removeItem(at: folder.appending(path: Self.downloadFile))
        try JSONEncoder().encode(model).write(to: folder.appending(path: Self.descriptorFile), options: .atomic)
        let destination = root.appending(path: model.folderName)
        try? FileManager.default.removeItem(at: destination)
        try FileManager.default.moveItem(at: folder, to: destination)
        installed[model.id] = model
    }

    private static func requireSupported(_ config: ModelConfigFile) throws {
        guard ModelCatalog.textArchitectures.union(ModelCatalog.visionArchitectures).contains(config.architecture) else {
            throw AgentFailure(.unsupported, "The architecture \(config.architecture) is not supported by the MLX runtime")
        }
    }

    private func finishedBytes(of download: ModelDownload) -> Int64 {
        let folder = staging(download.model)
        return (download.snapshot?.files ?? []).reduce(0) { $0 + (Self.size(of: folder.appending(path: $1.path)) == $1.size ? $1.size : 0) }
    }

    private func set(_ download: ModelDownload) {
        downloads[download.id] = download
        let folder = staging(download.model)
        try? FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        try? JSONEncoder().encode(download).write(to: folder.appending(path: Self.downloadFile), options: .atomic)
        publish()
    }

    private func publish() {
        let current = currentDownloads()
        for observer in observers.values { observer.yield(current) }
    }

    private func removeObserver(_ id: UUID) { observers[id] = nil }

    private func children(of directory: URL) -> [URL] {
        (try? FileManager.default.contentsOfDirectory(at: directory, includingPropertiesForKeys: nil)) ?? []
    }

    private func read<T: Decodable>(_ type: T.Type, _ url: URL) -> T? {
        (try? Data(contentsOf: url)).flatMap { try? JSONDecoder().decode(type, from: $0) }
    }

    private static func size(of url: URL) -> Int64 {
        ((try? FileManager.default.attributesOfItem(atPath: url.path))?[.size] as? NSNumber)?.int64Value ?? 0
    }

    public static let volumeSpace: @Sendable (URL) -> Int64? = { url in
        #if canImport(Darwin)
        return try? url.resourceValues(forKeys: [.volumeAvailableCapacityForImportantUsageKey]).volumeAvailableCapacityForImportantUsage
        #else
        return nil
        #endif
    }
}
