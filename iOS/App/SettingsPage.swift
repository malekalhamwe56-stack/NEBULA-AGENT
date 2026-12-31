// Changed from Mobile Dive by PallavAg (Apache 2.0): a new look and other changes. See NOTICE.
import AVFAudio
import SwiftUI
import UserNotifications

/// What to do once the page has closed. Setup needs the screen to itself.
enum SettingsStep { case signIn, router, pair, test, check, guide, forget }

/// How answers sound. Kept on this phone.
enum SpeechChoice {
    static let speaks = "flight.speaks", better = "flight.betterVoice", listens = "flight.listensWhileSpeaking"
    static var aloud: Bool { UserDefaults.standard.bool(forKey: speaks) }
    /// The microphone stays open while Mobile Dive speaks.
    static var open: Bool { UserDefaults.standard.object(forKey: listens) as? Bool ?? true }
}

struct SettingsPage: View {
    let paired: Bool
    let signedIn: Bool
    let canSignIn: Bool
    let brain: Brain
    let use: (Brain) -> Void
    let go: (SettingsStep) -> Void
    let signOut: () -> Void
    let close: () -> Void
    @Environment(\.scenePhase) private var scene
    @State private var microphone = AVAudioApplication.shared.recordPermission
    @State private var alerts: UNAuthorizationStatus?
    @State private var leaving = false
    @AppStorage(SpeechChoice.speaks) private var speaks = false
    @AppStorage(SpeechChoice.listens) private var listens = true
    /// iOS hasn't asked yet, or hasn't said.
    private var unknown: Bool { alerts == nil || alerts == .notDetermined }
    private var muted: Bool { microphone == .denied }
    private var silent: Bool { !unknown && alerts != .authorized }

    var body: some View {
        FlightPage(title: "Settings", large: true, close: close) {
            // Only what still needs the owner. Usually nothing.
            if !paired || !signedIn || muted || silent {
                FlightSection(title: "To do") {
                    if !paired { Fix(title: "Pair this iPhone", icon: "iphone", id: "settings.pair") { go(.pair) } }
                    if !signedIn { Fix(title: "\(tr(brain.missing))", icon: brain == .phone ? "iphone" : "person", id: "account") { go(canSignIn ? .signIn : paired ? .guide : .pair) } }
                    if muted { Fix(title: "Turn on the microphone", icon: "mic", leaves: true, id: "settings.mic", action: AppSettings.open) }
                    if silent {
                        Fix(title: "Turn on notifications", note: "So \(brain.name) can ask you things", icon: "bell", leaves: true, id: "notifications",
                            action: AppSettings.notifications)
                    }
                }
            }
            FlightSection {
                NavigationLink { YourAIPage(brain: brain, use: use) } label: {
                    FlightRow(title: "Your AI", icon: "sparkles") { RowArrow(value: "\(tr(brain.title))") }
                }
                .buttonStyle(RowButton()).accessibilityIdentifier("settings.brain")
                TongueChoice(brain: brain)
                KeyboardChoice()
                Button(action: AppSettings.open) { FlightRow(title: "App language", icon: "globe") { RowArrow(value: Tongue.current == nil ? "English" : "العربية", leaves: true) } }
                    .buttonStyle(RowButton()).accessibilityIdentifier("settings.language")
                BallChoice()
                Switch(title: "Speak replies", icon: "speaker.wave.2", on: $speaks).accessibilityIdentifier("flight.speak")
                if speaks { Switch(title: "Listen while speaking", icon: "ear", on: $listens) }
            }
            .task(id: speaks) { if speaks { BetterVoice.shared.get() } }
            FlightSection(title: "Start from any app") {
                ForEach(StartWay.allCases) { way in
                    NavigationLink { StartWayPage(way: way) } label: { FlightRow(title: way.name, icon: way.icon) { RowArrow() } }
                        .buttonStyle(RowButton()).accessibilityIdentifier("flight.start." + way.rawValue)
                }
            }
            FlightSection(title: "Help") {
                NavigationLink { ConnectionPage(paired: paired, go: go) } label: { FlightRow(title: "Connection", icon: "antenna.radiowaves.left.and.right") { RowArrow(value: paired ? "Paired" : nil) } }
                    .buttonStyle(RowButton()).accessibilityIdentifier("settings.connection")
                Outside(title: "Fix a problem", icon: "wrench.and.screwdriver", link: FlightFault.guide)
            }
            FlightSection(title: "About") {
                Outside(title: "Based on Mobile Dive by PallavAg", icon: "chevron.left.forwardslash.chevron.right", link: URL(string: "https://github.com/PallavAg/mobile-dive")!)
            }
            if signedIn, brain != .phone {
                FlightSection {
                    Button { leaving = true } label: { FlightRow(title: "Sign out of \(brain.account)", icon: "rectangle.portrait.and.arrow.right") }
                        .buttonStyle(RowButton()).accessibilityIdentifier("flight.logout")
                        .confirmationDialog("Sign out of Screen Control?", isPresented: $leaving, titleVisibility: .visible) {
                            Button("Sign out", role: .destructive, action: signOut)
                        }
                }
            }
            Text("Screen Control \(Bundle.main.version)\nAn independent app").font(.footnote).foregroundStyle(FlightPalette.detail).lineSpacing(3)
                .multilineTextAlignment(.center).frame(maxWidth: .infinity).textSelection(.enabled)
        }
        .task(id: scene) {
            guard scene == .active else { return }
            microphone = AVAudioApplication.shared.recordPermission
            alerts = await UNUserNotificationCenter.current().notificationSettings().authorizationStatus
        }
    }
}

/// Something the owner still has to do, one tap away.
private struct Fix: View {
    let title: LocalizedStringKey
    var note: LocalizedStringKey?
    let icon: String
    var leaves = false
    let id: String
    let action: () -> Void
    var body: some View {
        Button(action: action) { FlightRow(title: title, note: note, icon: icon) { RowArrow(leaves: leaves) } }
            .buttonStyle(RowButton()).accessibilityIdentifier("flight." + id)
    }
}

/// The link between Mobile Dive and this iPhone, and what to try when it fails.
struct ConnectionPage: View {
    let paired: Bool
    let go: (SettingsStep) -> Void
    @State private var removing = false
    @AppStorage(ControlVPN.key) private var switchVPN = ControlVPN.defaultValue
    var body: some View {
        ChoicePage(title: "Connection") {
            FlightSection(footer: paired ? "Checks use a local VPN, which may disconnect yours." : nil) {
                if paired {
                    step("Check connection", "checkmark.circle", id: "check", .check)
                    step("Test one tap", "hand.tap", id: "test", .test)
                }
                step("Setup guide", "list.number", id: "guide", .guide)
            }
            FlightSection(footer: "For calls that start outside the app. Off, they fail while another VPN is on.") {
                Switch(title: "Replace another VPN", icon: "network", on: $switchVPN)
            }
            if paired {
                FlightSection(footer: "Pair again if iOS stops accepting this iPhone.") {
                    step("Pair again", "link", id: "settings.repair", .pair)
                    Button { removing = true } label: { FlightRow(title: "Remove pairing", icon: "trash").foregroundStyle(FlightPalette.alarm) }
                        .buttonStyle(RowButton()).accessibilityIdentifier("flight.forget")
                        .confirmationDialog("Remove the pairing and local VPN?", isPresented: $removing, titleVisibility: .visible) {
                            Button("Remove pairing", role: .destructive) { go(.forget) }
                        } message: {
                            Text("Skydive can’t control this iPhone until you pair again.")
                        }
                }
            }
        }
    }
    private func step(_ title: LocalizedStringKey, _ icon: String, id: String, _ step: SettingsStep) -> some View {
        Button { go(step) } label: { FlightRow(title: title, icon: icon) { RowArrow() } }
            .buttonStyle(RowButton()).accessibilityIdentifier("flight." + id)
    }
}

/// What its owner speaks. Skydive and OpenRouter tell by themselves.
private struct TongueChoice: View {
    let brain: Brain
    @AppStorage(SpokenTongue.slot) private var chosen = SpokenTongue.automatic
    var body: some View {
        if brain == .phone || brain == .claude {
            FlightRow(title: "You speak", icon: "waveform") {
                Picker("You speak", selection: $chosen) {
                    Text("Automatic").tag(SpokenTongue.automatic)
                    Text(verbatim: "العربية").tag(SpokenTongue.arabic)
                    Text(verbatim: "English").tag(SpokenTongue.english)
                }
                .labelsHidden().pickerStyle(.menu).tint(FlightPalette.detail).accessibilityIdentifier("settings.tongue")
            }
        }
    }
}

private struct BallChoice: View {
    @AppStorage(BallShape.slot) private var chosen = BallShape.silk
    var body: some View {
        NavigationLink { BallPage(chosen: $chosen) } label: { FlightRow(title: "Ball", icon: "circle.circle") { RowArrow(value: chosen.name) } }
            .buttonStyle(RowButton()).accessibilityIdentifier("settings.ball")
    }
}

/// Six balls to choose from. Only the chosen one moves.
private struct BallPage: View {
    @Binding var chosen: BallShape
    var body: some View {
        ChoicePage(title: "Ball") {
            LazyVGrid(columns: [GridItem(.adaptive(minimum: 140), spacing: 16)], spacing: 16) {
                ForEach(BallShape.allCases) { shape in
                    Button { chosen = shape } label: {
                        VStack(spacing: 14) {
                            FlightCloud(shape: shape, moving: shape == chosen, paused: shape != chosen).frame(width: 112, height: 112)
                            Text(shape.name).font(.body.weight(.medium)).foregroundStyle(FlightPalette.ink)
                        }
                        .frame(maxWidth: .infinity).padding(.top, 24).padding(.bottom, 16)
                        .background(FlightPalette.surface, in: .rect(cornerRadius: 22))
                        .overlay {
                            RoundedRectangle(cornerRadius: 22)
                                .strokeBorder(shape == chosen ? FlightPalette.lamp : FlightPalette.line, lineWidth: shape == chosen ? 2 : 1)
                        }
                    }
                    .buttonStyle(.plain).accessibilityAddTraits(shape == chosen ? .isSelected : [])
                    .accessibilityIdentifier("ball.\(shape.rawValue)")
                }
            }
        }
    }
}

private struct KeyboardChoice: View {
    @AppStorage(TypingLayout.preference) private var selected = TypingLayout.defaultID
    var body: some View {
        NavigationLink { KeyboardPage(selected: $selected) } label: {
            FlightRow(title: "Keyboard", icon: "keyboard") { RowArrow(value: LocalizedStringKey(TypingLayout.selected(selected).name)) }
        }
        .buttonStyle(RowButton()).accessibilityIdentifier("flight.keyboard")
    }
}

struct KeyboardPage: View {
    @Binding var selected: String
    @State private var query = ""
    @Environment(\.dismiss) private var dismiss
    private var found: [TypingLayout] {
        TypingLayout.layouts.filter { query.isEmpty || $0.name.localizedStandardContains(query) || $0.id.hasPrefix(query.lowercased()) }
    }
    var body: some View {
        List {
            if query.isEmpty {
                Section { choice(.screen) } footer: { Text("Taps the keys you see. Slower, but works in any language.") }
            }
            Section("Match your iPhone’s keyboard") { ForEach(found) { choice($0) } }
        }
        .listStyle(.insetGrouped).scrollContentBackground(.hidden).background { FlightBackdrop() }
        .navigationTitle("Keyboard").navigationBarTitleDisplayMode(.inline)
        .searchable(text: $query, prompt: "Find a layout")
    }
    private func choice(_ layout: TypingLayout) -> some View {
        Button {
            selected = layout.id
            dismiss()
        } label: {
            HStack {
                Text(verbatim: layout.name)
                Spacer()
                if layout.id == selected { Image(systemName: "checkmark").font(.body.weight(.semibold)) }
            }
            .contentShape(Rectangle())
        }
        .listRowBackground(FlightPalette.surface).listRowSeparatorTint(FlightPalette.line)
        .accessibilityAddTraits(layout.id == selected ? .isSelected : [])
    }
}

struct Switch: View {
    let title: LocalizedStringKey
    var note: LocalizedStringKey?
    var icon: String?
    @Binding var on: Bool
    var body: some View {
        FlightRow(title: title, note: note, icon: icon) {
            Toggle(title, isOn: $on).labelsHidden().tint(FlightPalette.good)
        }
    }
}

private struct Outside: View {
    let title: LocalizedStringKey
    let icon: String
    let link: URL
    var body: some View {
        Link(destination: link) { FlightRow(title: title, icon: icon) { RowArrow(leaves: true) } }.buttonStyle(RowButton())
    }
}

private extension Bundle {
    var version: String {
        let read = { (key: String) in self.object(forInfoDictionaryKey: key) as? String ?? "" }
        return "\(read("CFBundleShortVersionString")) (\(read("CFBundleVersion")))"
    }
}
