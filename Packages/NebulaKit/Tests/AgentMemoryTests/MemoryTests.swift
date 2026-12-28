import AgentCore
import Foundation
import Persistence
import TestSupport
import Testing

@testable import AgentMemory

@Suite struct MemoryTests {
    @Test func findsByWordsInBothLanguages() async throws {
        let memory = MemoryStore(store: InMemoryStore())
        try await memory.remember("My sister Sara lives in Utrecht", kind: .fact)
        try await memory.remember("أحب القهوة بدون سكر", kind: .preference)
        try await memory.remember("The car needs service in March", kind: .fact)
        #expect(try await memory.search("where does Sara live").first?.text.contains("Sara") == true)
        #expect(try await memory.search("كيف بحب قهوتي والقهوة").first?.kind == .preference)
        #expect(try await memory.search("quantum physics").isEmpty)
    }

    @Test func usesMeaningWhenAModelExists() async throws {
        struct Topics: EmbeddingProviding {
            func embed(_ text: String) async -> (vector: [Float], model: String)? {
                (text.contains("dog") || text.contains("pet") ? [1, 0] : [0, 1], "topics")
            }
        }
        let memory = MemoryStore(store: InMemoryStore(), embedder: Topics())
        try await memory.remember("The dog is called Rex", kind: .fact)
        try await memory.remember("Rent is due on Friday", kind: .fact)
        #expect(try await memory.search("my pet").map(\.text) == ["The dog is called Rex"])
    }

    @Test(arguments: [
        ("my card is 4111 1111 1111 1111", .cardNumber), ("password: hunter22", .password), ("كلمة السر هي 9911aa", .password),
        ("NL91 ABNA 0417 1643 00", .bankAccount), ("token hf_abcdefghijklmnopqrstuv", .secretKey),
    ] as [(String, SensitiveDataFilter.Finding)])
    func refusesSecrets(_ text: String, _ finding: SensitiveDataFilter.Finding) async throws {
        let memory = MemoryStore(store: InMemoryStore())
        await #expect(throws: MemoryError.sensitive(finding)) { try await memory.remember(text, kind: .fact) }
        #expect(try await memory.all().isEmpty)
    }

    @Test(arguments: ["Order number 4471 arrived", "Call me at 0612345678", "I forgot my password again", "الرقم 12"])
    func keepsHarmlessText(_ text: String) { #expect(SensitiveDataFilter.finding(in: text) == nil) }

    @Test func exportsImportsAndDeletes() async throws {
        let first = MemoryStore(store: InMemoryStore())
        let item = try await first.remember("Likes tea", kind: .preference)
        let data = try await first.export()
        let second = MemoryStore(store: InMemoryStore())
        #expect(try await second.importing(data) == 1)
        #expect(try await second.importing(data) == 0, "No duplicates")
        try await first.edit(item.id, text: "Likes green tea")
        #expect(try await first.all().map(\.text) == ["Likes green tea"])
        try await first.delete(item.id)
        #expect(try await first.all().isEmpty)
    }
}

@Suite struct PrivacyTests {
    @Test func privateTasksAreNeverWrittenToDisk() async throws {
        let disk = InMemoryStore()
        let checkpoints = CheckpointStore(disk)
        let graph = try TaskGraph([TaskStep(id: "a", toolID: "t")])
        let secret = AgentTaskRecord(goal: GoalSpec(command: "secret", language: .english), graph: graph, isPrivate: true)
        try await checkpoints.save(secret)
        #expect(try await checkpoints.load(secret.id) != nil)
        #expect(await disk.list("tasks").isEmpty)
    }
}

@Suite struct ConversationTests {
    @Test func keepsTheNewestTurnsWithinBudget() {
        let messages = (1...40).map { ConversationMessage(author: $0 % 2 == 0 ? .agent : .user, text: "message \($0) " + String(repeating: "x", count: 90)) }
        let turns = Conversation(messages: messages).recentTurns(tokenBudget: 200)
        #expect(turns.count < 8)
        #expect(turns.last?.text.hasPrefix("message 40") == true)
    }
}
