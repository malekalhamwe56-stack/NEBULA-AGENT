import ActionRegistry
import AgentCore
import Foundation

/// A tool made of a declaration and the functions that carry it out.
struct NativeTool: AgentTool {
    typealias Run = @Sendable (JSONValue, ToolContext) async throws -> ToolOutput
    typealias Verify = @Sendable (JSONValue, ToolOutput) async -> VerificationResult
    typealias Existing = @Sendable (JSONValue) async -> ToolOutput?

    let descriptor: ToolDescriptor
    let run: Run
    var check: Verify?
    var find: Existing?

    init(_ descriptor: ToolDescriptor, find: Existing? = nil, verify: Verify? = nil, run: @escaping Run) {
        self.descriptor = descriptor
        self.run = run
        self.check = verify
        self.find = find
    }

    func execute(_ input: JSONValue, context: ToolContext) async throws -> ToolOutput { try await run(input, context) }

    func verify(input: JSONValue, output: ToolOutput, context: ToolContext) async -> VerificationResult {
        if let check { return await check(input, output) }
        return output.evidence.isEmpty ? .unverifiable("iOS gives no confirmation for this action.") : .verified(output.evidence)
    }

    func existingEffect(for input: JSONValue, context: ToolContext) async -> ToolOutput? { await find?(input) }
}

/// A skill whose tools are compiled into the app and held to its bundled manifest.
struct NativeSkill: Skill {
    let manifest: SkillManifest
    let tools: [any AgentTool]
    func makeTools() -> [any AgentTool] { tools }
}

extension JSONValue {
    func required(_ name: String) throws -> String {
        guard let text = self[name]?.stringValue, !text.isEmpty else { throw AgentFailure(.invalidInput, "\(name) is missing") }
        return text
    }

    func requiredDate(_ name: String) throws -> Date {
        guard let date = self[name]?.dateValue else { throw AgentFailure(.invalidInput, "\(name) is not a date") }
        return date
    }
}
