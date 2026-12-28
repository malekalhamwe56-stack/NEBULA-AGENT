#if os(iOS)
import AgentCore
import AgentPlanner
import BrowserAgent
import Foundation

enum WebTools {
    private static let link = ObjectSchema([SchemaField("text", .string, "Title"), SchemaField("url", .string, "Address")])
    private static let pageOutput = ObjectSchema([
        SchemaField("url", .string, "Address"), SchemaField("title", .string, "Title"), SchemaField("text", .string, "Readable text"),
        SchemaField("links", .array(.object(link)), "Links"), SchemaField("price", .string, "Price, if the page has one", required: false),
    ])

    private static func evidence(_ page: PageContent) -> [Evidence] {
        [Evidence(kind: .webSource, summary: page.title.isEmpty ? page.url : page.title, reference: page.url)]
    }

    private static func output(_ page: PageContent) throws -> ToolOutput {
        guard !page.needsPerson else { throw AgentFailure(.permissionDenied, "site-needs-person") }
        return ToolOutput(page.json, evidence: evidence(page), trust: .untrusted)
    }

    static func make(browser: BrowserWorkspace) -> [any AgentTool] {
        let search = NativeTool(
            ToolDescriptor(
                id: ToolID.webSearch, summary: "Searches the web in the workspace browser.", category: .web,
                input: ObjectSchema([SchemaField("query", .string, "What to search for")]),
                output: ObjectSchema([
                    SchemaField("results", .array(.object(link)), "Results"), SchemaField("text", .string, "Results as text"),
                    SchemaField("count", .integer(nil), "Number of results"),
                ]), permissions: [.network], risk: .readOnly, timeout: 40, verification: .outputCheck)
        ) { input, _ in
            let results = try await browser.search(input.required("query"), in: browser.agentTab())
            return ToolOutput(
                [
                    "results": .array(results.map { ["text": .string($0.text), "url": .string($0.url)] }),
                    "text": .string(results.map { "\($0.text)\n\($0.url)" }.joined(separator: "\n\n")), "count": .int(results.count),
                ], evidence: results.prefix(5).map { Evidence(kind: .webSource, summary: $0.text, reference: $0.url) }, trust: .untrusted)
        }

        let open = NativeTool(
            ToolDescriptor(
                id: ToolID.webOpen, summary: "Opens a web page in the workspace browser and reads it.", category: .web,
                input: ObjectSchema([SchemaField("url", .url, "Address")]), output: pageOutput, permissions: [.network], risk: .readOnly, timeout: 45,
                verification: .outputCheck)
        ) { input, _ in
            guard let url = URL(string: try input.required("url")) else { throw AgentFailure(.invalidInput, "The address is not valid") }
            return try await output(browser.extract(browser.open(url, in: browser.agentTab())))
        }

        let extract = NativeTool(
            ToolDescriptor(
                id: ToolID.webExtract, summary: "Reads the page that is open in the workspace browser.", category: .web, input: .empty,
                output: pageOutput, risk: .readOnly, verification: .outputCheck)
        ) { _, _ in try await output(browser.extract()) }

        let fill = NativeTool(
            ToolDescriptor(
                id: ToolID.webFillForm, summary: "Fills fields on the open page without sending them.", category: .web,
                input: ObjectSchema([
                    SchemaField(
                        "fields", .array(.object(ObjectSchema([SchemaField("name", .string, "Field label"), SchemaField("value", .string, "Value")]))),
                        "Fields to fill")
                ]),
                output: ObjectSchema([
                    SchemaField("filled", .array(.string), "Filled"), SchemaField("missing", .array(.string), "Not found"),
                    SchemaField("blocked", .array(.string), "Left for the user"),
                ]), risk: .reversible, verification: .readBack, isIdempotent: true, limitation: "limit.form"),
            verify: { input, _ in
                guard let form = try? await browser.preparedForm() else { return .failed("The form is no longer on the page") }
                let wanted = (input["fields"]?.arrayValue ?? []).compactMap { $0["value"]?.stringValue }
                let present = Set(form.values.values)
                let found = wanted.filter(present.contains)
                return found.isEmpty ? .failed("The page did not keep the values") : .verified([Evidence(kind: .webSource, summary: "\(found.count)/\(wanted.count)", reference: form.action)])
            }
        ) { input, _ in
            var fields: [String: String] = [:]
            for field in input["fields"]?.arrayValue ?? [] { fields[try field.required("name")] = try field.required("value") }
            let result = try await browser.prepareForm(fields)
            guard !result.filled.isEmpty else { throw AgentFailure(.notFound, "No matching field was found on the page") }
            return ToolOutput([
                "filled": .array(result.filled.map(JSONValue.string)), "missing": .array(result.missing.map(JSONValue.string)),
                "blocked": .array(result.blocked.map(JSONValue.string)),
            ])
        }

        let submit = NativeTool(
            ToolDescriptor(
                id: ToolID.webSubmitForm, summary: "Sends the form that was filled. Always asks first.", category: .web, input: .empty,
                output: pageOutput, permissions: [.network], risk: .sensitive, timeout: 45, cancellation: .afterCurrentCall, verification: .notVerifiable,
                limitation: "limit.submit")
        ) { _, _ in
            let page = try await browser.submitForm()
            // The next page is shown, but only the person can judge whether the site accepted the form.
            return ToolOutput(page.json, trust: .untrusted)
        }
        return [search, open, extract, fill, submit]
    }
}
#endif
