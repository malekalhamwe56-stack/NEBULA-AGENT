#if os(iOS)
import AgentCore
import DesignSystem
import SwiftUI
import VoiceEngine

/// Voice, full screen. Hold the orb to talk, or tap it to start and stop.
struct VoiceView: View {
    @Environment(AppModel.self) private var app
    @Environment(\.strings) private var t
    @Environment(\.dismiss) private var dismiss
    @State private var pressedAt: Date?
    @State private var plan: SpeechPlan?

    var body: some View {
        @Bindable var settings = app.settings
        VStack(spacing: Space.l) {
            HStack {
                Picker(t("voice.language"), selection: $settings.values.voiceLanguage) {
                    Text("العربية").tag(CommandLanguage.arabic)
                    Text("English").tag(CommandLanguage.english)
                }
                .pickerStyle(.segmented)
                .frame(maxWidth: 220)
                Spacer()
                Button { close() } label: { Image(systemName: "xmark").font(.headline).frame(width: 44, height: 44) }
                    .foregroundStyle(Palette.ink)
                    .glassEffect(.regular.interactive(), in: .circle)
                    .accessibilityLabel(t("close"))
            }

            Spacer(minLength: 0)
            orb
            Text(stateText).font(.nebulaTitle).foregroundStyle(Palette.ink).contentTransition(.opacity)
                .accessibilityAddTraits(.updatesFrequently)
            ScrollView {
                Text(shownText)
                    .font(.system(.title3))
                    .foregroundStyle(app.voice.state == .listening ? Palette.ink : Palette.secondary)
                    .multilineTextAlignment(.center)
                    .frame(maxWidth: .infinity)
            }
            .defaultScrollAnchor(.bottom)
            .frame(maxHeight: 190)
            Spacer(minLength: 0)

            serverNotice
            microphoneLine
            if app.session.isBusy || app.voice.state != .idle {
                Button { app.session.stopAll() } label: { Label(t("stop"), systemImage: "stop.fill") }
                    .buttonStyle(QuietButtonStyle(tint: Palette.bad))
            }
        }
        .padding(Space.xl)
        .nebulaBackground()
        .task(id: settings.values.voiceLanguage) {
            plan = await app.voice.speechPlan(for: settings.values.voiceLanguage)
            // Loading the likely model while the person still talks hides most of the wait. It has no side effect.
            await app.models.generator.prewarm(language: settings.values.voiceLanguage)
        }
        .onChange(of: settings.values.voiceLanguage) { app.voice.cancelListening() }
        .onDisappear { app.voice.stop() }
        .sensoryFeedback(.impact, trigger: app.voice.state == .listening)
    }

    private var orb: some View {
        OrbView(energy: max(Double(app.voice.level), app.voice.state == .speaking ? 0.45 : 0.12), heat: heat)
            .frame(maxWidth: 320)
            .contentShape(.circle)
            .gesture(
                DragGesture(minimumDistance: 0)
                    .onChanged { _ in
                        guard pressedAt == nil else { return }
                        pressedAt = Date()
                        if app.voice.state != .listening { app.voice.startListening(app.settings.values.voiceLanguage) } else { pressedAt = .distantPast }
                    }
                    .onEnded { _ in
                        // A long press is push-to-talk; a tap leaves the microphone on until the next tap.
                        let held = pressedAt.map { Date().timeIntervalSince($0) } ?? 0
                        pressedAt = nil
                        if held > 0.45 { app.voice.finishListening() }
                    }
            )
            .accessibilityElement()
            .accessibilityLabel(stateText)
            .accessibilityHint(t("voice.hint"))
            .accessibilityAddTraits(.isButton)
            .accessibilityAction { app.voice.state == .listening ? app.voice.finishListening() : app.voice.startListening(app.settings.values.voiceLanguage) }
    }

    private var heat: Double {
        switch app.voice.state {
        case .listening: 0.6
        case .speaking: 0.9
        default: app.session.isBusy ? 0.8 : 0.2
        }
    }

    private var stateText: String {
        if app.voice.state == .idle, app.session.isBusy { return t("voice.working") }
        return t("voice.\(app.voice.state.rawValue)")
    }

    private var shownText: String {
        if app.voice.state == .failed, let failure = app.voice.failure, !needsServerConsent { return TaskNarrator(t: t).failure(failure) }
        if app.voice.state == .listening || app.voice.state == .finishing { return app.voice.transcript }
        if let last = app.session.conversation.messages.last(where: { !$0.text.isEmpty }) { return last.text }
        return t("voice.hint")
    }

    private var needsServerConsent: Bool { plan?.isOnDevice == false && !app.settings.values.allowsServerSpeech }

    /// Says plainly when this language would leave the phone, and asks once.
    @ViewBuilder private var serverNotice: some View {
        if needsServerConsent {
            Card {
                VStack(alignment: .leading, spacing: Space.m) {
                    Label(t("voice.server"), systemImage: "icloud").font(.nebulaCallout).foregroundStyle(Palette.ink)
                    Button(t("voice.server.allow")) {
                        app.settings.values.allowsServerSpeech = true
                        app.applyVoiceSettings()
                        app.voice.startListening(app.settings.values.voiceLanguage)
                    }
                    .buttonStyle(QuietButtonStyle(tint: Palette.accent))
                }
            }
        }
    }

    @ViewBuilder private var microphoneLine: some View {
        if let plan {
            let place = t(plan.isOnDevice ? "voice.on.device" : "voice.on.server")
            Label(app.voice.inputName.map { "\(place) · \($0)" } ?? place, systemImage: plan.isOnDevice ? "lock.iphone" : "icloud")
                .font(.nebulaCaption).foregroundStyle(Palette.secondary)
        } else {
            Label(t("voice.unavailable"), systemImage: "mic.slash").font(.nebulaCaption).foregroundStyle(Palette.caution)
        }
    }

    private func close() {
        app.voice.stop()
        dismiss()
    }
}
#endif
