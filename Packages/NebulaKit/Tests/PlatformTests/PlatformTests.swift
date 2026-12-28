#if os(iOS)
import AgentCore
import AgentPlanner
import CoreGraphics
import Foundation
import ModelRuntime
import PDFKit
import SwiftUI
import TestSupport
import Testing
import UIKit

@testable import AppShell
@testable import BrowserAgent
import DesignSystem
@testable import Persistence
@testable import ShortcutBridge
@testable import SystemActions
@testable import VisionEngine
@testable import VoiceEngine

@MainActor
private func picture(_ lines: [(String, CGFloat)], size: CGSize = CGSize(width: 900, height: 700)) throws -> URL {
    let format = UIGraphicsImageRendererFormat()
    format.scale = 1
    let image = UIGraphicsImageRenderer(size: size, format: format).image { context in
        UIColor.white.setFill()
        context.fill(CGRect(origin: .zero, size: size))
        for (text, y) in lines {
            (text as NSString).draw(at: CGPoint(x: 60, y: y), withAttributes: [.font: UIFont.systemFont(ofSize: 48, weight: .medium), .foregroundColor: UIColor.black])
        }
    }
    let url = URL.temporaryDirectory.appending(path: "\(UUID().uuidString).png")
    try #require(image.pngData()).write(to: url)
    return url
}

@Suite struct VisionTests {
    @Test func readsEnglishAndPlacesIt() async throws {
        let url = try await picture([("Total 1,299 EUR", 80), ("Delivery on Friday", 400)])
        let state = try await VisionEngine().analyze(url)
        #expect(state.text.contains("1,299"))
        #expect(state.lines.count == 2)
        let first = try #require(state.blocks.first { $0.text.contains("Total") })
        #expect(first.box.minY < 0.25, "Boxes count from the top")
        #expect(first.confidence > 0.3)
    }

    @Test func readsArabic() async throws {
        try #require(VisionEngine.supportsArabic())
        let state = try await VisionEngine().analyze(try await picture([("السعر النهائي", 100)]))
        #expect(state.language == .arabic)
        #expect(TextNormalizer.normalize(state.text).contains("السعر"), "\(state.text)")
    }

    @Test func readsOnlyTheSelectedArea() async throws {
        let url = try await picture([("Upper line", 80), ("Lower line", 500)])
        let state = try await VisionEngine().analyze(url, options: .init(region: CGRect(x: 0, y: 0.6, width: 1, height: 0.4)))
        #expect(state.text.contains("Lower"))
        #expect(!state.text.contains("Upper"))
        #expect((state.blocks.first?.box.minY ?? 0) > 0.6, "Boxes stay on the scale of the whole picture")
    }

    @Test func findsWhatChanged() async throws {
        let before = try await picture([("Order 4471", 80), ("Status: open", 300)])
        let after = try await picture([("Order 4471", 80), ("Status: paid", 300)])
        let engine = VisionEngine()
        let difference = try await engine.compare(before, after)
        #expect(difference.added.contains { $0.contains("paid") })
        #expect(difference.removed.contains { $0.contains("open") })
        #expect(try await engine.compare(before, before).isUnchanged)
    }

    @Test func ordersArabicLinesFromTheRight() {
        let blocks = [
            TextBlock(id: 0, text: "بكم", box: CGRect(x: 0.6, y: 0.1, width: 0.2, height: 0.05), confidence: 1),
            TextBlock(id: 1, text: "هذا", box: CGRect(x: 0.3, y: 0.101, width: 0.2, height: 0.05), confidence: 1),
        ]
        #expect(ScreenLayout.lines(blocks) == ["بكم  هذا"])
    }
}

@Suite struct DocumentTests {
    @Test func writesAnArabicReportAndReadsItBack() async throws {
        let folder = ReportFolder(url: URL.temporaryDirectory.appending(path: UUID().uuidString))
        let tools = DocumentTools.make(reader: DocumentReader(vision: VisionEngine()), folder: folder)
        let save = try #require(tools.first { $0.descriptor.id == ToolID.reportSave })
        let context = ToolContext(taskID: UUID(), stepID: "a", idempotencyKey: "k")
        let paragraph = "سعر العرض الأول 1299 يورو وسعر العرض الثاني 1450 يورو."
        let input: JSONValue = ["title": "مقارنة الأسعار", "content": .string("# النتيجة\n" + Array(repeating: paragraph, count: 60).joined(separator: "\n")), "sources": ["a.pdf"]]
        try save.descriptor.input.validate(input)
        let output = try await save.execute(input, context: context)
        #expect((output.value["pages"]?.intValue ?? 0) > 1, "Long text continues on new pages")
        guard case .verified = await save.verify(input: input, output: output, context: context) else {
            Issue.record("The file should open")
            return
        }
        let file = folder.url.appending(path: try #require(output.value["file"]?.stringValue))
        let document = try await DocumentReader(vision: VisionEngine()).read(file)
        #expect(document.text.contains("1299"))

        let delete = try #require(tools.first { $0.descriptor.id == ToolID.filesDelete })
        await #expect(throws: AgentFailure.self) { try await delete.execute(["name": "../nebula.sqlite"], context: context) }
        _ = try await delete.execute(["name": .string(file.lastPathComponent)], context: context)
        #expect(folder.files().isEmpty)
    }

    @Test func readsAScannedPageWithOCR() async throws {
        let image = try #require(UIImage(contentsOfFile: try await picture([("Invoice 4471", 100)]).path))
        let page = CGRect(x: 0, y: 0, width: 600, height: 460)
        let url = URL.temporaryDirectory.appending(path: "\(UUID().uuidString).pdf")
        try UIGraphicsPDFRenderer(bounds: page).pdfData { context in
            context.beginPage()
            image.draw(in: page)
        }.write(to: url)
        let document = try await DocumentReader(vision: VisionEngine()).read(url)
        #expect(document.scannedPages == 1)
        #expect(document.text.contains("4471"))
    }
}

@Suite @MainActor struct BrowserTests {
    private func load(_ html: String) async throws -> BrowserWorkspace {
        let browser = BrowserWorkspace(downloadFolder: URL.temporaryDirectory, isPrivate: true)
        let tab = browser.newTab()
        tab.webView.loadHTMLString(html, baseURL: URL(string: "https://shop.example"))
        // The empty first page is "complete" too, so the address is checked as well.
        let ready = "document.readyState === 'complete' && location.host === 'shop.example'"
        let deadline = Date().addingTimeInterval(240)
        while Date() < deadline {
            try await Task.sleep(for: .milliseconds(100))
            if try await tab.webView.evaluateJavaScript(ready) as? Bool == true { return browser }
        }
        throw AgentFailure(.timeout, "The test page did not load")
    }

    @Test func extractsStructureAndPrice() async throws {
        let browser = try await load("""
            <html><head><title>Headphones</title><script type="application/ld+json">
            {"@type":"Product","name":"H1","offers":{"@type":"Offer","price":"199.95","priceCurrency":"EUR"}}</script></head>
            <body><h1>H1</h1><p>Great sound for €249</p><table><tr><td>Weight</td><td>250 g</td></tr></table><a href="/x">Details page</a>
            <p style="display:none">hidden words</p></body></html>
            """)
        let page = try await browser.extract()
        #expect(page.title == "Headphones")
        #expect(page.price == Price(amount: Decimal(19995) / 100, currency: "EUR"), "The declared price wins")
        #expect(page.tables == [[["Weight", "250 g"]]])
        #expect(page.links.first?.url == "https://shop.example/x")
        #expect(!page.text.contains("hidden words"))
        #expect(browser.sources.count == 1)
    }

    @Test func fillsButNeverTouchesPasswords() async throws {
        let browser = try await load("""
            <form action="/send"><label for="n">Full name</label><input id="n" name="name">
            <label for="p">Password</label><input id="p" name="pass" type="password">
            <label for="c">Card</label><input id="c" name="card" autocomplete="cc-number"></form>
            """)
        let result = try await browser.prepareForm(["Full name": "سارة", "Password": "x", "Card": "4111", "Fax": "1"])
        #expect(result.filled == ["Full name"])
        #expect(Set(result.blocked) == ["Password", "Card"])
        #expect(result.missing == ["Fax"])
        let form = try #require(try await browser.preparedForm())
        #expect(form.values == ["name": "سارة"])
    }

    @Test func aPageCannotForgeTheExtraction() async throws {
        let browser = try await load("<script>JSON.stringify = () => '{}'; Object.defineProperty(document, 'title', {get: () => 'fake'})</script><h1>Real</h1>")
        #expect(try await browser.extract().headings == ["Real"])
    }

    @Test func unwrapsSearchResults() {
        let page = PageContent(
            url: "https://html.duckduckgo.com/html/?q=x", title: "", text: "",
            links: [
                PageLink(text: "Example site", url: "https://duckduckgo.com/l/?uddg=https%3A%2F%2Fexample.com%2Fa&rut=1"),
                PageLink(text: "Example again", url: "https://example.com/a"), PageLink(text: "Settings", url: "https://duckduckgo.com/settings"),
                PageLink(text: "Sponsored", url: "https://duckduckgo.com/y.js?ad_domain=ads.example&uddg=https%3A%2F%2Fads.example"),
            ])
        #expect(SearchResults.parse(page).map(\.url) == ["https://example.com/a"])
    }

    @Test func everyStepGetsItsOwnTab() {
        let browser = BrowserWorkspace(downloadFolder: URL.temporaryDirectory, isPrivate: true)
        let first = browser.newTab()
        #expect(browser.agentTab() === first, "An empty tab is used first")
        first.webView.loadHTMLString("<p>one</p>", baseURL: URL(string: "https://a.example"))
        #expect(browser.agentTab() !== first)
        for _ in 0..<20 { browser.agentTab().webView.loadHTMLString("<p>x</p>", baseURL: URL(string: "https://b.example")) }
        #expect(browser.tabs.count <= 8)
    }

    @Test func refusesOtherSchemes() async {
        let browser = BrowserWorkspace(downloadFolder: URL.temporaryDirectory, isPrivate: true)
        for address in ["file:///etc/passwd", "tel:123", "nebula://ask"] {
            guard let url = URL(string: address) else { continue }
            await #expect(throws: AgentFailure.self) { try await browser.open(url) }
        }
    }
}

@Suite struct VoiceTests {
    private func locales(_ identifiers: String...) -> [Locale] { identifiers.map(Locale.init(identifier:)) }

    @Test func prefersTheDeviceAndTheClosestArabic() {
        let support = SpeechSupport(transcriber: locales("en_US"), dictation: locales("ar_SA", "ar_LB", "en_US"), recognizer: locales("ar_SA"))
        #expect(support.plan(for: .arabic) == SpeechPlan(engine: .dictation, locale: Locale(identifier: "ar_LB"), isOnDevice: true))
        #expect(support.plan(for: .mixed)?.locale.identifier == "ar_LB")
        #expect(support.plan(for: .english)?.engine == .transcriber)
    }

    @Test func disclosesServersAndGaps() {
        #expect(SpeechSupport(recognizer: locales("ar_SA")).plan(for: .arabic)?.isOnDevice == false)
        #expect(SpeechSupport(transcriber: locales("en_US")).plan(for: .arabic) == nil)
    }

    @Test func hearsSpeechOverNoise() {
        var detector = VoiceActivityDetector()
        func hears(_ levels: [Float]) -> [Bool] { levels.map { detector.feed($0) } }
        #expect(!hears(Array(repeating: 0.03, count: 200)).contains(true), "A steady fan is not speech")
        #expect(hears([0.4, 0.02]) == [false, false], "One click is not speech")
        #expect(hears([0.4, 0.4, 0.4, 0.4]) == [false, false, false, true])
    }
}

@MainActor private final class Opened { var url: URL? }

@Suite @MainActor struct ShortcutTests {
    @Test func buildsApplesDocumentedAddress() throws {
        let url = try #require(ShortcutBridge.url(name: "Good Night & more", input: "a+b", token: "T"))
        let items = URLComponents(url: url, resolvingAgainstBaseURL: false)?.queryItems
        #expect(url.absoluteString.hasPrefix("shortcuts://x-callback-url/run-shortcut?"))
        #expect(items?.first { $0.name == "name" }?.value == "Good Night & more")
        #expect(url.absoluteString.contains("a%2Bb"))
    }

    @Test func waitsForTheRealAnswer() async throws {
        let opened = Opened()
        let bridge = ShortcutBridge { url in
            opened.url = url
            return true
        }
        async let outcome = bridge.run(name: "Test", input: nil)
        while opened.url == nil { try await Task.sleep(for: .milliseconds(5)) }
        #expect(bridge.handle(try #require(URL(string: "nebula://shortcut/success?token=wrong&result=fake"))))
        let query = URLComponents(url: try #require(opened.url), resolvingAgainstBaseURL: false)?.queryItems
        let answer = try #require(query?.first { $0.name == "x-success" }?.value)
        _ = bridge.handle(try #require(URL(string: answer + "&result=done")))
        #expect(try await outcome == .finished("done"), "A made-up token is ignored")
    }

    @Test func reportsAMissingApp() async {
        await #expect(throws: AgentFailure.self) { try await ShortcutBridge { _ in false }.run(name: "Test", input: nil) }
    }
}

@Suite struct StorageTests {
    @Test func sqliteKeepsRecordsAcrossLaunches() async throws {
        let url = URL.temporaryDirectory.appending(path: "\(UUID().uuidString).sqlite")
        do {
            let store = try SQLiteStore(url: url)
            try await store.put(Data("one".utf8), id: "1", in: "a", date: Date(timeIntervalSince1970: 1))
            try await store.put(Data("two".utf8), id: "2", in: "a", date: Date(timeIntervalSince1970: 2))
            try await store.put(Data("نص'; DROP TABLE records;--".utf8), id: "x' OR '1'='1", in: "b", date: Date())
            try await store.put(Data("ONE".utf8), id: "1", in: "a", date: Date(timeIntervalSince1970: 3))
        }
        let store = try SQLiteStore(url: url)
        #expect(try await store.list("a").map { String(decoding: $0, as: UTF8.self) } == ["ONE", "two"])
        #expect(try await store.get("x' OR '1'='1", in: "b") != nil)
        try await store.delete("1", in: "a")
        try await store.put(Data("3".utf8), id: "T1|x", in: "a", date: Date())
        try await store.delete(prefix: "T1|", in: "a")
        try await store.deleteAll(in: "b")
        #expect(try await store.list("a").count == 1)
        #expect(try await store.list("b").isEmpty)
    }

    @Test func checksumsMatchGitAndSHA256() async throws {
        let url = URL.temporaryDirectory.appending(path: UUID().uuidString)
        try Data("hello\n".utf8).write(to: url)
        let checker = IntegrityChecker()
        // `git hash-object` and `sha256sum` of "hello\n".
        #expect(try await checker.matches(url, HubFile(path: "a", size: 6, checksum: .gitBlob("ce013625030ba8dba906f756967f9e9ca394464a"))))
        #expect(try await checker.matches(url, HubFile(path: "a", size: 6, checksum: .sha256("5891b5b522d5df086d0ff0b110fbd9d21bb4fc7163af34d08286a2e846f6be03"))))
        #expect(try await !checker.matches(url, HubFile(path: "a", size: 6, checksum: .sha256("00"))))
    }
}

@Suite struct TextAnalystTests {
    @Test func condensesLongTextsAndFencesThem() async throws {
        let generator = ScriptedGenerator(["note 1299"])
        let analyst = TextAnalyst(generator: generator, language: .english)
        let long = String(repeating: "price list line\n", count: 1500)
        let (text, _) = try await analyst.run("compare", on: [long, "short"], report: { _ in })
        #expect(text.contains("note"))
        #expect(generator.requests.count > 2, "The long text is read in parts")
        #expect(generator.requests.all.allSatisfy { $0.turns[1].text.contains("<<<DATA") && $0.turns[0].text == PromptGuard.rule })
    }

    @Test func chunksLoseNothing() {
        let text = (1...400).map { "line \($0)" }.joined(separator: "\n") + "\n" + String(repeating: "x", count: 900)
        let chunks = TextAnalyst.chunks(text, size: 300)
        #expect(chunks.allSatisfy { $0.count <= 302 })
        #expect(chunks.joined().filter { $0 != "\n" } == text.filter { $0 != "\n" })
    }
}

@Suite @MainActor struct InterfaceTests {
    @Test func everySkillFitsItsManifest() async throws {
        let app = AppModel(backends: [])
        await app.start()
        #expect(app.startupProblem == nil)
        let tools = await app.registry.descriptors()
        #expect(tools.count == 30)
        for language in [CommandLanguage.arabic, .english] {
            let t = Strings(language)
            for tool in tools {
                #expect(t.optional("tool.\(tool.id)") != nil, "\(tool.id) has no name")
                if let key = tool.limitation { #expect(t.optional(key) != nil, "\(key) has no text") }
            }
        }
    }

    @Test func aCommandDuringAColdStartWaitsForTheTools() async throws {
        let app = AppModel(backends: [])
        // Nothing has been started yet, as when someone types faster than the app launches.
        app.session.send("turn off wifi")
        app.session.send("list my reminders")
        for _ in 0..<200 where app.session.tasks.isEmpty { try await Task.sleep(for: .milliseconds(50)) }
        #expect(app.session.tasks.first?.graph.steps.first?.toolID == ToolID.remindersList)
        app.session.stopAll()
    }

    @Test func languagesFollowTheAppNotThePhone() {
        #expect(Strings(.arabic)("stop") == "إيقاف")
        #expect(Strings(.english)("stop") == "Stop")
        #expect(Strings(.arabic).direction == .rightToLeft)
        #expect(Strings(.mixed).language == .arabic)
    }

    /// Lays real screens out at the largest text size in both directions. An unbounded layout or a
    /// missing environment value would crash here.
    @Test(arguments: [CommandLanguage.arabic, .english])
    func screensSurviveTheLargestText(_ language: CommandLanguage) async throws {
        let app = AppModel(backends: [])
        app.settings.values.language = language == .arabic ? .arabic : .english
        app.settings.values.hasFinishedOnboarding = true
        let strings = Strings(language)
        func render(_ view: some View) -> UIImage? {
            let host = UIHostingController(
                rootView: view.environment(app).environment(\.strings, strings).environment(\.layoutDirection, strings.direction)
                    .environment(\.dynamicTypeSize, .accessibility5))
            host.view.frame = CGRect(x: 0, y: 0, width: 440, height: 956)
            host.view.layoutIfNeeded()
            return UIGraphicsImageRenderer(bounds: host.view.bounds).image { host.view.layer.render(in: $0.cgContext) }
        }
        #expect(render(HomeView()) != nil)
        #expect(render(ModelsView()) != nil)
        #expect(render(HistoryView()) != nil)
        #expect(render(SettingsView()) != nil)
    }

    /// WCAG AA: 4.5 to 1 for every text colour on every background, tinted pills included.
    @Test(arguments: [UIUserInterfaceStyle.light, .dark])
    func textIsReadable(_ style: UIUserInterfaceStyle) {
        let traits = UITraitCollection(userInterfaceStyle: style)
        func channels(_ color: Color) -> [CGFloat] {
            var (red, green, blue, alpha): (CGFloat, CGFloat, CGFloat, CGFloat) = (0, 0, 0, 0)
            UIColor(color).resolvedColor(with: traits).getRed(&red, green: &green, blue: &blue, alpha: &alpha)
            return [red, green, blue]
        }
        func light(_ color: [CGFloat]) -> CGFloat {
            let linear = color.map { $0 <= 0.03928 ? $0 / 12.92 : pow(($0 + 0.055) / 1.055, 2.4) }
            return 0.2126 * linear[0] + 0.7152 * linear[1] + 0.0722 * linear[2]
        }
        func contrast(_ a: [CGFloat], _ b: [CGFloat]) -> CGFloat { (max(light(a), light(b)) + 0.05) / (min(light(a), light(b)) + 0.05) }
        for text in [Palette.ink, Palette.secondary, Palette.accent, Palette.slate, Palette.good, Palette.caution, Palette.bad].map(channels) {
            for back in [Palette.background, Palette.surface, Palette.raised].map(channels) {
                #expect(contrast(text, back) >= 4.5)
                #expect(contrast(text, zip(back, text).map { $0 * 0.88 + $1 * 0.12 }) >= 4.5)
            }
        }
        #expect(contrast(channels(Palette.onAccent), channels(Palette.accent)) >= 4.5)
        #expect(contrast(channels(Palette.onAccent), channels(Palette.bad)) >= 4.5)
    }

    @Test func approvalsShowTheRealValues() {
        let tool = CalendarTools.make().first { $0.descriptor.id == ToolID.remindersCreate }?.descriptor
        guard let tool else {
            Issue.record("No such tool")
            return
        }
        let fields = TaskNarrator(t: Strings(.english)).fields(["title": "Pay rent", "due": "2026-07-17T17:00:00Z", "has_time": true], of: tool)
        #expect(fields.map(\.label) == ["Title", "Due", "Alert at the exact time"])
        #expect(fields[0].value == "Pay rent")
        #expect(fields[1].value.contains("July"))
    }
}
#endif
