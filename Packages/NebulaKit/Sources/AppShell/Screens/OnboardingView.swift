#if os(iOS)
import DesignSystem
import ModelRuntime
import SwiftUI

struct OnboardingView: View {
    let app: AppModel
    @State private var page = 0
    @Environment(\.strings) private var t
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        VStack(spacing: 0) {
            OrbView(energy: [0.15, 0.55, 0.25][page], heat: [0.2, 0.55, 0.9][page])
                .frame(maxWidth: 300)
                .frame(maxHeight: .infinity)
                .padding(.top, Space.l)
            ScrollView {
                VStack(spacing: Space.l) {
                    switch page {
                    case 0: welcome
                    case 1: control
                    default: model
                    }
                }
                .padding(.horizontal, Space.xl)
                .padding(.bottom, Space.l)
                .id(page)
                .transition(reduceMotion ? .opacity : .push(from: .trailing))
            }
            .scrollBounceBehavior(.basedOnSize)
            .frame(maxHeight: 420)
            VStack(spacing: Space.m) {
                HStack(spacing: Space.s) {
                    ForEach(0..<3, id: \.self) { index in
                        Capsule().fill(index == page ? Palette.accent : Palette.line).frame(width: index == page ? 22 : 8, height: 8)
                    }
                }
                .accessibilityElement()
                .accessibilityLabel(t("onboarding.page", page + 1, 3))
                Button(t(page == 2 ? "onboarding.start" : "onboarding.next")) {
                    if page < 2 { withAnimation(.nebula) { page += 1 } } else { finish() }
                }
                .buttonStyle(PrimaryButtonStyle())
            }
            .padding(Space.xl)
        }
        .nebulaBackground()
        .sensoryFeedback(.selection, trigger: page)
    }

    private var welcome: some View {
        @Bindable var settings = app.settings
        return VStack(spacing: Space.l) {
            heading("onboarding.welcome.title", "onboarding.welcome.text")
            Picker(t("settings.language"), selection: $settings.values.language) {
                Text("العربية").tag(AppLanguage.arabic)
                Text("English").tag(AppLanguage.english)
                Text(t("settings.language.system")).tag(AppLanguage.system)
            }
            .pickerStyle(.segmented)
            .onChange(of: settings.values.language) { _, language in settings.values.voiceLanguage = language.resolved }
        }
    }

    private var control: some View {
        VStack(spacing: Space.l) {
            heading("onboarding.control.title", "onboarding.control.text")
            VStack(alignment: .leading, spacing: Space.m) {
                ForEach(["lock.iphone", "hand.raised", "mic", "checkmark.seal"], id: \.self) { symbol in
                    Label(t("onboarding.control.\(symbol)"), systemImage: symbol).font(.nebulaCallout).foregroundStyle(Palette.ink)
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
        }
    }

    private var model: some View {
        VStack(spacing: Space.l) {
            heading("onboarding.model.title", "onboarding.model.text")
            if let model = ModelCatalog.models.first(where: { $0.tier == .balanced }) {
                Card {
                    HStack {
                        VStack(alignment: .leading, spacing: Space.xs) {
                            Text(model.name).font(.nebulaHeadline).foregroundStyle(Palette.ink)
                            Text("\(t.bytes(model.downloadBytes)) · \(model.license)").font(.nebulaCaption).foregroundStyle(Palette.secondary)
                        }
                        Spacer()
                        if app.models.download(for: model) != nil || app.models.isInstalled(model) {
                            StatusPill(t("models.started"), symbol: "arrow.down.circle", tint: Palette.good)
                        } else {
                            Button(t("models.download")) { app.models.startDownload(model) }.buttonStyle(QuietButtonStyle(tint: Palette.accent))
                        }
                    }
                }
            }
        }
    }

    private func heading(_ title: String, _ text: String) -> some View {
        VStack(spacing: Space.s) {
            Text(t(title)).font(.nebulaDisplay).foregroundStyle(Palette.ink).accessibilityAddTraits(.isHeader)
            Text(t(text)).font(.nebulaBody).foregroundStyle(Palette.secondary)
        }
        .multilineTextAlignment(.center)
        .fixedSize(horizontal: false, vertical: true)
    }

    private func finish() { withAnimation(.nebula) { app.settings.values.hasFinishedOnboarding = true } }
}
#endif
