import AgentCore
import Foundation
import Persistence

public struct MemoryItem: Hashable, Codable, Sendable, Identifiable {
    public enum Kind: String, Codable, CaseIterable, Sendable { case preference, fact, summary }

    public let id: UUID
    public var kind: Kind
    public var text: String
    public let createdAt: Date
    public var updatedAt: Date
    /// Filled in on the device when an embedding model for the language exists.
    public var embedding: [Float]?
    /// Vectors from different models cannot be compared.
    public var embeddingModel: String?

    public init(id: UUID = UUID(), kind: Kind, text: String, createdAt: Date = Date()) {
        self.id = id
        self.kind = kind
        self.text = text
        self.createdAt = createdAt
        self.updatedAt = createdAt
    }
}

public protocol EmbeddingProviding: Sendable {
    /// Nil when no model on this device covers the language; search then uses words alone.
    func embed(_ text: String) async -> (vector: [Float], model: String)?
}

public enum MemoryError: Error, Hashable, Sendable {
    case sensitive(SensitiveDataFilter.Finding)
    case empty
}

/// Long-term memory. Only text the person approved gets here, and secrets are turned away.
public actor MemoryStore {
    private let items: Repository<MemoryItem>
    private let embedder: (any EmbeddingProviding)?

    public init(store: any DocumentStore, embedder: (any EmbeddingProviding)? = nil) {
        items = Repository(store, collection: "memory")
        self.embedder = embedder
    }

    @discardableResult
    public func remember(_ text: String, kind: MemoryItem.Kind) async throws -> MemoryItem {
        let item = try await prepared(MemoryItem(kind: kind, text: text))
        try await items.save(item, id: item.id.uuidString, date: item.createdAt)
        return item
    }

    public func edit(_ id: UUID, text: String) async throws {
        guard var item = try await items.load(id.uuidString) else { return }
        item.text = text
        item.updatedAt = Date()
        item = try await prepared(item)
        try await items.save(item, id: id.uuidString, date: item.createdAt)
    }

    public func all() async throws -> [MemoryItem] { try await items.all() }

    public func delete(_ id: UUID) async throws { try await items.delete(id.uuidString) }

    public func deleteAll() async throws { try await items.deleteAll() }

    public func export() async throws -> Data {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        encoder.dateEncodingStrategy = .iso8601
        return try encoder.encode(try await all().map { ExportedMemory(kind: $0.kind, text: $0.text, createdAt: $0.createdAt) })
    }

    /// Imported text passes the same checks as new text. Returns how many items were added.
    @discardableResult
    public func importing(_ data: Data) async throws -> Int {
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        let existing = Set(try await all().map(\.text))
        var added = 0
        for entry in try decoder.decode([ExportedMemory].self, from: data) where !existing.contains(entry.text) {
            guard let item = try? await prepared(MemoryItem(kind: entry.kind, text: entry.text, createdAt: entry.createdAt)) else { continue }
            try await items.save(item, id: item.id.uuidString, date: item.createdAt)
            added += 1
        }
        return added
    }

    /// Words and meaning together. Works on words alone when there is no embedding model.
    public func search(_ query: String, limit: Int = 5) async throws -> [MemoryItem] {
        let candidates = try await all()
        guard !candidates.isEmpty else { return [] }
        let lexical = LexicalIndex(candidates.map(\.text)).scores(for: query)
        let vector = await embedder?.embed(query)
        let scored = candidates.enumerated().map { index, item -> (MemoryItem, Double) in
            var score = lexical[index]
            if let vector, let other = item.embedding, item.embeddingModel == vector.model {
                // Below this similarity two sentences share a language, not a subject.
                score += max(0, Self.cosine(vector.vector, other) - 0.55) * 2
            }
            return (item, score)
        }
        return scored.filter { $0.1 > 0.05 }.sorted { $0.1 > $1.1 }.prefix(limit).map(\.0)
    }

    private func prepared(_ item: MemoryItem) async throws -> MemoryItem {
        var item = item
        item.text = item.text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !item.text.isEmpty else { throw MemoryError.empty }
        if let finding = SensitiveDataFilter.finding(in: item.text) { throw MemoryError.sensitive(finding) }
        let embedded = await embedder?.embed(item.text)
        item.embedding = embedded?.vector
        item.embeddingModel = embedded?.model
        return item
    }

    static func cosine(_ a: [Float], _ b: [Float]) -> Double {
        guard a.count == b.count, !a.isEmpty else { return 0 }
        var dot = 0.0
        var lengthA = 0.0
        var lengthB = 0.0
        for index in a.indices {
            let x = Double(a[index])
            let y = Double(b[index])
            dot += x * y
            lengthA += x * x
            lengthB += y * y
        }
        return lengthA > 0 && lengthB > 0 ? dot / (lengthA.squareRoot() * lengthB.squareRoot()) : 0
    }
}

private struct ExportedMemory: Codable {
    let kind: MemoryItem.Kind
    let text: String
    let createdAt: Date
}

/// BM25 over normalized words, scaled to 0...1. Arabic particles are folded away by the tokenizer.
struct LexicalIndex {
    private let documents: [[String]]
    private let averageLength: Double

    init(_ texts: [String]) {
        documents = texts.map(Self.terms)
        averageLength = max(1, Double(documents.map(\.count).reduce(0, +)) / Double(max(1, documents.count)))
    }

    func scores(for query: String) -> [Double] {
        let terms = Set(Self.terms(query))
        var scores = [Double](repeating: 0, count: documents.count)
        var ceiling = 0.0
        for term in terms {
            let containing = documents.filter { $0.contains(term) }.count
            let rarity = log(1 + Double(documents.count + 1) / (Double(containing) + 0.5))
            ceiling += rarity * 2.2
            guard containing > 0 else { continue }
            for (index, document) in documents.enumerated() {
                let count = Double(document.filter { $0 == term }.count)
                guard count > 0 else { continue }
                let length = 0.25 + 0.75 * Double(document.count) / averageLength
                scores[index] += rarity * (count * 2.2) / (count + 1.2 * length)
            }
        }
        return ceiling > 0 ? scores.map { $0 / ceiling } : scores
    }

    private static let stopWords: Set<String> = [
        "the", "a", "an", "is", "are", "was", "to", "of", "in", "on", "at", "and", "or", "my", "i", "me", "do", "what", "which", "should", "for", "it",
        "من", "في", "على", "عن", "الى", "انا", "شو", "ما", "هو", "هي", "يا", "و",
    ]

    private static func terms(_ text: String) -> [String] {
        TextNormalizer.tokens(text).compactMap { token in
            guard !stopWords.contains(token.normal) else { return nil }
            // The shortest form is the word without its attached particles.
            let stem = token.forms.min { ($0.count, $0) < ($1.count, $1) } ?? token.normal
            return stem.count > 4 && stem.hasSuffix("s") ? String(stem.dropLast()) : stem
        }
    }
}

/// Keeps passwords, card numbers and keys out of ordinary memory.
public enum SensitiveDataFilter {
    public enum Finding: String, Hashable, Sendable { case cardNumber, bankAccount, password, secretKey }

    public static func finding(in text: String) -> Finding? {
        let normal = TextNormalizer.normalize(text)
        if containsCard(normal) { return .cardNumber }
        if normal.uppercased().range(of: #"\b[A-Z]{2}[0-9]{2}(?: ?[A-Z0-9]{4}){3,7}(?: ?[A-Z0-9]{1,3})?\b"#, options: .regularExpression) != nil {
            return .bankAccount
        }
        if text.range(of: #"\b(?:sk|pk|hf|ghp|gho|xox[abp]|AKIA)[-_A-Za-z0-9]{16,}\b"#, options: .regularExpression) != nil {
            return .secretKey
        }
        let words = #"(?:password|passcode|pin code|cvv|كلمه السر|كلمه المرور|الرقم السري|باسورد)"#
        // A value must follow: "is", a colon, or a word with a digit in it.
        let value = #"(?:\s*(?:=|:|\bis\b|هي|هو)\s*\S{3,}|\s+\S*[0-9]\S*)"#
        if normal.range(of: words + value, options: .regularExpression) != nil { return .password }
        return nil
    }

    private static func containsCard(_ text: String) -> Bool {
        guard let regex = try? NSRegularExpression(pattern: #"(?:[0-9][ -]?){13,19}"#) else { return false }
        let source = text as NSString
        return regex.matches(in: text, range: NSRange(location: 0, length: source.length)).contains { match in
            let digits = source.substring(with: match.range).compactMap(\.wholeNumberValue)
            return (13...19).contains(digits.count) && passesLuhn(digits)
        }
    }

    private static func passesLuhn(_ digits: [Int]) -> Bool {
        let sum = digits.reversed().enumerated().reduce(0) { total, pair in
            guard pair.offset % 2 == 1 else { return total + pair.element }
            let doubled = pair.element * 2
            return total + (doubled > 9 ? doubled - 9 : doubled)
        }
        return sum % 10 == 0 && Set(digits).count > 1
    }
}
