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
        let deadline = ProcessInfo.processInfo.systemUptime + 48
        while ProcessInfo.processInfo.systemUptime < deadline {
            if app.staticTexts["editor.library.3.3"].exists {
                print("EDITOR_LIBRARY_ACCESS_OK")
                return
            }
            for owner in [system, app] {
                let full = owner.buttons["Allow Full Access"]
                if full.exists && full.isHittable {
                    full.tap()
                    break
                }
                let prompt = owner.alerts.firstMatch
                guard prompt.exists, prompt.staticTexts.matching(
                    NSPredicate(format: "label CONTAINS[c] %@", "photo")
                ).count > 0 else { continue }
                let allow = prompt.buttons.matching(grant).firstMatch
                if allow.exists && allow.isHittable {
                    allow.tap()
                    break
                }
            }
            try await Task.sleep(nanoseconds: 350_000_000)
        }
        let messages = app.staticTexts.allElementsBoundByIndex.map(\.label).filter { $0.hasPrefix("Library access") }
        let options = (system.alerts.buttons.allElementsBoundByIndex + app.alerts.buttons.allElementsBoundByIndex).map(\.label)
        XCTFail("Simulator did not authorize Photos. Results \(messages), options \(options)")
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
