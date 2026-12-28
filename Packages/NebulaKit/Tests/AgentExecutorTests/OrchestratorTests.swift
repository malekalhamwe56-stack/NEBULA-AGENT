import ActionRegistry
import AgentCore
import AgentMemory
import AgentPlanner
import Foundation
import Persistence
import TestSupport
import Testing

@testable import AgentExecutor

private struct Setup {
    let workflows: WorkflowStore
    let memory: MemoryStore
    let orchestrator: Orchestrator

    init(_ generator: ScriptedGenerator, isOnline: Bool = true) {
        let store = InMemoryStore()
        workflows = WorkflowStore(store: store)
        memory = MemoryStore(store: store)
        let tools = FakeTools([
            FakeTool(.fake(ToolID.calendarList)) { _, _, _ in ToolOutput([:]) }, FakeTool(.fake(ToolID.remindersList)) { _, _, _ in ToolOutput([:]) },
            FakeTool(.fake(ToolID.webSearch, input: [SchemaField("query", .string, "q")])) { _, _, _ in ToolOutput([:]) },
        ])
        orchestrator = Orchestrator(tools: tools, generator: generator, memory: memory, workflows: workflows, isOnline: { isOnline })
    }

    func say(_ text: String, isPrivate: Bool = false) async throws -> AgentReply {
        try await orchestrator.respond(to: UserCommand(text: text, conversation: Conversation(), isPrivate: isPrivate))
    }
}

@Suite struct OrchestratorTests {
    @Test func everydayCommandsNeverTouchAModel() async throws {
        let generator = ScriptedGenerator(["unused"])
        guard case .task(let record) = try await Setup(generator).say("show my calendar and reminders") else {
            Issue.record("Expected a task")
            return
        }
        #expect(record.graph.readySteps().count == 2, "Both lists load together")
        #expect(generator.requests.count == 0)
    }

    @Test func saysSoWhenNoModelIsInstalled() async throws {
        let setup = Setup(ScriptedGenerator([""], isAvailable: false))
        guard case .needsModel(.arabic) = try await setup.say("ليش السما زرقا؟") else {
            Issue.record("Expected an honest answer")
            return
        }
    }

    @Test func complexGoalsGoToTheModelPlanner() async throws {
        let plan = #"{"steps":[{"id":"s1","tool":"web.search","args":{"query":"laptops"}}]}"#
        let generator = ScriptedGenerator([plan])
        guard case .task(let record) = try await Setup(generator).say("compare three laptops under 1000 euros and write a report") else {
            Issue.record("Expected a task")
            return
        }
        #expect(record.graph.steps.map(\.toolID) == [ToolID.webSearch])
        #expect(record.tokensUsed > 0)
    }

    @Test func memoryHelpsButNotInPrivate() async throws {
        let generator = ScriptedGenerator(["ok"])
        let setup = Setup(generator)
        try await setup.memory.remember("My favourite coffee is Ethiopian", kind: .preference)
        guard case .answer = try await setup.say("which coffee should I buy?") else {
            Issue.record("Expected an answer")
            return
        }
        #expect(generator.requests.all[0].turns[0].text.contains("Ethiopian"))
        _ = try await setup.say("which coffee should I buy?", isPrivate: true)
        #expect(!generator.requests.all[1].turns[0].text.contains("Ethiopian"))
    }

    @Test func learnsAndRunsAWorkflow() async throws {
        let setup = Setup(ScriptedGenerator(["unused"]))
        guard case .workflowSaved(let workflow) = try await setup.say("Every time I say morning routine, show my calendar and reminders") else {
            Issue.record("Expected a workflow")
            return
        }
        #expect(workflow.triggers == ["morning routine"])
        guard case .task(let record) = try await setup.say("Morning routine!") else {
            Issue.record("Expected the workflow to run")
            return
        }
        #expect(record.graph.steps.map(\.toolID) == [ToolID.calendarList, ToolID.remindersList])
        #expect(record.graph.steps[0].arguments["from"]?.dateValue == Calendar.current.startOfDay(for: Date()), "Today stays today")
    }

    @Test func learnsInArabic() async throws {
        let setup = Setup(ScriptedGenerator(["unused"]))
        guard case .workflowSaved(let workflow) = try await setup.say("كل ما قول روتين الصباح، اعرض مواعيدي وتذكيراتي") else {
            Issue.record("Expected a workflow")
            return
        }
        #expect(workflow.steps.count == 2)
        guard case .task = try await setup.say("روتين الصباح") else {
            Issue.record("Expected the workflow to run")
            return
        }
    }

    @Test func respectsWorkflowConditions() async throws {
        let setup = Setup(ScriptedGenerator(["unused"]), isOnline: false)
        let step = Workflow.Step(id: "a", toolID: ToolID.calendarList, arguments: [:])
        try await setup.workflows.save(Workflow(name: "News", triggers: ["news"], conditions: [.online], steps: [step]))
        guard case .workflowBlocked(_, [.online]) = try await setup.say("news") else {
            Issue.record("Expected the condition to hold it back")
            return
        }
    }
}

@Suite struct RegistryTests {
    private struct TestSkill: Skill {
        let manifest: SkillManifest
        let tools: [any AgentTool]
        func makeTools() -> [any AgentTool] { tools }
    }

    private func manifest(tools: [String], permissions: [PermissionKind] = [], risk: RiskLevel = .readOnly) -> SkillManifest {
        SkillManifest(id: "test", version: 1, tools: tools, permissions: permissions, maximumRisk: risk, usesNetwork: false)
    }

    @Test func aSkillCannotExceedItsManifest() async throws {
        let sender = FakeTool(.fake("send", risk: .externalCommunication, permissions: [.contacts])) { _, _, _ in ToolOutput([:]) }
        let registry = ToolRegistry()
        await #expect(throws: SkillError.undeclaredTool(skill: "test", tool: "send")) {
            try await registry.register(TestSkill(manifest: manifest(tools: []), tools: [sender]))
        }
        await #expect(throws: SkillError.undeclaredPermission(skill: "test", tool: "send", permission: .contacts)) {
            try await registry.register(TestSkill(manifest: manifest(tools: ["send"], risk: .sensitive), tools: [sender]))
        }
        await #expect(throws: SkillError.riskTooHigh(skill: "test", tool: "send")) {
            try await registry.register(TestSkill(manifest: manifest(tools: ["send"], permissions: [.contacts]), tools: [sender]))
        }
        #expect(await registry.descriptors().isEmpty)
    }

    @Test func reportsWhatIsReallyAvailable() async throws {
        let calendar = FakeTool(.fake("cal", permissions: [.calendars])) { _, _, _ in ToolOutput([:]) }
        let registry = ToolRegistry()
        try await registry.register(TestSkill(manifest: manifest(tools: ["cal"], permissions: [.calendars]), tools: [calendar]))
        #expect(await registry.capabilities(permissions: FakePermissions()).first?.availability == .ready)
        #expect(await registry.capabilities(permissions: FakePermissions([.calendars: .denied])).first?.availability == .blocked([.calendars]))
        await registry.setSkill("test", enabled: false)
        #expect(await registry.capabilities(permissions: FakePermissions()).first?.availability == .disabled)
        #expect(await registry.tool("cal") == nil)
    }
}
