#if os(iOS)
import AgentCore
import AgentMemory
import DesignSystem
import ModelRuntime
import SwiftUI
import VoiceEngine

struct HomeView: View {
    @Environment(AppModel.self) private var app
    @Environment(\.strings) private var t

    var body: some View {
        @Bindable var app = app
        NavigationStack {
            Group {
                if app.session.conversation.messages.isEmpty { StartView(openVoice: { app.showsVoice = true }) } else { ConversationView() }
            }
            .safeAreaInset(edge: .bottom) { CommandBar(openVoice: { app.showsVoice = true }) }
            .nebulaBackground()
            .toolbar { toolbar }
            .navigationBarTitleDisplayMode(.inline)
            .fullScreenCover(isPresented: $app.showsVoice) { VoiceView() }
        }
    }

    @ToolbarContentBuilder private var toolbar: some ToolbarContent {
        ToolbarItem(placement: .topBarLeading) {
            Button {
                app.session.setPrivate(!app.settings.isPrivate)
            } label: {
                Image(systemName: app.settings.isPrivate ? "eye.slash.fill" : "eye.slash")
            }
            .tint(app.settings.isPrivate ? Palette.accent : Palette.secondary)
            .accessibilityLabel(t("private.toggle"))
            .accessibilityValue(t(app.settings.isPrivate ? "yes" : "no"))
        }
        ToolbarItem(placement: .principal) { StatusLine() }
        ToolbarItem(placement: .topBarTrailing) {
            Button { app.session.newConversation() } label: { Image(systemName: "square.and.pencil") }
                .disabled(app.session.conversation.messages.isEmpty)
                .accessibilityLabel(t("conversation.new"))
        }
    }
}

/// Which model would answer, and whether the phone is online.
private struct StatusLine: View {
    @Environment(AppModel.self) private var app
    @Environment(\.strings) private var t

    var body: some View {
        Button { app.selectedTab = .models } label: {
            HStack(spacing: 6) {
                Image(systemName: app.isOnline ? "wifi" : "wifi.slash").foregroundStyle(app.isOnline ? Palette.slate : Palette.caution)
                Text(modelName).lineLimit(1).foregroundStyle(Palette.ink)
            }
            .font(.nebulaCaption)
            .frame(minHeight: 44)
            .contentShape(.rect)
        }
        .accessibilityLabel("\(t("home.model")): \(modelName). \(t(app.isOnline ? "online" : "offline"))")
    }

    private var modelName: String {
        if let route = app.models.lastRoute { return route.model.name }
        if let first = app.models.installed.last { return first.name }
        return app.models.systemStatus == .available && app.settings.values.usesSystemModel ? ModelCatalog.system.name : t("home.no.model")
    }
}

private struct StartView: View {
    let openVoice: () -> Void
    @Environment(AppModel.self) private var app
    @Environment(\.strings) private var t
    @Environment(\.dynamicTypeSize) private var typeSize

    var body: some View {
        ScrollView {
            VStack(spacing: Space.xl) {
                Button(action: openVoice) {
                    OrbView(energy: app.session.isBusy ? 0.45 : 0.12, heat: app.session.isBusy ? 0.8 : 0.25)
                        .frame(maxWidth: typeSize.isAccessibilitySize ? 180 : 270)
                }
                .buttonStyle(.plain)
                .accessibilityLabel(t("voice.open"))
                .padding(.top, Space.s)

                VStack(spacing: Space.xs) {
                    Text(t(app.settings.isPrivate ? "private.title" : greeting)).font(.nebulaDisplay).foregroundStyle(Palette.ink)
                        .accessibilityAddTraits(.isHeader)
                    Text(t(app.settings.isPrivate ? "private.text" : "home.subtitle")).font(.nebulaBody).foregroundStyle(Palette.secondary)
                }
                .multilineTextAlignment(.center)

                if !app.session.activeTasks.isEmpty {
                    VStack(spacing: Space.s) {
                        SectionTitle(t("home.active"))
                        ForEach(app.session.activeTasks.prefix(3)) { TaskRow(task: $0) }
                    }
                }
                suggestions
                if app.session.activeTasks.isEmpty, !recent.isEmpty {
                    VStack(spacing: Space.s) {
                        SectionTitle(t("home.recent"))
                        ForEach(recent) { TaskRow(task: $0) }
                    }
                }
            }
            .padding(.horizontal, Space.l)
            .padding(.bottom, Space.l)
        }
    }

    private var recent: [AgentTaskRecord] { Array(app.session.tasks.filter(\.phase.isTerminal).prefix(3)) }

    private var greeting: String {
        switch Calendar.current.component(.hour, from: Date()) {
        case 5..<12: "home.morning"
        case 12..<18: "home.afternoon"
        default: "home.evening"
        }
    }

    private var suggestions: some View {
        FlowLayout {
            ForEach(1...4, id: \.self) { index in
                Button { app.session.send(t("suggestion.\(index)")) } label: {
                    // The padding belongs to the label, so the whole capsule reacts to a finger.
                    Text(t("suggestion.\(index)"))
                        .font(.nebulaCallout)
                        .foregroundStyle(Palette.ink)
                        .multilineTextAlignment(.leading)
                        .padding(.horizontal, Space.l)
                        .padding(.vertical, Space.s)
                        .frame(minHeight: 44)
                        .background(Palette.surface, in: .capsule)
                        .overlay { Capsule().strokeBorder(Palette.line, lineWidth: 0.5) }
                        .contentShape(.capsule)
                }
                .buttonStyle(.plain)
            }
        }
    }
}

struct ConversationView: View {
    @Environment(AppModel.self) private var app
    @Environment(\.strings) private var t

    var body: some View {
        ScrollView {
            LazyVStack(spacing: Space.l) {
                ForEach(app.session.conversation.messages) { message in MessageRow(message: message) }
                if app.session.isThinking {
                    HStack(spacing: Space.s) {
                        OrbView(energy: 0.5, heat: 0.8).frame(width: 34)
                        Text(t("agent.thinking")).font(.nebulaCallout).foregroundStyle(Palette.secondary)
                        Spacer()
                    }
                    .accessibilityElement(children: .combine)
                }
                notice
            }
            .padding(Space.l)
        }
        .defaultScrollAnchor(.bottom)
        .scrollDismissesKeyboard(.interactively)
    }

    @ViewBuilder private var notice: some View {
        switch app.session.notice {
        case .needsModel:
            Button(t("models.open")) { app.selectedTab = .models }.buttonStyle(QuietButtonStyle(tint: Palette.accent))
        case .unsupported:
            Button(t("capabilities.open")) { app.selectedTab = .settings }.buttonStyle(QuietButtonStyle())
        case .error(let text):
            Label(text, systemImage: "exclamationmark.triangle").font(.nebulaCallout).foregroundStyle(Palette.bad)
                .frame(maxWidth: .infinity, alignment: .leading)
        case nil: EmptyView()
        }
    }
}

private struct MessageRow: View {
    let message: ConversationMessage
    @Environment(AppModel.self) private var app

    var body: some View {
        let direction: LayoutDirection = LanguageDetector.detect(message.text) == .english ? .leftToRight : .rightToLeft
        VStack(alignment: message.author == .user ? .trailing : .leading, spacing: Space.s) {
            if let task = app.session.task(message.taskID) { TaskRow(task: task) }
            if !message.text.isEmpty {
                Text(message.text)
                    .font(.nebulaBody)
                    .foregroundStyle(Palette.ink)
                    .multilineTextAlignment(.leading)
                    .textSelection(.enabled)
                    .environment(\.layoutDirection, direction)
                    .padding(message.author == .user ? Space.m : 0)
                    .background(message.author == .user ? Palette.raised : .clear, in: .rect(cornerRadius: 18))
            }
        }
        .frame(maxWidth: .infinity, alignment: message.author == .user ? .trailing : .leading)
    }
}

struct TaskRow: View {
    let task: AgentTaskRecord
    @Environment(AppModel.self) private var app
    @Environment(\.strings) private var t

    var body: some View {
        Button { app.session.focusedTaskID = task.id } label: {
            Card(padding: Space.m) {
                HStack(spacing: Space.m) {
                    PhaseSymbol(phase: task.phase)
                    VStack(alignment: .leading, spacing: 2) {
                        Text(task.goal.command).font(.nebulaCallout).foregroundStyle(Palette.ink).lineLimit(4)
                        Text(detail).font(.nebulaCaption).foregroundStyle(Palette.secondary)
                    }
                    Spacer(minLength: 0)
                    Image(systemName: "chevron.forward").font(.nebulaCaption).foregroundStyle(Palette.secondary)
                }
            }
        }
        .buttonStyle(.plain)
        .accessibilityElement(children: .combine)
        .accessibilityAddTraits(.isButton)
    }

    private var detail: String {
        let narrator = TaskNarrator(t: t)
        if let step = task.graph.steps.first(where: { [.running, .verifying, .awaitingApproval].contains($0.state) }) {
            return "\(narrator.toolName(step.toolID)) · \(t("task.progress", task.finishedSteps, task.graph.steps.count))"
        }
        return narrator.phase(task.phase)
    }
}

struct PhaseSymbol: View {
    let phase: TaskPhase

    var body: some View {
        Image(systemName: symbol).font(.title3).foregroundStyle(tint)
            .symbolEffect(.rotate, isActive: [.running, .planning, .replanning].contains(phase))
            .frame(width: 28)
            .accessibilityHidden(true)
    }

    private var symbol: String {
        switch phase {
        case .planning, .running, .replanning: "arrow.triangle.2.circlepath"
        case .awaitingApproval, .needsUser: "hand.raised.fill"
        case .paused: "pause.circle"
        case .succeeded: "checkmark.circle.fill"
        case .finishedUnverified: "checkmark.circle.badge.questionmark"
        case .failed: "xmark.circle.fill"
        case .cancelled: "stop.circle"
        }
    }

    private var tint: Color {
        switch phase {
        case .planning, .running, .replanning: Palette.accent
        case .awaitingApproval, .needsUser, .finishedUnverified: Palette.caution
        case .succeeded: Palette.good
        case .failed: Palette.bad
        case .paused, .cancelled: Palette.secondary
        }
    }
}
#endif
