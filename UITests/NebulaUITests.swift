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

    private func say(_ text: String, in app: XCUIApplication, send: String) {
        let field = app.textViews.firstMatch.exists ? app.textViews.firstMatch : app.textFields.firstMatch
        XCTAssertTrue(field.waitForExistence(timeout: 20))
        field.tap()
        field.typeText(text)
        app.buttons[send].firstMatch.tap()
    }

    private func expectText(_ text: String, in app: XCUIApplication, timeout: TimeInterval = 25) {
        let match = app.staticTexts.containing(NSPredicate(format: "label CONTAINS %@", text)).firstMatch
        XCTAssertTrue(match.waitForExistence(timeout: timeout), "Expected “\(text)” on screen")
    }

    func testReminderIsCreatedProvenAndCorrected() {
        let app = launch()
        say("Remind me to pay the rent tomorrow at 5pm", in: app, send: "Send")
        expectText("Reminder saved: pay the rent", in: app)
        snap("reminder-en")
        say("actually make it Friday", in: app, send: "Send")
        expectText("Friday", in: app)
        app.buttons.containing(NSPredicate(format: "label CONTAINS 'Done and proven'")).firstMatch.tap()
        expectText("Change a reminder", in: app)
        snap("task-en")
    }

    func testArabicCommandAndMirroredLayout() {
        let app = launch("arabic", appearance: "light")
        snap("home-ar-light")
        say("ذكرني بكرا الساعة 6 المسا اشتري خبز", in: app, send: "إرسال")
        expectText("حُفظ التذكير", in: app)
        snap("reminder-ar")
        let tabs = app.tabBars.buttons
        if tabs.count >= 5 {
            XCTAssertGreaterThan(tabs["الوكيل"].frame.midX, tabs["الإعدادات"].frame.midX, "The first tab is on the right in Arabic")
        }
    }

    func testRiskyActionWaitsForApproval() {
        let app = launch()
        say("run shortcut Good Night", in: app, send: "Send")
        XCTAssertTrue(app.buttons["Allow once"].waitForExistence(timeout: 20))
        expectText("Good Night", in: app)
        snap("approval-en")
        app.buttons["Don't allow"].tap()
        expectText("You didn't allow this action", in: app)
    }

    func testLimitsAreExplained() {
        let app = launch()
        say("turn off wifi", in: app, send: "Send")
        expectText("iOS doesn't let apps switch Wi-Fi", in: app)
        expectText("Make a shortcut", in: app)
        app.buttons["New conversation"].tap()
        say("why is the sky blue?", in: app, send: "Send")
        expectText("This needs a language model", in: app)
        snap("needs-model-en")
    }

    func testEveryScreenOpens() {
        for (language, appearance) in [("arabic", "dark"), ("english", "light")] {
            for tab in ["agent", "tasks", "workspace", "models", "settings"] {
                let app = launch(language, appearance: appearance, tab: tab)
                XCTAssertTrue(app.wait(for: .runningForeground, timeout: 20))
                sleep(2)
                snap("\(tab)-\(language)-\(appearance)")
            }
        }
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
