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
