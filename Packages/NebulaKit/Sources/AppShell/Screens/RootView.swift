#if os(iOS)
import AgentCore
import AgentMemory
import DesignSystem
import SwiftUI

/// The whole interface. The app target only creates the model and shows this view.
public struct NebulaRootView: View {
    @Bindable private var app: AppModel
    @Environment(\.scenePhase) private var scenePhase

    public init(app: AppModel) { self.app = app }

    public var body: some View {
        let strings = app.settings.strings
        Group {
            if app.settings.values.hasFinishedOnboarding { MainView(app: app) } else { OnboardingView(app: app) }
        }
        .environment(app)
        .environment(\.strings, strings)
        .environment(\.locale, strings.locale)
        .environment(\.layoutDirection, strings.direction)
        .preferredColorScheme(app.settings.values.appearance.scheme)
        .tint(Palette.accent)
        .task { await app.start() }
        .onChange(of: scenePhase) { _, phase in app.scenePhaseChanged(phase) }
        .onOpenURL { app.open($0) }
    }
}

private struct MainView: View {
    @Bindable var app: AppModel
    @Environment(\.strings) private var t
    @State private var showsStorageProblem = false

    var body: some View {
        TabView(selection: $app.selectedTab) {
            Tab(t("tab.agent"), systemImage: "circle.hexagongrid.fill", value: AppTab.agent) { HomeView() }
            Tab(t("tab.tasks"), systemImage: "checklist", value: AppTab.tasks) { HistoryView() }
                .badge(app.session.activeTasks.count)
            Tab(t("tab.workspace"), systemImage: "safari", value: AppTab.workspace) { WorkspaceView() }
            Tab(t("tab.models"), systemImage: "cpu", value: AppTab.models) { ModelsView() }
            Tab(t("tab.settings"), systemImage: "gearshape", value: AppTab.settings) { SettingsView() }
        }
        .sheet(item: approval) { request in
            ApprovalSheet(request: request) { app.approvals.answer(request.id, approved: $0) }
                .interactiveDismissDisabled()
        }
        .sheet(item: focusedTask) { focus in
            NavigationStack { TaskView(taskID: focus.id) }
        }
        .sheet(isPresented: Binding(get: { app.session.pendingWorkflow != nil }, set: { if !$0 { app.session.dismissWorkflowInput() } })) {
            if let pending = app.session.pendingWorkflow { WorkflowInputSheet(workflow: pending.workflow, inputs: pending.inputs) }
        }
        .alert(t("startup.problem"), isPresented: $showsStorageProblem) {
            Button(t("done")) {}
        } message: { Text(t("startup.storage")) }
        .onChange(of: app.startupProblem, initial: true) { _, problem in showsStorageProblem = problem == "storage" }
    }

    private var approval: Binding<ApprovalRequest?> {
        Binding(get: { app.approvals.pending.first }, set: { _ in })
    }

    private struct Focus: Identifiable { let id: UUID }

    private var focusedTask: Binding<Focus?> {
        // The approval sheet always comes first, so a question is never hidden behind a task.
        Binding(
            get: { app.approvals.pending.isEmpty ? app.session.focusedTaskID.map(Focus.init) : nil },
            set: { if $0 == nil, app.approvals.pending.isEmpty { app.session.focusedTaskID = nil } })
    }
}

/// Shows the exact action before it happens.
struct ApprovalSheet: View {
    let request: ApprovalRequest
    let answer: (Bool) -> Void
    @Environment(\.strings) private var t

    var body: some View {
        let narrator = TaskNarrator(t: t)
        ScrollView {
            VStack(alignment: .leading, spacing: Space.l) {
                StatusPill(t("risk.\(name(request.tool.risk))"), symbol: "hand.raised", tint: request.tool.risk >= .sensitive ? Palette.bad : Palette.caution)
                Text(narrator.toolName(request.tool.id)).font(.nebulaDisplay).foregroundStyle(Palette.ink).accessibilityAddTraits(.isHeader)
                Text(t("approval.explain")).font(.nebulaCallout).foregroundStyle(Palette.secondary)
                let fields = narrator.fields(request.arguments, of: request.tool)
                if !fields.isEmpty {
                    Card {
                        VStack(alignment: .leading, spacing: Space.m) {
                            ForEach(Array(fields.enumerated()), id: \.offset) { index, field in
                                if index > 0 { Divider().overlay(Palette.line) }
                                VStack(alignment: .leading, spacing: Space.xs) {
                                    Text(field.label).font(.nebulaCaption).foregroundStyle(Palette.secondary)
                                    Text(field.value).font(.nebulaBody).foregroundStyle(Palette.ink).textSelection(.enabled)
                                }
                                .accessibilityElement(children: .combine)
                            }
                        }
                    }
                }
                if request.containsUntrustedContent {
                    Label(t("approval.untrusted"), systemImage: "exclamationmark.shield").font(.nebulaCallout).foregroundStyle(Palette.caution)
                }
                if let key = request.tool.limitation, let note = t.optional(key) {
                    Label(note, systemImage: "info.circle").font(.nebulaCallout).foregroundStyle(Palette.secondary)
                }
            }
            .padding(Space.xl)
        }
        .safeAreaInset(edge: .bottom) {
            VStack(spacing: Space.s) {
                Button(t("approval.allow")) { answer(true) }.buttonStyle(PrimaryButtonStyle())
                Button(t("approval.deny"), role: .cancel) { answer(false) }.buttonStyle(QuietButtonStyle()).frame(maxWidth: .infinity)
            }
            .padding(Space.l)
            .background(.bar)
        }
        .nebulaBackground()
        .presentationDetents([.medium, .large])
        .sensoryFeedback(.warning, trigger: request.id)
    }

    private func name(_ risk: RiskLevel) -> String {
        switch risk {
        case .readOnly: "readOnly"
        case .reversible: "reversible"
        case .externalCommunication: "external"
        case .sensitive: "sensitive"
        }
    }
}
#endif
