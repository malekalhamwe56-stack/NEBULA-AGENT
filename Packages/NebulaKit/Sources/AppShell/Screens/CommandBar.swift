#if os(iOS)
import DesignSystem
import PhotosUI
import SwiftUI
import UniformTypeIdentifiers

/// Text, files and voice. While anything runs, the send button becomes the stop button.
struct CommandBar: View {
    let openVoice: () -> Void
    @Environment(AppModel.self) private var app
    @Environment(\.strings) private var t
    @FocusState private var isFocused: Bool
    @State private var showsFiles = false
    @State private var showsPhotos = false
    @State private var photos: [PhotosPickerItem] = []

    var body: some View {
        @Bindable var session = app.session
        VStack(spacing: Space.s) {
            if !session.attachments.isEmpty { attachments }
            HStack(alignment: .bottom, spacing: Space.s) {
                Menu {
                    Button(t("attach.files"), systemImage: "doc") { showsFiles = true }
                    Button(t("attach.photos"), systemImage: "photo") { showsPhotos = true }
                } label: {
                    Image(systemName: "plus").font(.title3).frame(width: 44, height: 44)
                }
                .foregroundStyle(Palette.secondary)
                .accessibilityLabel(t("attach"))

                TextField(t("command.placeholder"), text: $session.draft, axis: .vertical)
                    .font(.nebulaBody)
                    .foregroundStyle(Palette.ink)
                    .lineLimit(1...5)
                    .focused($isFocused)
                    .submitLabel(.send)
                    .onSubmit(send)
                    .onChange(of: session.draft) { old, new in
                        // A field that grows treats Return as a new line, although its key says Send.
                        if new.count == old.count + 1, new.hasSuffix("\n") { app.session.send(old) }
                    }
                    .accessibilityIdentifier("command")
                    .padding(.vertical, 11)

                if session.isBusy {
                    round("stop.fill", tint: Palette.bad, label: "stop") { session.stopAll() }
                } else if session.draft.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                    round("mic.fill", tint: Palette.accent, label: "voice.open", action: openVoice)
                } else {
                    round("arrow.up", tint: Palette.accent, label: "send", action: send)
                }
            }
            .padding(6)
            .glassEffect(.regular.interactive(), in: .rect(cornerRadius: 28))
        }
        .padding(.horizontal, Space.m)
        .padding(.bottom, Space.s)
        .photosPicker(isPresented: $showsPhotos, selection: $photos, maxSelectionCount: 6, matching: .images)
        .onChange(of: photos) { _, items in importPhotos(items) }
        .fileImporter(isPresented: $showsFiles, allowedContentTypes: [.pdf, .plainText, .image, .rtf, .commaSeparatedText], allowsMultipleSelection: true) { result in
            guard case .success(let urls) = result else { return }
            Task { for url in urls { await app.session.attach(url) } }
        }
        .sensoryFeedback(.impact(weight: .light), trigger: session.conversation.messages.count)
    }

    private var attachments: some View {
        ScrollView(.horizontal, showsIndicators: false) {
            HStack {
                ForEach(app.session.attachments) { file in
                    HStack(spacing: Space.s) {
                        Image(systemName: file.kind == .image ? "photo" : "doc.text")
                        Text(file.name).lineLimit(1).frame(maxWidth: 160)
                        Button { app.session.removeAttachment(file.id) } label: { Image(systemName: "xmark.circle.fill").frame(width: 32, height: 32) }
                            .accessibilityLabel(t("remove", file.name))
                    }
                    .font(.nebulaCaption)
                    .foregroundStyle(Palette.ink)
                    .padding(.leading, Space.m)
                    .background(Palette.raised, in: .capsule)
                }
            }
        }
    }

    private func round(_ symbol: String, tint: Color, label: String, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Image(systemName: symbol).font(.headline).foregroundStyle(Palette.onAccent).frame(width: 44, height: 44).background(tint, in: .circle)
        }
        .contentTransition(.symbolEffect(.replace))
        .accessibilityLabel(t(label))
        .accessibilityIdentifier("command.\(label)")
    }

    private func send() {
        app.session.send(app.session.draft)
        isFocused = false
    }

    private func importPhotos(_ items: [PhotosPickerItem]) {
        guard !items.isEmpty else { return }
        photos = []
        Task {
            for (index, item) in items.enumerated() {
                guard let data = try? await item.loadTransferable(type: Data.self) else { continue }
                let type = item.supportedContentTypes.first?.preferredFilenameExtension ?? "jpg"
                let url = URL.temporaryDirectory.appending(path: "\(t("attach.photo")) \(index + 1).\(type)")
                try? data.write(to: url)
                await app.session.attach(url)
                try? FileManager.default.removeItem(at: url)
            }
        }
    }
}
#endif
