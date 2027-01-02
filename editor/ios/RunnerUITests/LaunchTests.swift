// Swift 5 · LaunchTests.swift · iOS 17 · public screens on a disposable simulator
import XCTest

#if targetEnvironment(simulator)
@MainActor
final class LaunchTests: XCTestCase {
    private func element(_ app: XCUIApplication, _ label: String) -> XCUIElement {
        app.descendants(matching: .any)
            .matching(NSPredicate(format: "label CONTAINS[c] %@", label))
            .firstMatch
    }

    private func open(_ app: XCUIApplication, mode: String) throws {
        let start = ProcessInfo.processInfo.systemUptime
        if mode == "resume" {
            app.activate()
        } else {
            app.launch()
        }
        XCTAssertTrue(element(app, "Activate Metadata Editor").waitForExistence(timeout: 25),
                      "Expected an accessible activation screen with working secure storage")
        let elapsed = Int((ProcessInfo.processInfo.systemUptime - start) * 1000)
        print("EDITOR_LAUNCH \(mode) \(elapsed)ms")
        XCTAssertEqual(app.state, .runningForeground)
        XCTAssertFalse(element(app, "Check installation").exists)
    }

    #if EDITOR_DISPOSABLE_PHOTOS
    func testDisposableLibraryAccess() async throws {
        continueAfterFailure = false
        let app = XCUIApplication()
        app.launchArguments = ["-AppleLanguages", "(en)", "-AppleLocale", "en_US", "--editor-qa-photos"]
        app.launch()
        defer { app.terminate() }
        let system = XCUIApplication(bundleIdentifier: "com.apple.springboard")
        let grant = NSPredicate(format: "label IN %@", [
            "Allow Full Access", "Allow Access to All Photos", "Allow All Photos",
            "Allow Access to All", "Allow Access to All Photos and Videos", "Allow", "OK"
        ] as NSArray)
        // On a cold hosted simulator the system prompt can arrive after
        // the app's first frame by more than a minute. Require both grants.
        let started = ProcessInfo.processInfo.systemUptime
        let deadline = started + 140
        var reportedDelay = false
        while ProcessInfo.processInfo.systemUptime < deadline {
            if app.staticTexts["editor.library.3.3"].exists {
                print("QA_CHECK full-access-confirmed")
                print("EDITOR_LIBRARY_ACCESS_OK")
                return
            }
            if !reportedDelay && ProcessInfo.processInfo.systemUptime - started > 48 {
                reportedDelay = true
                print("QA_LIMIT delayed-library-prompt")
            }
            for owner in [system, app] {
                let full = owner.buttons["Allow Full Access"]
                if full.exists && full.isHittable {
                    full.tap()
                    print("QA_TAP allow-full")
                    break
                }
                let prompt = owner.alerts.firstMatch
                guard prompt.exists, prompt.staticTexts.matching(
                    NSPredicate(format: "label CONTAINS[c] %@", "photo")
                ).count > 0 else { continue }
                let allow = prompt.buttons.matching(grant).firstMatch
                if allow.exists && allow.isHittable {
                    allow.tap()
                    print("QA_TAP allow-photos")
                    break
                }
            }
            try await Task.sleep(nanoseconds: 350_000_000)
        }
        let failure = XCTAttachment(screenshot: XCUIScreen.main.screenshot())
        failure.name = "qa-authorization-missing"
        failure.lifetime = .keepAlways
        add(failure)
        XCTFail("The disposable library did not report full read and add access")
    }
    #endif

    func testActivationAfterColdRelaunchAndResume() throws {
        continueAfterFailure = false
        let app = XCUIApplication()
        app.launchArguments = ["-AppleLanguages", "(en)", "-AppleLocale", "en_US"]
        defer { app.terminate() }
        try open(app, mode: "start")
        let help = element(app, "Installation help")
        XCTAssertTrue(help.waitForExistence(timeout: 5))
        if !help.isHittable { app.swipeUp() }
        help.tap()
        XCTAssertTrue(element(app, "Open Zlarp updates").waitForExistence(timeout: 5))
        // Do not open external links, enter a key, or request library access.
        XCUIDevice.shared.press(.home)
        XCTAssertTrue(app.wait(for: .runningBackground, timeout: 6) ||
                      app.wait(for: .runningBackgroundSuspended, timeout: 6))
        try open(app, mode: "resume")
        XCTAssertTrue(element(app, "Open Zlarp updates").waitForExistence(timeout: 5))
        app.terminate()
        try open(app, mode: "relaunch")
        XCTAssertFalse(element(app, "Open Zlarp updates").exists)
        XCTAssertTrue(element(app, "Contact support").exists)
        let shot = XCTAttachment(screenshot: app.screenshot())
        shot.name = "Fresh activation after relaunch"
        shot.lifetime = .keepAlways
        add(shot)
    }
}
#endif
