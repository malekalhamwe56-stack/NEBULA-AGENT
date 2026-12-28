import AgentCore
import Foundation
import TestSupport
import Testing

@testable import AgentPlanner

private let calendar: Calendar = {
    var calendar = Calendar(identifier: .gregorian)
    calendar.timeZone = TimeZone(identifier: "Asia/Amman") ?? .gmt
    return calendar
}()

private func date(_ text: String) -> Date { ISODate.parse(text, assuming: calendar.timeZone) ?? .distantPast }
private let now = date("2026-07-15T10:00")  // Wednesday

@Suite struct MomentTests {
    @Test(arguments: [
        ("tomorrow", "2026-07-16T00:00"), ("next Friday", "2026-07-17T00:00"), ("Wednesday", "2026-07-22T00:00"),
        ("at 9", "2026-07-15T21:00"), ("at 5", "2026-07-15T17:00"), ("17:45", "2026-07-15T17:45"), ("at 8am", "2026-07-16T08:00"),
        ("tonight", "2026-07-15T20:00"), ("in 3 days", "2026-07-18T00:00"), ("in half an hour", "2026-07-15T10:30"), ("15/1", "2027-01-15T00:00"),
        ("بكرا العصر", "2026-07-16T16:00"), ("بعد ساعتين", "2026-07-15T12:00"), ("بعد يومين", "2026-07-17T00:00"),
        ("الأسبوع الجاي", "2026-07-22T00:00"), ("الساعة عشرة الا ربع الصبح بكرا", "2026-07-16T09:45"), ("٣ كانون الأول", "2026-12-03T00:00"),
        ("الأربعاء بعد الجاي", "2026-07-29T00:00"), ("بكرا 12 الظهر", "2026-07-16T12:00"),
    ])
    func reads(_ text: String, _ expected: String) {
        #expect(MomentParser().parse(text).moment.resolve(now: now, calendar: calendar) == date(expected))
    }

    @Test(arguments: ["buy 3 apples", "the best headphones", "اشتري خمس خبزات", "call Sara"])
    func findsNoDateWhereThereIsNone(_ text: String) {
        #expect(MomentParser().parse(text).moment.isEmpty)
    }
}

@Suite struct CorrectionTests {
    private func record(_ state: StepState, output: ToolOutput? = nil) throws -> AgentTaskRecord {
        var step = TaskStep(
            id: "s1", toolID: ToolID.remindersCreate,
            arguments: ["title": "pay rent", "due": .string(ISODate.string(date("2026-07-16T17:00"))), "has_time": true])
        step.state = state
        step.output = output
        return AgentTaskRecord(goal: GoalSpec(command: "x", language: .english), graph: try TaskGraph([step]))
    }

    @Test func changesAWaitingStepInPlace() throws {
        let outcome = CorrectionEngine().apply("actually, make it Friday", to: try record(.awaitingApproval), now: now, calendar: calendar)
        guard case .updated(let updated, "s1") = outcome else {
            Issue.record("Expected an update, got \(outcome)")
            return
        }
        #expect(updated.graph.steps.count == 1, "No second reminder")
        #expect(updated.graph.steps[0].arguments["due"]?.dateValue == date("2026-07-17T17:00"), "The hour is kept")
    }

    @Test func editsARecordThatAlreadyExists() throws {
        let done = try record(.succeeded, output: ToolOutput(["id": "R1"]))
        guard case .followUp(let step) = CorrectionEngine().apply("خليها الساعة 7 المسا", to: done, now: now, calendar: calendar) else {
            Issue.record("Expected an edit")
            return
        }
        #expect(step.toolID == ToolID.remindersUpdate)
        #expect(step.arguments["id"] == "R1")
        #expect(step.arguments["due"]?.dateValue == date("2026-07-16T19:00"), "The day is kept")
    }

    @Test func recognizesCorrections() {
        #expect(CorrectionSplitter.isCorrection("no wait, Friday"))
        #expect(CorrectionSplitter.isCorrection("لا خليها الجمعة"))
        #expect(!CorrectionSplitter.isCorrection("remind me to make it to the gym on Friday"))
        #expect(CorrectionSplitter.split("what is it actually").corrections.isEmpty)
    }
}

@Suite struct PlanParserTests {
    let tools: [ToolDescriptor] = [
        .fake("web.search", input: [SchemaField("query", .string, "q")], output: [SchemaField("text", .string, "t")]),
        .fake("report.save", input: [SchemaField("title", .string, "t"), SchemaField("content", .string, "c")], risk: .reversible),
    ]

    @Test func readsAPlanInsideChatter() throws {
        let text = """
            <think>maybe {"steps": []}</think>
            Sure! ```json
            {"steps":[{"id":"s1","tool":"web.search","args":{"query":"a } b"}},
             {"id":"s2","tool":"report.save","args":{"title":"T","content":{"$from":"s1.text"}},}]}
            ```
            """
        guard case .steps(let steps) = try PlanParser.parse(text, tools: tools, maxSteps: 5) else {
            Issue.record("Expected steps")
            return
        }
        #expect(steps.map(\.toolID) == ["web.search", "report.save"])
        #expect(steps[1].dependsOn == ["s1"], "Reading a result makes the step depend on it")
    }

    @Test(arguments: [
        #"{"steps":[{"id":"s1","tool":"shell.run","args":{}}]}"#,
        #"{"steps":[{"id":"s1","tool":"web.search","args":{}}]}"#,
        #"{"steps":[{"id":"s1","tool":"web.search","args":{"query":"x","sudo":true}}]}"#,
        #"{"steps":[{"id":"s1","tool":"report.save","args":{"title":"x","content":{"$from":"s9.text"}}}]}"#,
        #"{"steps":[]}"#, "I will search the web for you.", "",
    ])
    func refusesInvalidPlans(_ text: String) {
        #expect(throws: (any Error).self) { try PlanParser.parse(text, tools: tools, maxSteps: 5) }
    }

    @Test func modelGetsOneChanceToRepair() async throws {
        let bad = #"{"steps":[{"id":"s1","tool":"nope","args":{}}]}"#
        let good = #"{"steps":[{"id":"s1","tool":"web.search","args":{"query":"x"}}]}"#
        let repaired = ScriptedGenerator([bad, good])
        let context = PlanningContext(tools: tools, now: now, calendar: calendar)
        guard case .plan(let plan) = try await ModelPlanner(generator: repaired).plan("research x", context: context) else {
            Issue.record("Expected a plan")
            return
        }
        #expect(plan.graph.steps.count == 1)
        #expect(repaired.requests.count == 2)
        let hopeless = ScriptedGenerator([bad])
        await #expect(throws: AgentFailure.self) { try await ModelPlanner(generator: hopeless).plan("research x", context: context) }
        #expect(hopeless.requests.count == 2, "Bounded: no third try")
    }
}

@Suite struct DocumentPlanTests {
    let tools: [ToolDescriptor] = [
        .fake(ToolID.documentExtract, input: [SchemaField("file", .url, "f")], output: [SchemaField("text", .string, "t")]),
        .fake(ToolID.textAnalyze), .fake(ToolID.reportSave, risk: .reversible),
    ]

    @Test(arguments: ["read this", "استخرج النص من الملف"])
    func readingAloneNeedsNoModel(_ command: String) async throws {
        let file = Attachment(id: "1", name: "a.pdf", kind: .document, url: try #require(URL(string: "file:///a.pdf")))
        guard case .plan(let plan) = try await DeterministicPlanner().plan(command, context: PlanningContext(tools: tools, attachments: [file])) else {
            Issue.record("Expected a plan")
            return
        }
        #expect(plan.graph.steps.map(\.toolID) == [ToolID.documentExtract])
    }

    @Test func threeFilesBecomeAParallelGraph() async throws {
        let files = try (1...3).map { index in
            Attachment(id: "\(index)", name: "\(index).pdf", kind: .document, url: try #require(URL(string: "file:///\(index).pdf")))
        }
        let outcome = try await DeterministicPlanner().plan(
            "Read these three PDFs, compare the prices, and save an Arabic report", context: PlanningContext(tools: tools, attachments: files))
        guard case .plan(let plan) = outcome else {
            Issue.record("Expected a plan")
            return
        }
        #expect(plan.graph.readySteps().map(\.id) == ["read1", "read2", "read3"])
        #expect(plan.graph.step("analyze")?.dependsOn == ["read1", "read2", "read3"])
        #expect(plan.graph.step("analyze")?.arguments["language"] == "ar")
        #expect(plan.graph.step("save")?.dependsOn == ["analyze"])
        #expect(plan.goal.criteria.contains { $0.check == .outputPresent(step: "analyze", path: "text") })
    }
}
