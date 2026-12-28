#if os(iOS)
import AgentCore
import AgentMemory
import AgentPlanner
import DesignSystem
import SwiftUI

struct WorkflowsView: View {
    @Environment(AppModel.self) private var app
    @Environment(\.strings) private var t
    @State private var workflows: [Workflow] = []
    @State private var editing: Workflow?

    var body: some View {
        ScrollView {
            VStack(spacing: Space.m) {
                if workflows.isEmpty {
                    EmptyNote(symbol: "bolt.badge.clock", title: t("workflow.empty"), message: t("workflow.empty.text"))
                }
                ForEach(workflows) { workflow in row(workflow) }
                Button { editing = Workflow(name: "", triggers: [""], steps: []) } label: { Label(t("workflow.new"), systemImage: "plus") }
                    .buttonStyle(QuietButtonStyle(tint: Palette.accent))
                Text(t("workflow.limit")).font(.nebulaCaption).foregroundStyle(Palette.secondary).multilineTextAlignment(.center)
            }
            .padding(Space.l)
        }
        .task { await load() }
        .sheet(item: $editing, onDismiss: { Task { await load() } }) { workflow in WorkflowEditor(workflow: workflow) }
    }

    private func row(_ workflow: Workflow) -> some View {
        Card(padding: Space.m) {
            HStack {
                Button { editing = workflow } label: {
                    VStack(alignment: .leading, spacing: Space.xs) {
                        Text(workflow.name).font(.nebulaHeadline).foregroundStyle(Palette.ink)
                        Text(t("workflow.steps", workflow.steps.count)).font(.nebulaCaption).foregroundStyle(Palette.secondary)
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)
                }
                .buttonStyle(.plain)
                Button {
                    app.selectedTab = .agent
                    Task { await app.session.run(workflow) }
                } label: { Image(systemName: "play.fill").frame(width: 44, height: 44) }
                    .foregroundStyle(Palette.accent)
                    .disabled(!workflow.isEnabled)
                    .accessibilityLabel(t("workflow.run", workflow.name))
                Toggle(
                    workflow.name,
                    isOn: Binding(
                        get: { workflow.isEnabled },
                        set: { enabled in
                            var changed = workflow
                            changed.isEnabled = enabled
                            Task {
                                try? await app.workflows.save(changed)
                                await load()
                            }
                        })
                ).labelsHidden()
            }
        }
    }

    private func load() async { workflows = (try? await app.workflows.all()) ?? [] }
}

/// Trigger, conditions, steps and what each step may do. Test mode checks a workflow without running it.
struct WorkflowEditor: View {
    @State var workflow: Workflow
    @Environment(AppModel.self) private var app
    @Environment(\.strings) private var t
    @Environment(\.dismiss) private var dismiss
    @State private var tools: [ToolDescriptor] = []
    @State private var report: [String]?
    @State private var isTesting = false

    var body: some View {
        NavigationStack {
            Form {
                Section(t("workflow.trigger")) {
                    TextField(t("workflow.trigger.example"), text: $workflow.triggers[0])
                    Toggle(t("workflow.enabled"), isOn: $workflow.isEnabled)
                }
                Section(t("workflow.conditions")) {
                    Toggle(t("condition.online"), isOn: condition(.online))
                    Toggle(t("condition.weekdays"), isOn: condition(.weekdays([2, 3, 4, 5, 6])))
                    Toggle(t("condition.morning"), isOn: condition(.hours(from: 5, to: 12)))
                }
                Section(t("workflow.sequence")) {
                    ForEach($workflow.steps) { $step in StepEditor(step: $step, tool: tools.first { $0.id == step.toolID }) }
                        .onDelete { workflow.steps.remove(atOffsets: $0) }
                        .onMove { workflow.steps.move(fromOffsets: $0, toOffset: $1) }
                    Menu(t("workflow.add.step")) {
                        ForEach(tools) { tool in Button(TaskNarrator(t: t).toolName(tool.id)) { add(tool) } }
                    }
                }
                Section(t("workflow.test")) {
                    Button(t("workflow.test.run")) { Task { await test() } }.disabled(workflow.steps.isEmpty || isTesting)
                    ForEach(report ?? [], id: \.self) { Text($0).font(.nebulaCallout) }
                    Text(t("workflow.test.text")).font(.nebulaCaption).foregroundStyle(Palette.secondary)
                }
                if !workflow.name.isEmpty {
                    Button(t("delete"), role: .destructive) {
                        Task {
                            try? await app.workflows.delete(workflow.id)
                            dismiss()
                        }
                    }
                }
            }
            .scrollContentBackground(.hidden)
            .nebulaBackground()
            .navigationTitle(t(workflow.name.isEmpty ? "workflow.new" : "workflow.edit"))
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button(t("cancel")) { dismiss() } }
                ToolbarItem(placement: .confirmationAction) { Button(t("save")) { save() }.disabled(!canSave) }
            }
            .task { tools = await app.registry.descriptors() }
        }
    }

    private var trigger: String { workflow.triggers[0].trimmingCharacters(in: .whitespacesAndNewlines) }
    private var canSave: Bool { !trigger.isEmpty && !workflow.steps.isEmpty }

    private func condition(_ value: Workflow.Condition) -> Binding<Bool> {
        Binding(
            get: { workflow.conditions.contains(value) },
            set: { isOn in if isOn { workflow.conditions.append(value) } else { workflow.conditions.removeAll { $0 == value } } })
    }

    private func add(_ tool: ToolDescriptor) {
        var arguments: [String: JSONValue] = [:]
        for field in tool.input.fields where field.isRequired {
            switch field.type {
            case .dateTime: arguments[field.name] = ["$date": "today"]
            case .integer(let range): arguments[field.name] = .int(range?.lowerBound ?? 1)
            case .boolean: arguments[field.name] = false
            case .choice(let options): arguments[field.name] = .string(options.first ?? "")
            default: arguments[field.name] = ""
            }
        }
        let number = (workflow.steps.compactMap { Int($0.id.dropFirst()) }.max() ?? 0) + 1
        workflow.steps.append(.init(id: "s\(number)", toolID: tool.id, arguments: .object(arguments), dependsOn: workflow.steps.last.map { [$0.id] } ?? []))
    }

    /// Order in the list is the order of running.
    private func ordered() -> Workflow {
        var result = workflow
        for index in result.steps.indices { result.steps[index].dependsOn = index > 0 ? [result.steps[index - 1].id] : [] }
        result.name = trigger
        result.triggers = [trigger]
        return result
    }

    /// Checks inputs, permissions and conditions. Nothing is executed.
    private func test() async {
        isTesting = true
        defer { isTesting = false }
        let narrator = TaskNarrator(t: t)
        var lines: [String] = []
        for condition in workflow.unmetConditions(now: Date(), calendar: .current, isOnline: app.isOnline) {
            lines.append("⚠︎ " + t("workflow.test.condition", name(of: condition)))
        }
        do {
            let graph = try ordered().makeGraph(inputs: [:], now: Date(), calendar: .current)
            for step in graph.steps {
                let name = narrator.toolName(step.toolID)
                guard let tool = tools.first(where: { $0.id == step.toolID }) else {
                    lines.append("✕ \(name): \(t("failure.unsupported"))")
                    continue
                }
                do { try tool.input.validate(step.arguments) } catch {
                    lines.append("✕ \(name): \(error)")
                    continue
                }
                var notes: [String] = []
                for permission in tool.permissions where await !app.permissions.status(of: permission).allowsUse { notes.append(t("permission.\(permission.rawValue)")) }
                if tool.risk.alwaysNeedsApproval { notes.append(t("workflow.test.approval")) }
                lines.append("✓ \(name)" + (notes.isEmpty ? "" : " — \(notes.joined(separator: " · "))"))
            }
        } catch { lines.append("✕ \(error)") }
        report = lines
    }

    private func name(of condition: Workflow.Condition) -> String {
        switch condition {
        case .online: t("condition.online")
        case .weekdays: t("condition.weekdays")
        case .hours: t("condition.morning")
        }
    }

    private func save() {
        let result = ordered()
        Task {
            try? await app.workflows.save(result)
            dismiss()
        }
    }
}

private struct StepEditor: View {
    @Binding var step: Workflow.Step
    let tool: ToolDescriptor?
    @Environment(\.strings) private var t

    var body: some View {
        DisclosureGroup {
            ForEach(tool?.input.fields ?? [], id: \.name) { field in editor(field) }
            if let tool {
                Label(t("risk.\(tool.risk.alwaysNeedsApproval ? "external" : tool.risk == .readOnly ? "readOnly" : "reversible")"), systemImage: "hand.raised")
                    .font(.nebulaCaption).foregroundStyle(Palette.secondary)
            }
        } label: { Text(TaskNarrator(t: t).toolName(step.toolID)) }
    }

    @ViewBuilder private func editor(_ field: SchemaField) -> some View {
        let label = t.optional("field.\(field.name)") ?? field.name
        switch field.type {
        case .boolean:
            Toggle(label, isOn: Binding(get: { step.arguments[field.name]?.boolValue ?? false }, set: { set(field.name, .bool($0)) }))
        case .integer(let range):
            Stepper(
                "\(label): \(step.arguments[field.name]?.intValue ?? 0)",
                value: Binding(get: { step.arguments[field.name]?.intValue ?? range?.lowerBound ?? 0 }, set: { set(field.name, .int($0)) }), in: range ?? 0...10_000)
        case .choice(let options):
            Picker(label, selection: Binding(get: { step.arguments[field.name]?.stringValue ?? "" }, set: { set(field.name, .string($0)) })) {
                ForEach(options, id: \.self) { Text($0).tag($0) }
            }
        case .dateTime:
            LabeledContent(label, value: t("today"))
        case .string, .url:
            if step.arguments[field.name]?.objectValue != nil {
                LabeledContent(label, value: t("workflow.from.step"))
            } else {
                TextField(label, text: Binding(get: { step.arguments[field.name]?.stringValue ?? "" }, set: { set(field.name, $0.isEmpty && !field.isRequired ? nil : .string($0)) }))
            }
        default: LabeledContent(label, value: "—")
        }
    }

    private func set(_ name: String, _ value: JSONValue?) {
        var object = step.arguments.objectValue ?? [:]
        object[name] = value
        step.arguments = .object(object)
    }
}

struct WorkflowInputSheet: View {
    let workflow: Workflow
    let inputs: [Workflow.Input]
    @Environment(AppModel.self) private var app
    @Environment(\.strings) private var t
    @State private var values: [String: String] = [:]

    var body: some View {
        NavigationStack {
            Form {
                ForEach(inputs) { input in
                    TextField(input.prompt, text: Binding(get: { values[input.id] ?? "" }, set: { values[input.id] = $0 }))
                }
            }
            .navigationTitle(workflow.name)
            .toolbar {
                ToolbarItem(placement: .confirmationAction) {
                    Button(t("run")) { Task { await app.session.run(workflow, inputs: values) } }
                        .disabled(inputs.contains { values[$0.id, default: ""].isEmpty })
                }
            }
        }
        .presentationDetents([.medium])
    }
}
#endif
