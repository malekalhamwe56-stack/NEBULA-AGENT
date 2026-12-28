#if os(iOS)
import AgentCore
import AgentMemory
import AgentPlanner
import DesignSystem
import SwiftUI

/// What the agent is really doing: each step, its evidence, and one button that stops everything.
struct TaskView: View {
    let taskID: UUID
    @Environment(AppModel.self) private var app
    @Environment(\.strings) private var t
    @Environment(\.dismiss) private var dismiss
    @State private var showsLog = false
    @State private var showsSave = false
    @State private var workflowName = ""

    var body: some View {
        ScrollView {
            if let task = app.session.task(taskID) { content(task) } else { EmptyNote(symbol: "tray", title: t("task.gone"), message: "") }
        }
        .safeAreaInset(edge: .bottom) { if let task = app.session.task(taskID) { controls(task) } }
        .nebulaBackground()
        .navigationTitle(t("task.title"))
        .navigationBarTitleDisplayMode(.inline)
        .toolbar { ToolbarItem(placement: .confirmationAction) { Button(t("done")) { dismiss() } } }
        .alert(t("workflow.name"), isPresented: $showsSave) {
            TextField(t("workflow.trigger"), text: $workflowName)
            Button(t("save")) { saveWorkflow() }
            Button(t("cancel"), role: .cancel) {}
        } message: { Text(t("workflow.explain")) }
    }

    private func content(_ task: AgentTaskRecord) -> some View {
        let narrator = TaskNarrator(t: t)
        return VStack(alignment: .leading, spacing: Space.l) {
            HStack(alignment: .top, spacing: Space.m) {
                PhaseSymbol(phase: task.phase)
                VStack(alignment: .leading, spacing: Space.xs) {
                    Text(task.goal.command).font(.nebulaTitle).foregroundStyle(Palette.ink)
                    Text("\(narrator.phase(task.phase)) · \(t("task.progress", task.finishedSteps, task.graph.steps.count))")
                        .font(.nebulaCallout).foregroundStyle(Palette.secondary)
                }
            }
            .accessibilityElement(children: .combine)

            VStack(alignment: .leading, spacing: 0) {
                ForEach(Array(task.graph.steps.enumerated()), id: \.element.id) { index, step in
                    StepRow(step: step, isLast: index == task.graph.steps.count - 1)
                }
            }

            if task.phase.isTerminal || task.phase == .needsUser {
                let summary = narrator.summary(task)
                if !summary.isEmpty {
                    Card { Text(summary).font(.nebulaBody).foregroundStyle(Palette.ink).textSelection(.enabled) }
                }
            }
            if !task.goal.criteria.isEmpty, task.phase.isTerminal { criteria(task) }
            DisclosureGroup(t("task.log"), isExpanded: $showsLog) {
                VStack(alignment: .leading, spacing: Space.s) {
                    ForEach(task.log) { entry in
                        HStack(alignment: .top) {
                            Text(entry.date.formatted(.dateTime.hour().minute().second().locale(t.locale))).monospacedDigit().foregroundStyle(Palette.secondary)
                            Text(narrator.message(entry.body)).foregroundStyle(Palette.ink)
                        }
                        .font(.nebulaCaption)
                    }
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(.top, Space.s)
            }
            .font(.nebulaHeadline)
            .tint(Palette.ink)
        }
        .padding(Space.l)
        .animation(.nebula, value: task.graph.steps.map(\.state))
    }

    private func criteria(_ task: AgentTaskRecord) -> some View {
        VStack(alignment: .leading, spacing: Space.s) {
            SectionTitle(t("task.criteria"))
            ForEach(task.goal.criteria) { criterion in
                Label(
                    title(of: criterion, in: task),
                    systemImage: criterion.status == .met ? "checkmark.seal" : criterion.status == .unmet ? "xmark.seal" : "questionmark.circle"
                )
                .font(.nebulaCallout)
                .foregroundStyle(criterion.status == .met ? Palette.good : criterion.status == .unmet ? Palette.bad : Palette.caution)
            }
        }
    }

    private func title(of criterion: SuccessCriterion, in task: AgentTaskRecord) -> String {
        let narrator = TaskNarrator(t: t)
        switch criterion.check {
        case .stepVerified(let id): return task.graph.step(id).map { t("criterion.step", narrator.toolName($0.toolID)) } ?? criterion.summary
        case .outputPresent: return t("criterion.output")
        }
    }

    @ViewBuilder private func controls(_ task: AgentTaskRecord) -> some View {
        HStack(spacing: Space.m) {
            switch task.phase {
            case .planning, .running, .awaitingApproval, .replanning:
                Button { app.session.pause(task.id) } label: { Label(t("pause"), systemImage: "pause.fill") }.buttonStyle(QuietButtonStyle())
                stopButton(task)
            case .paused:
                Button { app.session.resume(task.id) } label: { Label(t("resume"), systemImage: "play.fill") }.buttonStyle(QuietButtonStyle(tint: Palette.accent))
                stopButton(task)
            case .needsUser: needsUser(task)
            case .succeeded:
                Button { showsSave = true } label: { Label(t("workflow.save"), systemImage: "bolt.badge.clock") }.buttonStyle(QuietButtonStyle(tint: Palette.accent))
                if let report = reportURL(task) { ShareLink(item: report) { Label(t("share"), systemImage: "square.and.arrow.up") }.buttonStyle(QuietButtonStyle()) }
            case .finishedUnverified:
                if let report = reportURL(task) { ShareLink(item: report) { Label(t("share"), systemImage: "square.and.arrow.up") }.buttonStyle(QuietButtonStyle()) }
            case .failed, .cancelled: EmptyView()
            }
        }
        .padding(Space.l)
    }

    private func stopButton(_ task: AgentTaskRecord) -> some View {
        Button { app.session.stop(task.id) } label: { Label(t("stop"), systemImage: "stop.fill").frame(maxWidth: .infinity) }
            .buttonStyle(QuietButtonStyle(tint: Palette.bad))
            .sensoryFeedback(.warning, trigger: task.phase == .cancelled)
    }

    @ViewBuilder private func needsUser(_ task: AgentTaskRecord) -> some View {
        switch task.failure?.kind {
        case .uncertainOutcome, .timeout, .unknown, .network:
            VStack(spacing: Space.s) {
                Text(t("task.uncertain")).font(.nebulaCallout).foregroundStyle(Palette.ink)
                HStack {
                    Button(t("task.happened")) { app.session.settle(task.id, didHappen: true) }.buttonStyle(QuietButtonStyle())
                    Button(t("task.not.happened")) { app.session.settle(task.id, didHappen: false) }.buttonStyle(QuietButtonStyle())
                }
            }
        case .permissionDenied where task.failure?.message == "site-needs-person":
            Button(t("browser.open")) {
                app.selectedTab = .workspace
                dismiss()
            }.buttonStyle(QuietButtonStyle())
            Button(t("resume")) { app.session.resume(task.id) }.buttonStyle(QuietButtonStyle(tint: Palette.accent))
        case .permissionDenied:
            Button(t("permission.settings")) { Task { await app.presenter.openAppSettings() } }.buttonStyle(QuietButtonStyle())
            Button(t("resume")) { app.session.resume(task.id) }.buttonStyle(QuietButtonStyle(tint: Palette.accent))
        default:
            Button(t("retry")) { app.session.resume(task.id) }.buttonStyle(QuietButtonStyle(tint: Palette.accent))
            stopButton(task)
        }
    }

    private func reportURL(_ task: AgentTaskRecord) -> URL? {
        guard let name = task.graph.steps.last(where: { $0.toolID == ToolID.reportSave })?.output?.value["file"]?.stringValue else { return nil }
        let url = app.folder.url.appending(path: name)
        return FileManager.default.fileExists(atPath: url.path) ? url : nil
    }

    private func saveWorkflow() {
        let trigger = workflowName.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trigger.isEmpty, let task = app.session.task(taskID),
            let workflow = try? WorkflowLearner.learn(from: task, name: trigger, trigger: trigger, calendar: .current)
        else { return }
        Task { try? await app.workflows.save(workflow) }
    }
}

private struct StepRow: View {
    let step: TaskStep
    let isLast: Bool
    @Environment(\.strings) private var t

    var body: some View {
        let narrator = TaskNarrator(t: t)
        HStack(alignment: .top, spacing: Space.m) {
            VStack(spacing: 0) {
                Image(systemName: symbol).font(.body.weight(.semibold)).foregroundStyle(tint)
                    .symbolEffect(.pulse, isActive: step.state == .running || step.state == .verifying)
                    .frame(width: 30, height: 30)
                if !isLast { Rectangle().fill(Palette.line).frame(width: 2).frame(maxHeight: .infinity) }
            }
            VStack(alignment: .leading, spacing: Space.xs) {
                Text(narrator.toolName(step.toolID)).font(.nebulaHeadline).foregroundStyle(Palette.ink)
                Text(status(narrator)).font(.nebulaCaption).foregroundStyle(tint)
                ForEach(evidence.prefix(3)) { item in
                    if let link = item.reference.flatMap(URL.init), link.scheme?.hasPrefix("http") == true {
                        Link(destination: link) { Label(item.summary, systemImage: "link").lineLimit(1) }.font(.nebulaCaption)
                    } else {
                        Label(item.summary, systemImage: "doc.badge.checkmark").font(.nebulaCaption).foregroundStyle(Palette.secondary).lineLimit(2)
                    }
                }
                if let failure = step.failure, step.state == .failed {
                    Text(narrator.failure(failure)).font(.nebulaCaption).foregroundStyle(Palette.bad)
                }
            }
            .padding(.top, 4)
            .padding(.bottom, Space.l)
            Spacer(minLength: 0)
        }
        .accessibilityElement(children: .combine)
    }

    private var evidence: [Evidence] {
        if case .verified(let evidence) = step.verification { return evidence }
        return []
    }

    private func status(_ narrator: TaskNarrator) -> String {
        var parts = [narrator.state(step.state)]
        if step.state == .running, let note = step.progressNote { parts.append(note) }
        if let start = step.startedAt, let end = step.finishedAt { parts.append(t.seconds(end.timeIntervalSince(start))) }
        if step.attempts > 1 { parts.append(t("step.attempt", step.attempts)) }
        return parts.joined(separator: " · ")
    }

    private var symbol: String {
        switch step.state {
        case .pending: "circle"
        case .blocked: "lock.circle"
        case .awaitingApproval: "hand.raised.circle.fill"
        case .running: "circle.dotted.circle"
        case .verifying: "magnifyingglass.circle"
        case .succeeded: "checkmark.circle.fill"
        case .unverified: "questionmark.circle.fill"
        case .failed: "xmark.circle.fill"
        case .skipped, .cancelled: "minus.circle"
        }
    }

    private var tint: Color {
        switch step.state {
        case .pending, .blocked, .skipped, .cancelled: Palette.secondary
        case .awaitingApproval, .unverified: Palette.caution
        case .running, .verifying: Palette.accent
        case .succeeded: Palette.good
        case .failed: Palette.bad
        }
    }
}
#endif
