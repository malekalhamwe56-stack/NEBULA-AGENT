#if os(iOS)
import AgentCore
import DesignSystem
import ModelRuntime
import Observability
import SwiftUI

struct ModelsView: View {
    @Environment(AppModel.self) private var app
    @Environment(\.strings) private var t
    @State private var showsAdd = false
    @State private var showsImport = false
    @State private var repository = ""

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(alignment: .leading, spacing: Space.l) {
                    routing
                    if app.models.mlxStatus != .available {
                        Label(t("models.simulator"), systemImage: "desktopcomputer").font(.nebulaCallout).foregroundStyle(Palette.caution)
                    }
                    if !app.models.downloads.isEmpty {
                        SectionTitle(t("models.downloads"))
                        ForEach(app.models.downloads) { DownloadRow(download: $0) }
                    }
                    SectionTitle(t("models.catalog"))
                    SystemModelRow()
                    ForEach(app.models.catalog) { model in
                        NavigationLink(value: model) { ModelRow(model: model) }.buttonStyle(.plain)
                    }
                    Text(t("models.storage", t.bytes(app.models.usedBytes))).font(.nebulaCaption).foregroundStyle(Palette.secondary)
                }
                .padding(Space.l)
            }
            .nebulaBackground()
            .navigationTitle(t("tab.models"))
            .navigationDestination(for: ModelDescriptor.self) { ModelDetailView(model: $0) }
            .toolbar {
                Menu {
                    Button(t("models.add"), systemImage: "link") { showsAdd = true }
                    Button(t("models.import"), systemImage: "folder") { showsImport = true }
                } label: { Image(systemName: "plus") }
                    .accessibilityLabel(t("models.add"))
            }
            .alert(t("models.add"), isPresented: $showsAdd) {
                TextField("mlx-community/…", text: $repository).textInputAutocapitalization(.never).autocorrectionDisabled()
                Button(t("models.download")) { app.models.addRepository(repository.trimmingCharacters(in: .whitespaces)) }
                Button(t("cancel"), role: .cancel) {}
            } message: { Text(t("models.add.text")) }
            .fileImporter(isPresented: $showsImport, allowedContentTypes: [.folder]) { result in
                if case .success(let url) = result { Task { await app.models.importFolder(url) } }
            }
            .alert(t("models.problem"), isPresented: Binding(get: { app.models.problem != nil }, set: { if !$0 { app.models.dismissProblem() } })) {
                Button(t("done")) {}
            } message: { Text(app.models.problem.map { TaskNarrator(t: t).failure($0) } ?? "") }
            .task { await app.models.refresh() }
        }
    }

    private var routing: some View {
        @Bindable var settings = app.settings
        return Card {
            VStack(alignment: .leading, spacing: Space.m) {
                Text(t("models.routing")).font(.nebulaHeadline).foregroundStyle(Palette.ink)
                Picker(t("models.routing"), selection: $settings.values.modelChoice) {
                    Text(t("models.automatic")).tag(ModelChoice.automatic)
                    ForEach(ModelTier.allCases, id: \.self) { Text(t("tier.\($0.rawValue)")).tag(ModelChoice.tier($0)) }
                }
                .pickerStyle(.segmented)
                .onChange(of: settings.values.modelChoice) { Task { await app.models.applySettings() } }
                if let route = app.models.lastRoute {
                    Text(t("models.last.route", route.model.name, t("route.\(route.reason.rawValue)"))).font(.nebulaCaption).foregroundStyle(Palette.secondary)
                } else {
                    Text(t("models.routing.text")).font(.nebulaCaption).foregroundStyle(Palette.secondary)
                }
            }
        }
    }
}

private struct SystemModelRow: View {
    @Environment(AppModel.self) private var app
    @Environment(\.strings) private var t

    var body: some View {
        @Bindable var settings = app.settings
        Card {
            VStack(alignment: .leading, spacing: Space.s) {
                Toggle(isOn: $settings.values.usesSystemModel) { Text(ModelCatalog.system.name).font(.nebulaHeadline).foregroundStyle(Palette.ink) }
                    .onChange(of: settings.values.usesSystemModel) { Task { await app.models.applySettings() } }
                Text(t("models.system.text")).font(.nebulaCaption).foregroundStyle(Palette.secondary)
                if case .unavailable = app.models.systemStatus { StatusPill(t("models.system.unavailable"), symbol: "minus.circle") }
            }
        }
    }
}

private struct ModelRow: View {
    let model: ModelDescriptor
    @Environment(AppModel.self) private var app
    @Environment(\.strings) private var t

    var body: some View {
        Card {
            VStack(alignment: .leading, spacing: Space.m) {
                HStack(alignment: .firstTextBaseline) {
                    Text(model.name).font(.nebulaHeadline).foregroundStyle(Palette.ink)
                    Spacer()
                    if app.models.isInstalled(model) {
                        StatusPill(t("models.installed"), symbol: "checkmark.circle", tint: Palette.good)
                    } else {
                        Text(t.bytes(model.downloadBytes)).font(.nebulaCallout).foregroundStyle(Palette.secondary)
                    }
                }
                FlowLayout(spacing: 6) {
                    StatusPill(t("tier.\(model.tier.rawValue)"), symbol: "gauge.with.dots.needle.50percent", tint: Palette.slate)
                    if model.capabilities.contains(.vision) { StatusPill(t("capability.vision"), symbol: "eye", tint: Palette.slate) }
                    StatusPill(t(model.speaksArabic ? "models.arabic" : "models.english"), symbol: "character.bubble", tint: model.speaksArabic ? Palette.slate : Palette.caution)
                    VerdictPill(verdict: app.models.verdict(model))
                }
            }
        }
    }
}

private struct VerdictPill: View {
    let verdict: CompatibilityVerdict
    @Environment(\.strings) private var t

    var body: some View {
        switch verdict {
        case .comfortable: StatusPill(t("fit.comfortable"), symbol: "memorychip", tint: Palette.good)
        case .tight: StatusPill(t("fit.tight"), symbol: "memorychip", tint: Palette.caution)
        case .tooLarge: StatusPill(t("fit.large"), symbol: "memorychip", tint: Palette.bad)
        case .unsupportedArchitecture: StatusPill(t("fit.unsupported"), symbol: "nosign", tint: Palette.bad)
        case .unknown: StatusPill(t("fit.unknown"), symbol: "memorychip")
        }
    }
}

struct DownloadRow: View {
    let download: ModelDownload
    @Environment(AppModel.self) private var app
    @Environment(\.strings) private var t

    var body: some View {
        Card {
            VStack(alignment: .leading, spacing: Space.m) {
                HStack {
                    Text(download.model.name).font(.nebulaHeadline).foregroundStyle(Palette.ink)
                    Spacer()
                    Text(phase).font(.nebulaCaption).foregroundStyle(isFailed ? Palette.bad : Palette.secondary)
                }
                ProgressView(value: download.fraction).tint(Palette.accent)
                    .accessibilityLabel(download.model.name)
                    .accessibilityValue(download.fraction.formatted(.percent.precision(.fractionLength(0)).locale(t.locale)))
                HStack {
                    Text("\(t.bytes(download.receivedBytes)) / \(t.bytes(download.totalBytes))").font(.nebulaCaption).monospacedDigit().foregroundStyle(Palette.secondary)
                    Spacer()
                    if download.isActive {
                        control("pause.fill", "pause") { app.models.pause(download.id) }
                    } else {
                        control(isFailed ? "arrow.clockwise" : "play.fill", isFailed ? "retry" : "resume") { app.models.startDownload(download.model) }
                    }
                    control("xmark", "cancel") { app.models.cancel(download.id) }
                }
                if case .failed(let failure) = download.phase {
                    Text(TaskNarrator(t: t).failure(failure)).font(.nebulaCaption).foregroundStyle(Palette.bad)
                }
            }
        }
    }

    private var isFailed: Bool { if case .failed = download.phase { true } else { false } }

    private var phase: String {
        switch download.phase {
        case .preparing: t("download.preparing")
        case .downloading: download.fraction.formatted(.percent.precision(.fractionLength(0)).locale(t.locale))
        case .paused: t("download.paused")
        case .verifying: t("download.verifying")
        case .installed: t("models.installed")
        case .failed: t("download.failed")
        }
    }

    private func control(_ symbol: String, _ label: String, action: @escaping () -> Void) -> some View {
        Button(action: action) { Image(systemName: symbol).frame(width: 44, height: 44) }
            .foregroundStyle(Palette.ink)
            .accessibilityLabel(t(label))
    }
}

struct ModelDetailView: View {
    let model: ModelDescriptor
    @Environment(AppModel.self) private var app
    @Environment(\.strings) private var t
    @State private var result: GenerationMetrics?
    @State private var asksDelete = false

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: Space.l) {
                VStack(alignment: .leading, spacing: Space.xs) {
                    Text(model.name).font(.nebulaDisplay).foregroundStyle(Palette.ink)
                    Text("\(model.publisher) · \(model.id)").font(.nebulaCaption).foregroundStyle(Palette.secondary)
                }
                Card {
                    VStack(spacing: Space.m) {
                        row("models.size", t.bytes(model.downloadBytes))
                        row("models.memory", t.bytes(MemoryEstimate(installedOrListed, contextTokens: 4096).total))
                        row("models.quantization", model.quantization)
                        row("models.context", installedOrListed.maxContext.formatted(.number.locale(t.locale)))
                        row("models.architecture", installedOrListed.architecture)
                        row("models.capabilities", model.capabilities.map { t("capability.\($0.rawValue)") }.sorted().joined(separator: t.language == .arabic ? "، " : ", "))
                        row("models.license", model.license)
                    }
                }
                VerdictPill(verdict: app.models.verdict(installedOrListed))
                Text(t("models.memory.note")).font(.nebulaCaption).foregroundStyle(Palette.secondary)
                if let result { measured(result) }
                if let url = model.licenseURL { Link(t("models.license.open"), destination: url).font(.nebulaCallout) }
                if let url = model.pageURL { Link(t("models.page"), destination: url).font(.nebulaCallout) }
                actions
            }
            .padding(Space.l)
        }
        .nebulaBackground()
        .navigationBarTitleDisplayMode(.inline)
        .task(id: app.models.benchmarking) { result = await app.models.lastBenchmark(model) }
        .confirmationDialog(t("models.delete.question", model.name), isPresented: $asksDelete, titleVisibility: .visible) {
            Button(t("delete"), role: .destructive) { app.models.delete(model) }
        }
    }

    /// Once installed, the values come from the model's own config instead of the catalog.
    private var installedOrListed: ModelDescriptor { app.models.installed.first { $0.id == model.id } ?? model }

    @ViewBuilder private var actions: some View {
        if app.models.isInstalled(model) {
            Button { app.models.benchmark(installedOrListed) } label: {
                Label(t(app.models.benchmarking == model.id ? "models.measuring" : "models.measure"), systemImage: "stopwatch")
            }
            .buttonStyle(PrimaryButtonStyle())
            .disabled(app.models.benchmarking != nil || app.models.mlxStatus != .available)
            Button(t("delete"), role: .destructive) { asksDelete = true }.buttonStyle(QuietButtonStyle(tint: Palette.bad))
        } else if let download = app.models.download(for: model) {
            DownloadRow(download: download)
        } else {
            Button(t("models.download")) { app.models.startDownload(model) }.buttonStyle(PrimaryButtonStyle())
        }
    }

    private func measured(_ result: GenerationMetrics) -> some View {
        Card {
            VStack(spacing: Space.m) {
                row("metric.speed", t("metric.tokens", t.number(result.tokensPerSecond)))
                row("metric.first", t.seconds(result.timeToFirstToken))
                if let peak = result.peakMemory { row("metric.peak", t.bytes(Int64(peak))) }
                row("metric.thermal", t("thermal.\(result.thermal)"))
            }
        }
    }

    private func row(_ label: String, _ value: String) -> some View { ValueRow(label: t(label), value: value) }
}

struct ValueRow: View {
    let label: String
    let value: String

    var body: some View {
        ViewThatFits(in: .horizontal) {
            HStack(alignment: .firstTextBaseline) {
                Text(label).foregroundStyle(Palette.secondary)
                Spacer(minLength: Space.l)
                Text(value).foregroundStyle(Palette.ink)
            }
            VStack(alignment: .leading, spacing: 2) {
                Text(label).foregroundStyle(Palette.secondary)
                Text(value).foregroundStyle(Palette.ink)
            }
            .frame(maxWidth: .infinity, alignment: .leading)
        }
        .font(.nebulaCallout)
        .accessibilityElement(children: .combine)
    }
}
#endif
