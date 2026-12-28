import AgentCore
import Foundation
import Observation
import WebKit

@MainActor
@Observable
public final class BrowserTab: NSObject, Identifiable {
    public let id = UUID()
    public private(set) var title = ""
    public private(set) var url: URL?
    public private(set) var progress = 0.0
    public private(set) var isLoading = false
    public private(set) var canGoBack = false
    public private(set) var canGoForward = false
    @ObservationIgnored public let webView: WKWebView
    @ObservationIgnored private var observations: [NSKeyValueObservation] = []
    @ObservationIgnored fileprivate var waiter: CheckedContinuation<Void, any Error>?

    init(configuration: WKWebViewConfiguration) {
        webView = WKWebView(frame: CGRect(x: 0, y: 0, width: 390, height: 780), configuration: configuration)
        super.init()
        #if os(iOS)
        webView.allowsBackForwardNavigationGestures = true
        webView.isInspectable = false
        #endif
        func watch<Value>(_ path: KeyPath<WKWebView, Value>, _ apply: @escaping @MainActor (BrowserTab, WKWebView) -> Void) {
            observations.append(
                webView.observe(path) { [weak self] view, _ in
                    MainActor.assumeIsolated { if let self { apply(self, view) } }
                })
        }
        watch(\.title) { $0.title = $1.title ?? "" }
        watch(\.url) { $0.url = $1.url }
        watch(\.estimatedProgress) { $0.progress = $1.estimatedProgress }
        watch(\.isLoading) { $0.isLoading = $1.isLoading }
        watch(\.canGoBack) { $0.canGoBack = $1.canGoBack }
        watch(\.canGoForward) { $0.canGoForward = $1.canGoForward }
    }

    fileprivate func finishLoading(_ result: Result<Void, any Error>) {
        waiter?.resume(with: result)
        waiter = nil
    }
}

public struct PreparedForm: Hashable, Sendable {
    public let filled: [String]
    public let missing: [String]
    /// Password and payment fields, which only the person may fill.
    public let blocked: [String]
}

/// A real browser inside the app. The agent works only in these tabs, and the person can watch or
/// take over at any time. It cannot see Safari or any other app.
@MainActor
@Observable
public final class BrowserWorkspace: NSObject {
    public struct Download: Identifiable, Hashable {
        public let id: UUID
        public var name: String
        public var file: URL?
        public var isFailed = false
    }

    public private(set) var tabs: [BrowserTab] = []
    public var selectedID: UUID?
    public private(set) var sources: [PageLink] = []
    public private(set) var downloads: [Download] = []
    @ObservationIgnored private let configuration: WKWebViewConfiguration
    @ObservationIgnored private let downloadFolder: URL
    @ObservationIgnored private var destinations: [ObjectIdentifier: (UUID, URL)] = [:]
    private static let world = WKContentWorld.world(name: "nebula")

    /// `isPrivate` keeps cookies and history in memory only.
    public init(downloadFolder: URL, isPrivate: Bool = false) {
        self.downloadFolder = downloadFolder
        configuration = WKWebViewConfiguration()
        configuration.websiteDataStore = isPrivate ? .nonPersistent() : .default()
        configuration.preferences.isFraudulentWebsiteWarningEnabled = true
        super.init()
    }

    public var selected: BrowserTab? { tabs.first { $0.id == selectedID } }

    // MARK: Tabs

    @discardableResult
    public func newTab() -> BrowserTab {
        let tab = BrowserTab(configuration: configuration)
        tab.webView.navigationDelegate = self
        tab.webView.uiDelegate = self
        tabs.append(tab)
        selectedID = tab.id
        return tab
    }

    public func close(_ id: UUID) {
        guard let index = tabs.firstIndex(where: { $0.id == id }) else { return }
        let tab = tabs.remove(at: index)
        // Not a cancellation: that would stop the whole task instead of this one page.
        tab.finishLoading(.failure(AgentFailure(.notFound, "The tab was closed")))
        tab.webView.stopLoading()
        if selectedID == id { selectedID = tabs.indices.contains(index) ? tabs[index].id : tabs.last?.id }
    }

    /// A tab of its own for one agent step, so pages that load at the same time do not replace each
    /// other. The oldest tabs make room.
    public func agentTab() -> BrowserTab {
        if let selected, selected.webView.url == nil, !selected.webView.isLoading, selected.waiter == nil { return selected }
        while tabs.count >= 8, let oldest = tabs.first(where: { $0.waiter == nil && $0.id != selectedID }) { close(oldest.id) }
        return newTab()
    }

    // MARK: Agent work

    /// Opens a page and waits until it has finished loading.
    @discardableResult
    public func open(_ url: URL, in tab: BrowserTab? = nil, timeout: TimeInterval = 25) async throws -> BrowserTab {
        guard ["http", "https"].contains(url.scheme?.lowercased()) else { throw AgentFailure(.invalidInput, "Only web addresses can be opened") }
        let tab = tab ?? selected ?? newTab()
        tab.finishLoading(.failure(AgentFailure(.network, "Another page was opened in this tab")))
        let deadline = Task {
            try await Task.sleep(for: .seconds(timeout))
            // Some pages never stop loading. What is there by now is good enough to read.
            tab.finishLoading(tab.webView.url == nil ? .failure(URLError(.timedOut)) : .success(()))
        }
        defer { deadline.cancel() }
        try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { continuation in
                tab.waiter = continuation
                tab.webView.load(URLRequest(url: url, timeoutInterval: timeout))
            }
        } onCancel: {
            Task { @MainActor in
                tab.webView.stopLoading()
                tab.finishLoading(.failure(CancellationError()))
            }
        }
        return tab
    }

    public func extract(_ tab: BrowserTab? = nil, limit: Int = 20_000) async throws -> PageContent {
        guard let tab = tab ?? selected else { throw AgentFailure(.notFound, "No page is open") }
        let page: PageContent = try await run(PageScripts.extract, ["limit": limit], in: tab)
        if !sources.contains(where: { $0.url == page.url }) { sources.append(PageLink(text: page.title, url: page.url)) }
        return page
    }

    public func search(_ query: String, in tab: BrowserTab? = nil) async throws -> [PageLink] {
        var components = URLComponents(string: "https://html.duckduckgo.com/html/")
        components?.queryItems = [URLQueryItem(name: "q", value: query)]
        guard let url = components?.url else { throw AgentFailure(.invalidInput, "The search text is not valid") }
        let page = try await extract(open(url, in: tab))
        sources.removeAll { $0.url == page.url }
        guard !page.needsPerson else { throw Self.personNeeded }
        let results = SearchResults.parse(page)
        guard !results.isEmpty else { throw AgentFailure(.notFound, "The search returned no results") }
        return results
    }

    /// Fills a form and marks the fields. It does not send anything.
    public func prepareForm(_ fields: [String: String]) async throws -> PreparedForm {
        guard let tab = selected else { throw AgentFailure(.notFound, "No page is open") }
        struct Result: Decodable {
            let filled: [String]
            let missing: [String]
            let blocked: [String]
        }
        let result: Result = try await run(PageScripts.fill, ["fields": fields], in: tab)
        return PreparedForm(filled: result.filled, missing: result.missing, blocked: result.blocked)
    }

    public func preparedForm() async throws -> (action: String, values: [String: String])? {
        guard let tab = selected else { return nil }
        struct Result: Decodable {
            let found: Bool
            let action: String
            let values: [String: String]
        }
        let result: Result = try await run(PageScripts.readForm, [:], in: tab)
        return result.found ? (result.action, result.values) : nil
    }

    /// Sends the prepared form. Only called after the person approved the exact values.
    public func submitForm() async throws -> PageContent {
        guard let tab = selected else { throw AgentFailure(.notFound, "No page is open") }
        let before = tab.webView.url
        let sent = try await tab.webView.callAsyncJavaScript(PageScripts.submit, arguments: [:], in: nil, contentWorld: Self.world) as? Bool
        guard sent == true else { throw AgentFailure(.invalidInput, "The form is not complete, so nothing was sent") }
        for _ in 0..<40 {
            try await Task.sleep(for: .milliseconds(250))
            if !tab.webView.isLoading, tab.webView.url != before { break }
        }
        return try await extract(tab)
    }

    static let personNeeded = AgentFailure(.permissionDenied, "site-needs-person")

    private func run<Value: Decodable>(_ script: String, _ arguments: [String: Any], in tab: BrowserTab) async throws -> Value {
        guard let text = try await tab.webView.callAsyncJavaScript(script, arguments: arguments, in: nil, contentWorld: Self.world) as? String else {
            throw AgentFailure(.unknown, "The page returned nothing readable")
        }
        return try JSONDecoder().decode(Value.self, from: Data(text.utf8))
    }

    fileprivate func tab(for webView: WKWebView) -> BrowserTab? { tabs.first { $0.webView === webView } }
}

extension BrowserWorkspace: WKNavigationDelegate, WKUIDelegate {
    public func webView(_ webView: WKWebView, decidePolicyFor action: WKNavigationAction) async -> WKNavigationActionPolicy {
        if action.shouldPerformDownload { return .download }
        // A page may not open other apps through the agent.
        guard let scheme = action.request.url?.scheme?.lowercased(), ["http", "https", "about", "blob", "data"].contains(scheme) else { return .cancel }
        return .allow
    }

    public func webView(_ webView: WKWebView, decidePolicyFor response: WKNavigationResponse) async -> WKNavigationResponsePolicy {
        response.canShowMIMEType ? .allow : .download
    }

    public func webView(_ webView: WKWebView, didFinish navigation: WKNavigation?) { tab(for: webView)?.finishLoading(.success(())) }

    public func webView(_ webView: WKWebView, didFail navigation: WKNavigation?, withError error: any Error) {
        tab(for: webView)?.finishLoading(.failure(error))
    }

    public func webView(_ webView: WKWebView, didFailProvisionalNavigation navigation: WKNavigation?, withError error: any Error) {
        tab(for: webView)?.finishLoading(.failure(error))
    }

    public func webViewWebContentProcessDidTerminate(_ webView: WKWebView) {
        tab(for: webView)?.finishLoading(.failure(AgentFailure(.resourceExhausted, "The page used too much memory")))
    }

    /// Links that ask for a new window stay in the same tab.
    public func webView(
        _ webView: WKWebView, createWebViewWith configuration: WKWebViewConfiguration, for action: WKNavigationAction, windowFeatures: WKWindowFeatures
    ) -> WKWebView? {
        if action.targetFrame == nil { webView.load(action.request) }
        return nil
    }

    public func webView(_ webView: WKWebView, navigationAction: WKNavigationAction, didBecome download: WKDownload) { download.delegate = self }

    public func webView(_ webView: WKWebView, navigationResponse: WKNavigationResponse, didBecome download: WKDownload) {
        download.delegate = self
        tab(for: webView)?.finishLoading(.success(()))
    }
}

extension BrowserWorkspace: WKDownloadDelegate {
    public func download(_ download: WKDownload, decideDestinationUsing response: URLResponse, suggestedFilename: String) async -> URL? {
        let safe = suggestedFilename.replacingOccurrences(of: "/", with: "-").trimmingCharacters(in: CharacterSet(charactersIn: ". "))
        let name = safe.isEmpty ? "download" : safe
        try? FileManager.default.createDirectory(at: downloadFolder, withIntermediateDirectories: true)
        var target = downloadFolder.appending(path: name)
        var number = 2
        while FileManager.default.fileExists(atPath: target.path) {
            let base = (name as NSString).deletingPathExtension
            let type = (name as NSString).pathExtension
            target = downloadFolder.appending(path: type.isEmpty ? "\(base) \(number)" : "\(base) \(number).\(type)")
            number += 1
        }
        let item = Download(id: UUID(), name: target.lastPathComponent)
        downloads.append(item)
        destinations[ObjectIdentifier(download)] = (item.id, target)
        return target
    }

    public func downloadDidFinish(_ download: WKDownload) {
        guard let (id, url) = destinations.removeValue(forKey: ObjectIdentifier(download)) else { return }
        if let index = downloads.firstIndex(where: { $0.id == id }) { downloads[index].file = url }
    }

    public func download(_ download: WKDownload, didFailWithError error: any Error, resumeData: Data?) {
        guard let (id, _) = destinations.removeValue(forKey: ObjectIdentifier(download)) else { return }
        if let index = downloads.firstIndex(where: { $0.id == id }) { downloads[index].isFailed = true }
    }
}
