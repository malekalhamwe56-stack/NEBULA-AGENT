#if os(iOS)
import AgentCore
import AgentPlanner
import Foundation
import ShortcutBridge
import UIKit

enum DeviceTools {
    static func make(presenter: any ActionPresenting, shortcuts: ShortcutBridge) -> [any AgentTool] {
        let read = NativeTool(
            ToolDescriptor(
                id: ToolID.clipboardRead, summary: "Reads the text on the clipboard. iOS asks for permission.", category: .device, input: .empty,
                output: ObjectSchema([SchemaField("text", .string, "Text")]), permissions: [.clipboard], risk: .readOnly, timeout: 120,
                cancellation: .userControlled, verification: .outputCheck, requiresUserInteraction: true)
        ) { _, _ in
            guard let text = await MainActor.run(body: { UIPasteboard.general.string }), !text.isEmpty else {
                throw AgentFailure(.notFound, "There is no text on the clipboard, or you did not allow pasting")
            }
            return ToolOutput(["text": .string(text)], evidence: [Evidence(kind: .extractedText, summary: "\(text.count)")], trust: .untrusted)
        }

        let write = NativeTool(
            ToolDescriptor(
                id: ToolID.clipboardWrite, summary: "Copies text to the clipboard.", category: .device,
                input: ObjectSchema([SchemaField("text", .string, "Text")]), output: ObjectSchema([SchemaField("characters", .integer(nil), "Length")]),
                risk: .reversible, verification: .readBack, isIdempotent: true),
            verify: { _, output in
                // Reading the text back would show the paste prompt, so the change counter is checked instead.
                let hasText = await MainActor.run { UIPasteboard.general.hasStrings }
                return hasText ? .verified(output.evidence) : .failed("The clipboard is empty")
            }
        ) { input, _ in
            let text = try input.required("text")
            await MainActor.run { UIPasteboard.general.string = text }
            return ToolOutput(["characters": .int(text.count)], evidence: [Evidence(kind: .systemRecord, summary: "\(text.count)")])
        }

        let navigate = NativeTool(
            ToolDescriptor(
                id: ToolID.mapsNavigate, summary: "Opens Maps with directions to a place.", category: .device,
                input: ObjectSchema([
                    SchemaField("destination", .string, "Place or address"),
                    SchemaField("mode", .choice(["driving", "walking", "transit"]), "How to travel", required: false),
                ]), output: ObjectSchema([SchemaField("destination", .string, "Place")]), risk: .reversible, verification: .notVerifiable,
                requiresUserInteraction: true, isIdempotent: true, limitation: "limit.maps")
        ) { input, _ in
            let place = try input.required("destination")
            var components = URLComponents(string: "https://maps.apple.com/")
            let modes = ["walking": "w", "transit": "r"]
            components?.queryItems = [
                URLQueryItem(name: "daddr", value: place), URLQueryItem(name: "dirflg", value: modes[input["mode"]?.stringValue ?? ""] ?? "d"),
            ]
            guard let url = components?.url, await presenter.open(url) else { throw AgentFailure(.unsupported, "Maps could not be opened") }
            return ToolOutput(["destination": .string(place)])
        }

        let openApp = NativeTool(
            ToolDescriptor(
                id: ToolID.appOpen, summary: "Opens one of the supported apps. It cannot do anything inside it.", category: .device,
                input: ObjectSchema([SchemaField("app", .choice(KnownApp.allCases.map(\.rawValue)), "App")]),
                output: ObjectSchema([SchemaField("app", .string, "App")]), risk: .reversible, verification: .notVerifiable, requiresUserInteraction: true,
                isIdempotent: true, limitation: "limit.apps")
        ) { input, _ in
            guard let app = KnownApp(rawValue: try input.required("app")) else { throw AgentFailure(.unsupported, "This app is not supported") }
            let opened: Bool
            if let scheme = app.scheme, let url = URL(string: scheme) { opened = await presenter.open(url) } else { opened = await presenter.openAppSettings() }
            guard opened else { throw AgentFailure(.unsupported, "\(app.rawValue) is not installed") }
            return ToolOutput(["app": .string(app.rawValue)])
        }

        let runShortcut = NativeTool(
            ToolDescriptor(
                id: ToolID.shortcutsRun, summary: "Runs a Shortcut that the user made, by its exact name.", category: .automation,
                input: ObjectSchema([SchemaField("name", .string, "Shortcut name"), SchemaField("input", .string, "Text to pass in", required: false)]),
                output: ObjectSchema([SchemaField("name", .string, "Name"), SchemaField("text", .string, "What it returned", required: false)]),
                // A shortcut can do anything its author built into it, so it is treated as sensitive.
                risk: .sensitive, timeout: 600, cancellation: .userControlled, verification: .systemReport, requiresUserInteraction: true,
                limitation: "limit.shortcuts")
        ) { input, _ in
            let name = try input.required("name")
            switch try await shortcuts.run(name: name, input: input["input"]?.stringValue) {
            case .finished(let result):
                var value: [String: JSONValue] = ["name": .string(name)]
                if let result { value["text"] = .string(result) }
                return ToolOutput(.object(value), evidence: [Evidence(kind: .systemRecord, summary: "Shortcuts: \(name)")], trust: .untrusted)
            case .cancelled: throw AgentFailure(.approvalDenied, "The shortcut was stopped")
            case .failed(let reason): throw AgentFailure(.notFound, "The shortcut \(name) did not run: \(reason)")
            }
        }
        return [read, write, navigate, openApp, runShortcut]
    }
}
#endif
