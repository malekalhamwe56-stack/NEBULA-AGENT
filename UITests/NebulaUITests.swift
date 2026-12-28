import XCTest

/// Drives the real app: real tools, real Reminders and Calendar stores on the simulator, no mocks.
/// The workflow grants the permissions before the run.
@MainActor
final class NebulaUITests: XCTestCase {
    override func setUp() async throws { continueAfterFailure = false }

    private func launch(_ language: String = "english", appearance: String = "dark", tab: String = "agent", extra: [String] = []) -> XCUIApplication {
        let app = XCUIApplication()
        app.launchArguments = ["-ui-test", "-language", language, "-appearance", appearance, "-tab", tab] + extra
        app.launch()
        return app
    }

    private func snap(_ name: String) {
        let attachment = XCTAttachment(screenshot: XCUIScreen.main.screenshot())
        attachment.name = name
        attachment.lifetime = .keepAlways
        add(attachment)
    }

    /// Sends with the round button, or with the Send key of the keyboard.
    private func say(_ text: String, in app: XCUIApplication, withKeyboard: Bool = false) {
        let field = app.descendants(matching: .any)["command"].firstMatch
        XCTAssertTrue(field.waitForExistence(timeout: 20))
        field.tap()
        field.typeText(withKeyboard ? text + "\n" : text)
        if !withKeyboard { app.buttons["command.send"].tap() }
    }

    private func expectText(_ text: String, in app: XCUIApplication, timeout: TimeInterval = 25) {
        let match = app.staticTexts.containing(NSPredicate(format: "label CONTAINS %@", text)).firstMatch
        XCTAssertTrue(match.waitForExistence(timeout: timeout), "Expected “\(text)” on screen")
    }

    func testReminderIsCreatedProvenAndCorrected() {
        let app = launch()
        say("Remind me to pay the rent tomorrow at 5pm", in: app)
        expectText("Reminder saved: pay the rent", in: app)
        snap("reminder-en")
        say("actually make it Friday", in: app, withKeyboard: true)
        expectText("Friday", in: app)
        app.buttons.containing(NSPredicate(format: "label CONTAINS 'Done and proven'")).firstMatch.tap()
        expectText("Change a reminder", in: app)
        snap("task-en")
    }

    func testArabicCommandAndMirroredLayout() {
        let app = launch("arabic", appearance: "light")
        snap("home-ar-light")
        say("ذكرني بكرا الساعة 6 المسا اشتري خبز", in: app)
        expectText("حُفظ التذكير", in: app)
        snap("reminder-ar")
        let tabs = app.tabBars.buttons
        if tabs.count >= 5 {
            XCTAssertGreaterThan(tabs["الوكيل"].frame.midX, tabs["الإعدادات"].frame.midX, "The first tab is on the right in Arabic")
        }
    }

    func testRiskyActionWaitsForApproval() {
        let app = launch()
        say("run shortcut Good Night", in: app)
        XCTAssertTrue(app.buttons["Allow once"].waitForExistence(timeout: 20))
        expectText("Good Night", in: app)
        snap("approval-en")
        app.buttons["Don't allow"].tap()
        expectText("You didn't allow this action", in: app)
    }

    func testLimitsAreExplained() {
        let app = launch()
        say("turn off wifi", in: app)
        expectText("iOS doesn't let apps switch Wi-Fi", in: app)
        expectText("Make a shortcut", in: app)
        app.buttons["New conversation"].tap()
        say("why is the sky blue?", in: app)
        expectText("This needs a language model", in: app)
        snap("needs-model-en")
    }

    /// Apple's own audit: clipped text, weak contrast, small buttons and elements without a name.
    private func audit(_ app: XCUIApplication, _ screen: String) -> [String] {
        var found: [String] = []
        do {
            try app.performAccessibilityAudit(for: [.contrast, .hitRegion, .textClipped, .sufficientElementDescription]) { issue in
                let element = issue.element.map { "\($0.elementType.rawValue) “\($0.label)” \($0.frame)" } ?? "unknown element"
                found.append("AUDIT \(screen): \(issue.compactDescription) — \(element)")
                return true
            }
        } catch {
            found.append("AUDIT \(screen): could not run, \(error)")
        }
        found.forEach { print($0) }
        return found
    }

    func testEveryScreenOpensAndPassesTheAudit() {
        continueAfterFailure = true
        var issues: [String] = []
        for (language, appearance) in [("arabic", "dark"), ("english", "light")] {
            for tab in ["agent", "tasks", "workspace", "models", "settings"] {
                let app = launch(language, appearance: appearance, tab: tab)
                XCTAssertTrue(app.wait(for: .runningForeground, timeout: 20))
                sleep(2)
                snap("\(tab)-\(language)-\(appearance)")
                issues += audit(app, "\(tab)-\(language)-\(appearance)")
            }
        }
        XCTAssertTrue(issues.isEmpty, "\(issues.count) audit findings, listed above")
    }

    func testOnboardingVoiceAndCapabilitiesOpen() {
        _ = launch("arabic", extra: ["-onboarding"])
        sleep(2)
        snap("onboarding-ar")
        let voice = launch("arabic", extra: ["-voice"])
        XCTAssertTrue(voice.buttons["إغلاق"].waitForExistence(timeout: 20))
        sleep(2)
        snap("voice-ar")
        let settings = launch("arabic", tab: "settings")
        settings.staticTexts["الأذونات والقدرات"].firstMatch.tap()
        expectText("أذونات الآيفون", in: settings)
        snap("capabilities-ar")
    }
}
