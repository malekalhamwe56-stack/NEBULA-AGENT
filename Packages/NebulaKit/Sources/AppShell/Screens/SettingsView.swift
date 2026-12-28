#if os(iOS)
import ActionRegistry
import AgentCore
import AgentMemory
import DesignSystem
import ModelRuntime
import Observability
import SwiftUI
import UniformTypeIdentifiers

struct SettingsView: View {
    @Environment(AppModel.self) private var app
    @Environment(\.strings) private var t
    @State private var token = ""
    @State private var hasToken = false

    var body: some View {
        @Bindable var settings = app.settings
        NavigationStack {
            Form {
                Section {
                    NavigationLink { MemoryView() } label: { Label(t("memory.title"), systemImage: "brain") }
                    NavigationLink { CapabilitiesView() } label: { Label(t("capabilities.title"), systemImage: "checklist.checked") }
                    NavigationLink { PerformanceView() } label: { Label(t("performance.title"), systemImage: "speedometer") }
                }
                Section(t("settings.general")) {
                    Picker(t("settings.language"), selection: $settings.values.language) {
                        Text(t("settings.language.system")).tag(AppLanguage.system)
                        Text("العربية").tag(AppLanguage.arabic)
                        Text("English").tag(AppLanguage.english)
                    }
                    Picker(t("settings.appearance"), selection: $settings.values.appearance) {
                        ForEach(Appearance.allCases, id: \.self) { Text(t("appearance.\($0.rawValue)")).tag($0) }
                    }
                }
                Section {
                    Toggle(t("settings.speak"), isOn: $settings.values.speaksAnswers)
                    Toggle(t("settings.bargein"), isOn: $settings.values.allowsBargeIn)
                    Toggle(t("settings.server"), isOn: $settings.values.allowsServerSpeech)
                } header: { Text(t("settings.voice")) } footer: { Text(t("settings.voice.text")) }
                Section {
                    Toggle(t("settings.confirm"), isOn: $settings.values.confirmsReversible)
                } header: { Text(t("settings.approval")) } footer: { Text(t("settings.approval.text")) }
                Section {
                    if hasToken {
                        Button(t("settings.token.remove"), role: .destructive) { saveToken(nil) }
                    } else {
                        SecureField("hf_…", text: $token).textContentType(.password)
                        Button(t("save")) { saveToken(token) }.disabled(token.isEmpty)
                    }
                } header: { Text(t("settings.token")) } footer: { Text(t("settings.token.text")) }
                Section(t("settings.about")) {
                    LabeledContent(t("settings.version"), value: version)
                    Text(t("settings.privacy.text")).font(.nebulaCaption).foregroundStyle(Palette.secondary)
                }
            }
            .scrollContentBackground(.hidden)
            .nebulaBackground()
            .navigationTitle(t("tab.settings"))
            .onAppear { hasToken = settings.hasToken }
            .onChange(of: settings.values) { app.applyVoiceSettings() }
        }
    }

    private var version: String {
        let info = Bundle.main.infoDictionary
        return "\(info?["CFBundleShortVersionString"] as? String ?? "—") (\(info?["CFBundleVersion"] as? String ?? "—"))"
    }

    private func saveToken(_ value: String?) {
        try? app.settings.setToken(value)
        token = ""
        hasToken = app.settings.hasToken
    }
}

struct MemoryView: View {
    @Environment(AppModel.self) private var app
    @Environment(\.strings) private var t
    @State private var items: [MemoryItem] = []
    @State private var draft = ""
    @State private var editing: MemoryItem?
    @State private var editText = ""
    @State private var problem: String?
    @State private var export: ExportFile?
    @State private var showsImport = false
    @State private var asksDelete = false

    private struct ExportFile: Identifiable {
        let url: URL
        var id: URL { url }
    }

    var body: some View {
        @Bindable var settings = app.settings
        List {
            Section {
                TextField(t("memory.placeholder"), text: $draft, axis: .vertical)
                Button(t("memory.add")) { add() }.disabled(draft.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                if let problem { Text(problem).font(.nebulaCallout).foregroundStyle(Palette.bad) }
            } footer: { Text(t("memory.text")) }
            Section {
                Toggle(t("memory.semantic"), isOn: $settings.values.semanticMemory)
                    .onChange(of: settings.values.semanticMemory) { _, isOn in
                        Task {
                            await app.embedder.setEnabled(isOn)
                            if isOn, await app.embedder.requestAssets().isEmpty {
                                settings.values.semanticMemory = false
                                problem = t("memory.semantic.unavailable")
                            }
                        }
                    }
            } footer: { Text(t("memory.semantic.text")) }
            Section(t("memory.saved", items.count)) {
                ForEach(items) { item in
                    Button {
                        editText = item.text
                        editing = item
                    } label: {
                        VStack(alignment: .leading, spacing: 2) {
                            Text(item.text).foregroundStyle(Palette.ink)
                            Text(item.updatedAt.formatted(.dateTime.day().month().year().locale(t.locale))).font(.nebulaCaption).foregroundStyle(Palette.secondary)
                        }
                    }
                }
                .onDelete { offsets in
                    let ids = offsets.map { items[$0].id }
                    Task {
                        for id in ids { try? await app.memory.delete(id) }
                        await load()
                    }
                }
            }
        }
        .scrollContentBackground(.hidden)
        .nebulaBackground()
        .navigationTitle(t("memory.title"))
        .toolbar {
            Menu {
                Button(t("memory.export"), systemImage: "square.and.arrow.up") { Task { await prepareExport() } }
                Button(t("memory.import"), systemImage: "square.and.arrow.down") { showsImport = true }
                Button(t("memory.delete.all"), systemImage: "trash", role: .destructive) { asksDelete = true }
            } label: { Image(systemName: "ellipsis.circle") }
                .accessibilityLabel(t("more"))
        }
        .task { await load() }
        .sheet(item: $export) { file in
            VStack(spacing: Space.l) {
                Text(t("memory.export")).font(.nebulaTitle)
                ShareLink(item: file.url) { Label(t("share"), systemImage: "square.and.arrow.up") }.buttonStyle(PrimaryButtonStyle())
            }
            .padding(Space.xl)
            .presentationDetents([.height(180)])
        }
        .fileImporter(isPresented: $showsImport, allowedContentTypes: [.json]) { result in
            guard case .success(let url) = result else { return }
            Task { await importFile(url) }
        }
        .confirmationDialog(t("memory.delete.question"), isPresented: $asksDelete, titleVisibility: .visible) {
            Button(t("memory.delete.all"), role: .destructive) {
                Task {
                    try? await app.memory.deleteAll()
                    await load()
                }
            }
        }
        .alert(t("memory.edit"), isPresented: Binding(get: { editing != nil }, set: { if !$0 { editing = nil } })) {
            TextField(t("memory.edit"), text: $editText)
            Button(t("save")) { saveEdit() }
            Button(t("cancel"), role: .cancel) {}
        }
    }

    private func load() async { items = (try? await app.memory.all()) ?? [] }

    private func add() {
        let text = draft
        attempt {
            try await app.memory.remember(text, kind: .fact)
            draft = ""
        }
    }

    private func saveEdit() {
        guard let id = editing?.id else { return }
        let text = editText
        attempt { try await app.memory.edit(id, text: text) }
    }

    private func attempt(_ work: @escaping @MainActor () async throws -> Void) {
        problem = nil
        Task {
            do { try await work() } catch let MemoryError.sensitive(finding) { problem = t("memory.refused.\(finding.rawValue)") } catch { problem = t("failure.unknown") }
            await load()
        }
    }

    private func prepareExport() async {
        guard let data = try? await app.memory.export() else { return }
        let url = URL.temporaryDirectory.appending(path: "Nebula-memory.json")
        guard (try? data.write(to: url, options: .atomic)) != nil else { return }
        export = ExportFile(url: url)
    }

    private func importFile(_ url: URL) async {
        let scoped = url.startAccessingSecurityScopedResource()
        defer { if scoped { url.stopAccessingSecurityScopedResource() } }
        do { try await app.memory.importing(Data(contentsOf: url)) } catch { problem = t("memory.import.failed") }
        await load()
    }
}

/// What the agent can do on this phone right now, what each action needs, and what iOS forbids.
struct CapabilitiesView: View {
    @Environment(AppModel.self) private var app
    @Environment(\.strings) private var t
    @State private var capabilities: [Capability] = []
    @State private var statuses: [PermissionKind: PermissionStatus] = [:]
    @State private var disabled: Set<String> = []

    private let requestable: [PermissionKind] = [.calendars, .reminders, .contacts, .microphone, .speechRecognition]

    var body: some View {
        List {
            Section {
                ForEach(requestable, id: \.self) { permission in
                    HStack {
                        Text(t("permission.\(permission.rawValue)"))
                        Spacer()
                        permissionControl(permission)
                    }
                }
            } header: { Text(t("capabilities.permissions")) } footer: { Text(t("capabilities.permissions.text")) }
            ForEach(skills, id: \.self) { skill in
                Section {
                    Toggle(
                        t("skill.\(skill)"),
                        isOn: Binding(get: { !disabled.contains(skill) }, set: { setSkill(skill, enabled: $0) })
                    ).font(.nebulaHeadline)
                    ForEach(capabilities.filter { $0.skillID == skill }) { capability in
                        NavigationLink { CapabilityDetail(capability: capability) } label: { row(capability) }
                    }
                }
            }
            Section(t("capabilities.impossible")) {
                ForEach(["controlOtherApps", "readOtherAppMessages", "toggleSystemSettings", "backgroundScreenshots", "silentSending", "purchases", "timers"], id: \.self) { key in
                    VStack(alignment: .leading, spacing: Space.xs) {
                        Text(t("unsupported.\(key)")).font(.nebulaCallout).foregroundStyle(Palette.ink)
                        Label(t("unsupported.\(key).instead"), systemImage: "arrow.turn.down.right").font(.nebulaCaption).foregroundStyle(Palette.slate)
                    }
                }
            }
        }
        .scrollContentBackground(.hidden)
        .nebulaBackground()
        .navigationTitle(t("capabilities.title"))
        .task { await load() }
    }

    private var skills: [String] { capabilities.map(\.skillID).reduce(into: []) { if !$0.contains($1) { $0.append($1) } } }

    @ViewBuilder private func permissionControl(_ permission: PermissionKind) -> some View {
        switch statuses[permission] {
        case .granted, .limited, .askedByIOS: StatusPill(t("permission.granted"), symbol: "checkmark", tint: Palette.good)
        case .denied, .restricted: Button(t("permission.settings")) { Task { await app.presenter.openAppSettings() } }.font(.nebulaCallout)
        case .notDetermined, nil:
            Button(t("permission.ask")) {
                Task {
                    _ = await app.permissions.request(permission)
                    await load()
                }
            }.font(.nebulaCallout)
        }
    }

    private func row(_ capability: Capability) -> some View {
        HStack {
            Text(TaskNarrator(t: t).toolName(capability.descriptor.id)).font(.nebulaCallout)
            Spacer()
            switch capability.availability {
            case .ready: Image(systemName: "checkmark.circle.fill").foregroundStyle(Palette.good).accessibilityLabel(t("availability.ready"))
            case .needsPermission: Image(systemName: "questionmark.circle").foregroundStyle(Palette.caution).accessibilityLabel(t("availability.permission"))
            case .blocked: Image(systemName: "xmark.circle.fill").foregroundStyle(Palette.bad).accessibilityLabel(t("availability.blocked"))
            case .disabled: Image(systemName: "minus.circle").foregroundStyle(Palette.secondary).accessibilityLabel(t("availability.disabled"))
            }
        }
    }

    private func setSkill(_ id: String, enabled: Bool) {
        if enabled { disabled.remove(id) } else { disabled.insert(id) }
        app.settings.values.disabledSkills = disabled
        Task {
            await app.registry.setSkill(id, enabled: enabled)
            await load()
        }
    }

    private func load() async {
        for permission in requestable { statuses[permission] = await app.permissions.status(of: permission) }
        capabilities = await app.registry.capabilities(permissions: app.permissions)
        disabled = await app.registry.disabledSkillIDs()
    }
}

private struct CapabilityDetail: View {
    let capability: Capability
    @Environment(\.strings) private var t

    var body: some View {
        let tool = capability.descriptor
        List {
            Section {
                LabeledContent(t("inspector.id"), value: "\(tool.id) · v\(tool.version)")
                LabeledContent(t("inspector.risk"), value: t("risk.\(riskKey(tool.risk))"))
                LabeledContent(t("inspector.approval"), value: t(tool.isConfirmedBySystem ? "inspector.by.system" : tool.risk.alwaysNeedsApproval ? "inspector.always" : "inspector.optional"))
                LabeledContent(t("inspector.verification"), value: t("verification.\(tool.verification.rawValue)"))
                LabeledContent(t("inspector.timeout"), value: t.seconds(tool.timeout))
                LabeledContent(t("inspector.cancellation"), value: t("cancellation.\(tool.cancellation.rawValue)"))
                LabeledContent(t("inspector.interaction"), value: t(tool.requiresUserInteraction ? "yes" : "no"))
                LabeledContent(t("inspector.permissions"), value: tool.permissions.isEmpty ? "—" : tool.permissions.map { t("permission.\($0.rawValue)") }.joined(separator: " · "))
                LabeledContent(t("inspector.platform"), value: tool.platforms.joined(separator: ", "))
            }
            if let key = tool.limitation, let note = t.optional(key) { Section(t("inspector.limit")) { Text(note) } }
            schema("inspector.input", tool.input)
            schema("inspector.output", tool.output)
        }
        .scrollContentBackground(.hidden)
        .nebulaBackground()
        .navigationTitle(TaskNarrator(t: t).toolName(tool.id))
        .navigationBarTitleDisplayMode(.inline)
    }

    private func schema(_ title: String, _ schema: ObjectSchema) -> some View {
        Section(t(title)) {
            if schema.fields.isEmpty { Text("—").foregroundStyle(Palette.secondary) }
            ForEach(schema.fields, id: \.name) { field in
                LabeledContent("\(field.name)\(field.isRequired ? "" : "?")", value: field.type.jsonSchema["type"]?.stringValue ?? "any").font(.callout.monospaced())
                    .environment(\.layoutDirection, .leftToRight)
            }
        }
    }

    private func riskKey(_ risk: RiskLevel) -> String {
        switch risk {
        case .readOnly: "readOnly"
        case .reversible: "reversible"
        case .externalCommunication: "external"
        case .sensitive: "sensitive"
        }
    }
}

/// Only numbers measured on this phone since the app started.
struct PerformanceView: View {
    @Environment(AppModel.self) private var app
    @Environment(\.strings) private var t
    @State private var resources = ResourceSnapshot()
    @State private var generations: [GenerationMetrics] = []
    @State private var loads: [String: TimeInterval] = [:]
    @State private var tools: [String: ToolStatistics] = [:]
    @State private var durations: [TimeInterval] = []
    @State private var status = ModelRuntime.Status()

    var body: some View {
        List {
            Section(t("performance.now")) {
                ValueRow(label: t("metric.footprint"), value: resources.footprint.map(t.bytes) ?? "—")
                ValueRow(label: t("metric.available"), value: resources.availableMemory.map(t.bytes) ?? "—")
                ValueRow(label: t("metric.thermal"), value: t("thermal.\(resources.thermal.name)"))
                ValueRow(label: t("metric.battery"), value: resources.battery.map { $0.formatted(.percent.precision(.fractionLength(0)).locale(t.locale)) } ?? "—")
                ValueRow(label: t("metric.loaded"), value: status.loadedModelID ?? "—")
            }
            Section(t("performance.answers")) {
                if generations.isEmpty { Text(t("performance.empty")).foregroundStyle(Palette.secondary) }
                ForEach(generations.suffix(8).reversed()) { run in
                    VStack(alignment: .leading, spacing: Space.xs) {
                        Text(run.modelID).font(.nebulaCaption).foregroundStyle(Palette.secondary)
                        Text(t("performance.run", t.seconds(run.timeToFirstToken), t.number(run.tokensPerSecond), run.promptTokens, run.generatedTokens)).font(.nebulaCallout).monospacedDigit()
                    }
                }
            }
            if !loads.isEmpty {
                Section(t("performance.loads")) { ForEach(loads.sorted { $0.key < $1.key }, id: \.key) { ValueRow(label: $0.key, value: t.seconds($0.value)) } }
            }
            if !tools.isEmpty {
                Section(t("performance.tools")) {
                    ForEach(tools.sorted { $0.key < $1.key }, id: \.key) { id, statistics in
                        ValueRow(label: TaskNarrator(t: t).toolName(id), value: t("performance.tool", statistics.runs, statistics.failures, t.seconds(statistics.averageDuration)))
                    }
                    if !durations.isEmpty { ValueRow(label: t("metric.task"), value: t.seconds(durations.reduce(0, +) / Double(durations.count))) }
                }
            }
            Text(t("performance.note")).font(.nebulaCaption).foregroundStyle(Palette.secondary).listRowBackground(Color.clear)
        }
        .scrollContentBackground(.hidden)
        .nebulaBackground()
        .navigationTitle(t("performance.title"))
        .task {
            while !Task.isCancelled {
                resources = await app.monitor.snapshot()
                generations = await app.metrics.generations
                loads = await app.metrics.loadTimes
                tools = await app.metrics.tools
                durations = await app.metrics.taskDurations
                status = await app.runtime.status
                try? await Task.sleep(for: .seconds(2))
            }
        }
    }
}
#endif
