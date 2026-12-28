import AgentCore
import Foundation

#if canImport(FoundationNetworking)
import FoundationNetworking
#endif
#if canImport(CryptoKit)
import CryptoKit
#endif

public struct HubFile: Hashable, Codable, Sendable {
    public enum Checksum: Hashable, Codable, Sendable {
        /// Large files: SHA-256 of the content.
        case sha256(String)
        /// Small files: the git object id, which is SHA-1 over a header and the content.
        case gitBlob(String)
    }

    public let path: String
    public let size: Int64
    public let checksum: Checksum

    public init(path: String, size: Int64, checksum: Checksum) {
        self.path = path
        self.size = size
        self.checksum = checksum
    }
}

public struct HubSnapshot: Hashable, Codable, Sendable {
    public let repository: String
    /// The commit, so a paused download never mixes two versions of a model.
    public let revision: String
    public let files: [HubFile]
    public var totalBytes: Int64 { files.reduce(0) { $0 + $1.size } }

    public init(repository: String, revision: String, files: [HubFile]) {
        self.repository = repository
        self.revision = revision
        self.files = files
    }
}

public protocol HubListing: Sendable {
    func snapshot(of repository: String) async throws -> HubSnapshot
    func request(for file: HubFile, in snapshot: HubSnapshot) async throws -> URLRequest
}

public enum WeightSafety {
    /// Plain data only. Pickled weights and scripts can run code, so they are never fetched.
    public static func isAllowed(_ path: String) -> Bool {
        guard !path.hasPrefix("/"), !path.split(separator: "/").contains("..") else { return false }
        let name = path.split(separator: "/").last.map(String.init) ?? path
        guard !path.contains("/"), !name.hasPrefix(".") else { return false }
        return [".safetensors", ".json", ".jinja", ".model"].contains(where: name.hasSuffix) || name == "merges.txt" || name == "vocab.txt"
    }

    /// Reads the header of a safetensors file: a length, then a JSON table of tensors.
    public static func isSafetensors(_ url: URL) -> Bool {
        guard let handle = try? FileHandle(forReadingFrom: url) else { return false }
        defer { try? handle.close() }
        guard let prefix = try? handle.read(upToCount: 8), prefix.count == 8 else { return false }
        let length = prefix.reversed().reduce(UInt64(0)) { $0 << 8 | UInt64($1) }
        guard length > 1, length < 100_000_000, let header = try? handle.read(upToCount: Int(length)), header.count == Int(length) else {
            return false
        }
        return (try? JSONDecoder().decode(JSONValue.self, from: header))?.objectValue != nil
    }
}

/// Reads public model listings from Hugging Face. The only server this app contacts on its own behalf,
/// and only after the person taps Download.
public struct HubClient: HubListing {
    private let session: URLSession
    private let token: @Sendable () -> String?
    private let host = "https://huggingface.co"

    public init(session: URLSession = .shared, token: @escaping @Sendable () -> String? = { nil }) {
        self.session = session
        self.token = token
    }

    public func snapshot(of repository: String) async throws -> HubSnapshot {
        guard Self.isValid(repository) else { throw AgentFailure(.invalidInput, "\(repository) is not a repository name") }
        let info = try await json("\(host)/api/models/\(repository)")
        guard let revision = info["sha"]?.stringValue else { throw AgentFailure(.notFound, "No revision for \(repository)") }
        let tree = try await json("\(host)/api/models/\(repository)/tree/\(revision)?recursive=true")
        let files = try Self.files(from: tree)
        guard files.contains(where: { $0.path == "config.json" }), files.contains(where: { $0.path.hasSuffix(".safetensors") }) else {
            throw AgentFailure(.unsupported, "\(repository) has no safetensors weights")
        }
        return HubSnapshot(repository: repository, revision: revision, files: files)
    }

    public func request(for file: HubFile, in snapshot: HubSnapshot) async throws -> URLRequest {
        guard let url = URL(string: "\(host)/\(snapshot.repository)/resolve/\(snapshot.revision)/\(file.path)") else {
            throw AgentFailure(.invalidInput, "Bad file name \(file.path)")
        }
        return authorized(url)
    }

    static func files(from tree: JSONValue) throws -> [HubFile] {
        guard let entries = tree.arrayValue else { throw AgentFailure(.invalidInput, "Unexpected file listing") }
        return entries.compactMap { entry in
            guard entry["type"]?.stringValue == "file", let path = entry["path"]?.stringValue, WeightSafety.isAllowed(path),
                let size = entry["size"]?.intValue, let object = entry["oid"]?.stringValue
            else { return nil }
            let checksum: HubFile.Checksum = entry["lfs"]?["oid"]?.stringValue.map(HubFile.Checksum.sha256) ?? .gitBlob(object)
            return HubFile(path: path, size: Int64(size), checksum: checksum)
        }
    }

    public static func isValid(_ repository: String) -> Bool {
        repository.range(of: #"^[A-Za-z0-9][\w.-]*/[A-Za-z0-9][\w.-]*$"#, options: .regularExpression) != nil && !repository.contains("..")
    }

    private func authorized(_ url: URL) -> URLRequest {
        var request = URLRequest(url: url)
        if let token = token(), !token.isEmpty { request.setValue("Bearer \(token)", forHTTPHeaderField: "Authorization") }
        return request
    }

    private func json(_ address: String) async throws -> JSONValue {
        guard let url = URL(string: address) else { throw AgentFailure(.invalidInput, "Bad address") }
        let (data, response) = try await session.data(for: authorized(url))
        try Self.check(response)
        return try JSONDecoder().decode(JSONValue.self, from: data)
    }

    public static func check(_ response: URLResponse) throws {
        guard let status = (response as? HTTPURLResponse)?.statusCode else { return }
        switch status {
        case 200..<300: return
        case 401, 403: throw AgentFailure(.permissionDenied, "This model needs its licence accepted on Hugging Face and an access token.")
        case 404: throw AgentFailure(.notFound, "The model or file was not found.")
        case 429, 500...599: throw AgentFailure(.network, "Hugging Face is busy (\(status)).")
        default: throw AgentFailure(.network, "Hugging Face answered \(status).")
        }
    }
}

public protocol IntegrityChecking: Sendable {
    func matches(_ file: URL, _ expected: HubFile) async throws -> Bool
}

#if canImport(CryptoKit)
/// Hashes files in blocks, so a 3 GB file never sits in memory.
public struct IntegrityChecker: IntegrityChecking {
    public init() {}

    public func matches(_ file: URL, _ expected: HubFile) async throws -> Bool {
        let handle = try FileHandle(forReadingFrom: file)
        defer { try? handle.close() }
        switch expected.checksum {
        case .sha256(let digest):
            var hash = SHA256()
            try update(&hash, from: handle)
            return hash.finalize().hex == digest
        case .gitBlob(let digest):
            var hash = Insecure.SHA1()
            hash.update(data: Data("blob \(expected.size)\0".utf8))
            try update(&hash, from: handle)
            return hash.finalize().hex == digest
        }
    }

    private func update(_ hash: inout some HashFunction, from handle: FileHandle) throws {
        while let block = try autoreleasepool(invoking: { try handle.read(upToCount: 8 << 20) }), !block.isEmpty {
            try Task.checkCancellation()
            hash.update(data: block)
        }
    }
}

extension Sequence<UInt8> {
    fileprivate var hex: String { map { String(format: "%02x", $0) }.joined() }
}
#endif
