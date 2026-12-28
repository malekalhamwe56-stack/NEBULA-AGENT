#if os(iOS)
import AgentCore
import BrowserAgent
import DesignSystem
import PhotosUI
import SwiftUI
import VisionEngine
import WebKit

struct WorkspaceView: View {
    private enum Section: Hashable { case browser, vision }
    @Environment(\.strings) private var t
    @State private var section = Section.browser

    var body: some View {
        NavigationStack {
            VStack(spacing: 0) {
                Picker(t("tab.workspace"), selection: $section) {
                    Text(t("workspace.browser")).tag(Section.browser)
                    Text(t("workspace.vision")).tag(Section.vision)
                }
                .pickerStyle(.segmented)
                .padding(.horizontal, Space.l)
                .padding(.bottom, Space.s)
                switch section {
                case .browser: BrowserView()
                case .vision: VisionView()
                }
            }
            .nebulaBackground()
            .toolbar(.hidden, for: .navigationBar)
        }
    }
}

private struct BrowserView: View {
    @Environment(AppModel.self) private var app
    @Environment(\.strings) private var t
    @State private var address = ""
    @State private var problem: String?
    @State private var showsSources = false

    var body: some View {
        VStack(spacing: 0) {
            HStack(spacing: Space.s) {
                TextField(t("browser.address"), text: $address)
                    .textInputAutocapitalization(.never).autocorrectionDisabled().keyboardType(.webSearch).submitLabel(.go)
                    .environment(\.layoutDirection, .leftToRight)
                    .onSubmit(go)
                    .padding(.horizontal, Space.m)
                    .frame(minHeight: 44)
                    .background(Palette.surface, in: .capsule)
                Button { showsSources = true } label: { Image(systemName: "quote.opening").frame(width: 44, height: 44) }
                    .accessibilityLabel(t("browser.sources"))
            }
            .padding(.horizontal, Space.l)
            if let tab = app.browser.selected {
                ProgressView(value: tab.progress).tint(Palette.accent).opacity(tab.isLoading ? 1 : 0).padding(.top, Space.xs)
                WebContainer(webView: tab.webView).id(tab.id)
                bar(tab)
            } else {
                Spacer()
                EmptyNote(symbol: "safari", title: t("browser.empty"), message: t("browser.empty.text"))
                Spacer()
            }
        }
        .onChange(of: app.browser.selected?.url) { _, url in address = url?.absoluteString ?? address }
        .alert(t("browser.problem"), isPresented: Binding(get: { problem != nil }, set: { if !$0 { problem = nil } })) {
            Button(t("done")) {}
        } message: { Text(problem ?? "") }
        .sheet(isPresented: $showsSources) { SourcesSheet() }
    }

    private func bar(_ tab: BrowserTab) -> some View {
        HStack {
            button("chevron.backward", "back", isEnabled: tab.canGoBack) { tab.webView.goBack() }
            button("chevron.forward", "forward", isEnabled: tab.canGoForward) { tab.webView.goForward() }
            Spacer()
            Menu {
                ForEach(app.browser.tabs) { other in Button(other.title.isEmpty ? t("browser.untitled") : other.title) { app.browser.selectedID = other.id } }
                Divider()
                Button(t("browser.new"), systemImage: "plus") { app.browser.newTab() }
                Button(t("browser.close"), systemImage: "xmark", role: .destructive) { app.browser.close(tab.id) }
            } label: { Label("\(app.browser.tabs.count)", systemImage: "square.on.square").frame(minWidth: 44, minHeight: 44) }
                .accessibilityLabel(t("browser.tabs", app.browser.tabs.count))
            Spacer()
            button("arrow.clockwise", "reload", isEnabled: true) { tab.webView.reload() }
        }
        .padding(.horizontal, Space.l)
        .background(.bar)
    }

    private func button(_ symbol: String, _ label: String, isEnabled: Bool, action: @escaping () -> Void) -> some View {
        Button(action: action) { Image(systemName: symbol).frame(width: 44, height: 44) }.disabled(!isEnabled).accessibilityLabel(t(label))
    }

    private func go() {
        let text = address.trimmingCharacters(in: .whitespaces)
        guard !text.isEmpty else { return }
        Task {
            do {
                if text.contains("."), !text.contains(" "), let url = URL(string: text.hasPrefix("http") ? text : "https://\(text)") {
                    try await app.browser.open(url)
                } else {
                    _ = try await app.browser.search(text)
                }
            } catch {
                let failure = AgentFailure.classify(error)
                if failure.kind != .cancelled { problem = TaskNarrator(t: t).failure(failure) }
            }
        }
    }
}

private struct WebContainer: UIViewRepresentable {
    let webView: WKWebView
    func makeUIView(context: Context) -> WKWebView { webView }
    func updateUIView(_ view: WKWebView, context: Context) {}
}

private struct SourcesSheet: View {
    @Environment(AppModel.self) private var app
    @Environment(\.strings) private var t

    var body: some View {
        NavigationStack {
            List {
                Section(t("browser.sources")) {
                    if app.browser.sources.isEmpty { Text(t("browser.sources.empty")).foregroundStyle(Palette.secondary) }
                    ForEach(app.browser.sources, id: \.url) { source in
                        VStack(alignment: .leading) {
                            Text(source.text).font(.nebulaCallout)
                            Text(source.url).font(.nebulaCaption).foregroundStyle(Palette.secondary).lineLimit(1)
                        }
                    }
                }
                if !app.browser.downloads.isEmpty {
                    Section(t("browser.downloads")) {
                        ForEach(app.browser.downloads) { item in
                            HStack {
                                Text(item.name).lineLimit(1)
                                Spacer()
                                if let file = item.file {
                                    ShareLink(item: file) { Image(systemName: "square.and.arrow.up") }
                                } else if item.isFailed {
                                    Image(systemName: "xmark.circle").foregroundStyle(Palette.bad)
                                } else { ProgressView() }
                            }
                        }
                    }
                }
            }
            .navigationTitle(t("browser.sources"))
            .navigationBarTitleDisplayMode(.inline)
        }
        .presentationDetents([.medium, .large])
    }
}

private struct VisionView: View {
    @Environment(AppModel.self) private var app
    @Environment(\.strings) private var t
    @State private var picks: [PhotosPickerItem] = []
    @State private var image: UIImage?
    @State private var file: URL?
    @State private var state: ScreenState?
    @State private var difference: ScreenDifference?
    @State private var problem: String?
    @State private var isWorking = false
    @State private var region: CGRect?
    @State private var showsBoxes = true

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: Space.l) {
                if let image {
                    AnnotatedImage(image: image, elements: showsBoxes ? state?.elements ?? [] : [], region: $region)
                    if region != nil { Button(t("vision.region")) { analyze() }.buttonStyle(QuietButtonStyle(tint: Palette.accent)) }
                } else {
                    EmptyNote(symbol: "text.viewfinder", title: t("vision.empty"), message: t("vision.empty.text"))
                }
                PhotosPicker(selection: $picks, maxSelectionCount: 2, selectionBehavior: .ordered, matching: .any(of: [.images, .screenRecordings, .videos])) {
                    Label(t("vision.choose"), systemImage: "photo.on.rectangle")
                }
                .buttonStyle(PrimaryButtonStyle())
                if isWorking { ProgressView(t("vision.working")).frame(maxWidth: .infinity) }
                if let problem { Label(problem, systemImage: "exclamationmark.triangle").foregroundStyle(Palette.bad).font(.nebulaCallout) }
                if let difference { changes(difference) }
                if let state { results(state) }
                Text(t("vision.limit")).font(.nebulaCaption).foregroundStyle(Palette.secondary)
            }
            .padding(Space.l)
        }
        .onChange(of: picks) { _, items in load(items) }
    }

    private func results(_ state: ScreenState) -> some View {
        VStack(alignment: .leading, spacing: Space.m) {
            HStack {
                StatusPill(t("vision.confidence", state.averageConfidence.formatted(.percent.precision(.fractionLength(0)).locale(t.locale))), symbol: "checkmark.seal", tint: Palette.slate)
                Spacer()
                Toggle(t("vision.boxes"), isOn: $showsBoxes).toggleStyle(.button).font(.nebulaCaption)
            }
            Card {
                Text(state.text.isEmpty ? t("result.nothing") : state.text).font(.nebulaBody).foregroundStyle(Palette.ink).textSelection(.enabled)
                    .environment(\.layoutDirection, state.language == .english ? .leftToRight : .rightToLeft)
            }
            if let file, !state.text.isEmpty {
                Button { ask(file) } label: { Label(t("vision.ask"), systemImage: "arrow.up.message") }.buttonStyle(QuietButtonStyle(tint: Palette.accent))
            }
        }
    }

    private func changes(_ difference: ScreenDifference) -> some View {
        Card {
            VStack(alignment: .leading, spacing: Space.s) {
                Text(t(difference.isUnchanged ? "vision.same" : "vision.changed")).font(.nebulaHeadline).foregroundStyle(Palette.ink)
                ForEach(difference.added, id: \.self) { Text("+ \($0)").foregroundStyle(Palette.good) }
                ForEach(difference.removed, id: \.self) { Text("− \($0)").foregroundStyle(Palette.bad) }
            }
            .font(.nebulaCallout)
        }
    }

    private func load(_ items: [PhotosPickerItem]) {
        guard !items.isEmpty else { return }
        picks = []
        (state, difference, problem, region) = (nil, nil, nil, nil)
        isWorking = true
        Task {
            defer { isWorking = false }
            do {
                var files: [URL] = []
                for item in items { files += try await store(item) }
                guard let first = files.first, let last = files.last else { return }
                if files.count > 1 { difference = try await app.vision.compare(first, last) }
                try await show(last)
            } catch { problem = TaskNarrator(t: t).failure(AgentFailure.classify(error)) }
        }
    }

    /// A photo becomes one file; a screen recording becomes its first and last still.
    private func store(_ item: PhotosPickerItem) async throws -> [URL] {
        guard let data = try await item.loadTransferable(type: Data.self) else { throw AgentFailure(.invalidInput, "The item could not be read") }
        let type = item.supportedContentTypes.first
        let url = URL.temporaryDirectory.appending(path: "\(UUID().uuidString).\(type?.preferredFilenameExtension ?? "jpg")")
        try data.write(to: url)
        guard type?.conforms(to: .movie) == true else { return [url] }
        let frames = try await app.vision.frames(from: url)
        return try [frames.first, frames.last].compactMap { $0 }.map { frame in
            let still = URL.temporaryDirectory.appending(path: "\(UUID().uuidString).png")
            try UIImage(cgImage: frame).pngData()?.write(to: still)
            return still
        }
    }

    private func show(_ url: URL) async throws {
        file = url
        image = UIImage(cgImage: try VisionEngine.load(url, maxDimension: 1600))
        state = try await app.vision.analyze(url)
    }

    private func analyze() {
        guard let file, let region else { return }
        isWorking = true
        Task {
            defer { isWorking = false }
            do { state = try await app.vision.analyze(file, options: .init(region: region)) } catch { problem = TaskNarrator(t: t).failure(AgentFailure.classify(error)) }
        }
    }

    private func ask(_ url: URL) {
        app.selectedTab = .agent
        Task { await app.session.attach(url) }
    }
}

/// The picture with the recognized parts, and a drag to select an area.
private struct AnnotatedImage: View {
    let image: UIImage
    let elements: [ScreenElement]
    @Binding var region: CGRect?

    var body: some View {
        Image(uiImage: image)
            .resizable()
            .scaledToFit()
            .overlay {
                GeometryReader { proxy in
                    ZStack(alignment: .topLeading) {
                        ForEach(elements) { element in
                            outline(element.box, in: proxy.size, color: element.role == .button ? Palette.accent : Palette.slate, width: element.role == .text ? 0.5 : 1.5)
                        }
                        if let region { outline(region, in: proxy.size, color: Palette.caution, width: 2.5) }
                    }
                    .contentShape(.rect)
                    .gesture(
                        DragGesture(minimumDistance: 12).onChanged { drag in
                            let start = CGPoint(x: drag.startLocation.x / proxy.size.width, y: drag.startLocation.y / proxy.size.height)
                            let end = CGPoint(x: drag.location.x / proxy.size.width, y: drag.location.y / proxy.size.height)
                            region = CGRect(x: min(start.x, end.x), y: min(start.y, end.y), width: abs(start.x - end.x), height: abs(start.y - end.y))
                                .intersection(CGRect(x: 0, y: 0, width: 1, height: 1))
                        })
                }
            }
            .environment(\.layoutDirection, .leftToRight)
            .clipShape(.rect(cornerRadius: Radius.small))
            .frame(maxHeight: 460)
            .frame(maxWidth: .infinity)
            .accessibilityLabel(elements.map(\.text).joined(separator: ", "))
    }

    private func outline(_ box: CGRect, in size: CGSize, color: Color, width: CGFloat) -> some View {
        RoundedRectangle(cornerRadius: 3).strokeBorder(color, lineWidth: width)
            .frame(width: box.width * size.width, height: box.height * size.height)
            .offset(x: box.minX * size.width, y: box.minY * size.height)
    }
}
#endif
