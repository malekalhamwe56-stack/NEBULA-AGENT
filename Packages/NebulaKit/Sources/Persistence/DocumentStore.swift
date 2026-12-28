import AgentCore
import Foundation

/// Small records in named collections. SQLite on the device, a dictionary in private sessions and tests.
public protocol DocumentStore: Sendable {
    func put(_ data: Data, id: String, in collection: String, date: Date) async throws
    func get(_ id: String, in collection: String) async throws -> Data?
    /// Newest first.
    func list(_ collection: String) async throws -> [Data]
    func delete(_ id: String, in collection: String) async throws
    func delete(prefix: String, in collection: String) async throws
    func deleteAll(in collection: String) async throws
}

public actor InMemoryStore: DocumentStore {
    private var collections: [String: [String: (Data, Date)]] = [:]

    public init() {}

    public func put(_ data: Data, id: String, in collection: String, date: Date) {
        collections[collection, default: [:]][id] = (data, date)
    }

    public func get(_ id: String, in collection: String) -> Data? { collections[collection]?[id]?.0 }

    public func list(_ collection: String) -> [Data] {
        (collections[collection] ?? [:]).values.sorted { $0.1 > $1.1 }.map(\.0)
    }

    public func delete(_ id: String, in collection: String) { collections[collection]?[id] = nil }

    public func delete(prefix: String, in collection: String) {
        collections[collection] = collections[collection]?.filter { !$0.key.hasPrefix(prefix) }
    }

    public func deleteAll(in collection: String) { collections[collection] = nil }
}

/// A typed view of one collection.
public struct Repository<Record: Codable & Sendable>: Sendable {
    private let store: any DocumentStore
    private let collection: String

    public init(_ store: any DocumentStore, collection: String) {
        self.store = store
        self.collection = collection
    }

    public func save(_ record: Record, id: String, date: Date = Date()) async throws {
        try await store.put(JSONEncoder().encode(record), id: id, in: collection, date: date)
    }

    public func load(_ id: String) async throws -> Record? {
        try await store.get(id, in: collection).map { try JSONDecoder().decode(Record.self, from: $0) }
    }

    /// Skips records written by a newer or older version that no longer decode, instead of losing the list.
    public func all() async throws -> [Record] {
        try await store.list(collection).compactMap { try? JSONDecoder().decode(Record.self, from: $0) }
    }

    public func delete(_ id: String) async throws { try await store.delete(id, in: collection) }

    public func delete(prefix: String) async throws { try await store.delete(prefix: prefix, in: collection) }

    public func deleteAll() async throws { try await store.deleteAll(in: collection) }
}

/// Task checkpoints. Private tasks stay in memory and disappear with the app.
public struct CheckpointStore: CheckpointStoring {
    private let durable: Repository<AgentTaskRecord>
    private let temporary: Repository<AgentTaskRecord>

    public init(_ store: any DocumentStore) {
        durable = Repository(store, collection: "tasks")
        temporary = Repository(InMemoryStore(), collection: "tasks")
    }

    public func save(_ record: AgentTaskRecord) async throws {
        try await (record.isPrivate ? temporary : durable).save(record, id: record.id.uuidString, date: record.createdAt)
    }

    public func load(_ id: UUID) async throws -> AgentTaskRecord? {
        if let record = try await temporary.load(id.uuidString) { return record }
        return try await durable.load(id.uuidString)
    }

    public func all() async throws -> [AgentTaskRecord] {
        try await (temporary.all() + durable.all()).sorted { $0.createdAt > $1.createdAt }
    }

    public func delete(_ id: UUID) async throws {
        try await temporary.delete(id.uuidString)
        try await durable.delete(id.uuidString)
    }
}

public struct LedgerStore: IdempotencyLedger {
    private let durable: Repository<LedgerEntry>
    private let temporary: Repository<LedgerEntry>

    public init(_ store: any DocumentStore) {
        durable = Repository(store, collection: "ledger")
        temporary = Repository(InMemoryStore(), collection: "ledger")
    }

    private func entries(_ key: String) -> Repository<LedgerEntry> { IdempotencyKey.isPrivate(key) ? temporary : durable }

    public func entry(for key: String) async throws -> LedgerEntry? { try await entries(key).load(key) }

    public func markStarted(_ key: String, at date: Date) async throws { try await entries(key).save(.started(date), id: key) }

    public func commit(_ key: String, output: ToolOutput) async throws { try await entries(key).save(.committed(output), id: key) }

    public func clear(_ key: String) async throws { try await entries(key).delete(key) }

    public func forget(task: UUID) async throws {
        try await durable.delete(prefix: IdempotencyKey.prefix(for: task, isPrivate: false))
        try await temporary.delete(prefix: IdempotencyKey.prefix(for: task, isPrivate: true))
    }
}
