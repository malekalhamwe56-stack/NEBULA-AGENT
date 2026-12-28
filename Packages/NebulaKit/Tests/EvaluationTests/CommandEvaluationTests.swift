import AgentCore
import Foundation
import Testing

@testable import AgentPlanner

struct CommandFixture: Decodable, Sendable, CustomTestStringConvertible {
    let say: String
    let tools: [String]?
    let args: [String: JSONValue]?
    let missing: [String]?
    let unsupported: UnsupportedRequest?
    let conversation: Bool?

    var testDescription: String { say }

    static func load() -> [CommandFixture] {
        guard let url = Bundle.module.url(forResource: "commands", withExtension: "json"), let data = try? Data(contentsOf: url),
            let fixtures = try? JSONDecoder().decode([CommandFixture].self, from: data)
        else { return [] }
        return fixtures
    }
}

enum Clock {
    static let calendar: Calendar = {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(identifier: "Asia/Amman") ?? .gmt
        return calendar
    }()

    /// Wednesday, 15 July 2026, 10:00.
    static let now = calendar.date(from: DateComponents(year: 2026, month: 7, day: 15, hour: 10)) ?? Date(timeIntervalSince1970: 0)
}

@Suite("Spoken and typed commands, with no model")
struct CommandEvaluationTests {
    static let tools: [ToolDescriptor] = [
        "reminders.create", "calendar.create", "message.compose", "mail.compose", "phone.call", "clipboard.write", "shortcuts.run", "app.open",
        "web.open", "maps.navigate",
    ].map { .fakeForPlanning($0, risk: .reversible) } + ["calendar.list", "reminders.list", "web.search", "contacts.search", "clipboard.read", "text.translate"]
        .map { .fakeForPlanning($0, risk: .readOnly) }

    @Test func fixturesLoad() { #expect(CommandFixture.load().count >= 55) }

    @Test(arguments: CommandFixture.load())
    func understands(_ fixture: CommandFixture) async throws {
        let context = PlanningContext(tools: Self.tools, now: Clock.now, calendar: Clock.calendar)
        let outcome = try await DeterministicPlanner().plan(fixture.say, context: context)
        switch outcome {
        case .plan(let plan):
            #expect(plan.graph.steps.map(\.toolID) == fixture.tools)
            for (name, expected) in fixture.args ?? [:] {
                let actual = plan.graph.steps[0].arguments[name]
                if ["due", "start", "from"].contains(name), let text = expected.stringValue {
                    let date = ISODate.parse(text, assuming: Clock.calendar.timeZone)
                    #expect(actual?.dateValue == date, "\(name): \(actual?.plainText ?? "missing"), expected \(text)")
                } else {
                    #expect(actual == expected, "\(name): \(actual?.plainText ?? "missing")")
                }
            }
        case .needsDetail(_, let missing): #expect(missing == fixture.missing)
        case .unsupported(let request): #expect(request == fixture.unsupported)
        case .conversation: #expect(fixture.conversation == true)
        case .question: Issue.record("The rules never ask on their own")
        }
    }
}

extension ToolDescriptor {
    static func fakeForPlanning(_ id: String, risk: RiskLevel) -> ToolDescriptor {
        ToolDescriptor(
            id: id, summary: id, category: .device, input: .empty, output: .empty, risk: risk, verification: .outputCheck)
    }
}
