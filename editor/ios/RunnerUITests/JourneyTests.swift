// Swift 5 · JourneyTests.swift · iOS 17 or later, disposable remote QA simulator.
import XCTest

#if targetEnvironment(simulator) && EDITOR_REMOTE_QA
@MainActor
final class JourneyTests: XCTestCase {
    private let app = XCUIApplication()
    private let home = "Select photos or videos"

    private func launch(_ options: String...) {
        continueAfterFailure = false
        app.launchArguments = ["-AppleLanguages", "(en)", "-AppleLocale", "en_US"] + options
        app.launch()
        print("QA_ACT launch")
    }

    private func item(_ text: String, exact: Bool = false) -> XCUIElement {
        app.descendants(matching: .any).matching(NSPredicate(
            format: exact ? "label ==[c] %@" : "label CONTAINS[c] %@", text
        )).firstMatch
    }

    private func moment(_ name: String) {
        let shot = XCTAttachment(screenshot: XCUIScreen.main.screenshot())
        shot.name = "qa-" + name
        shot.lifetime = .keepAlways
        add(shot)
        print("QA_SCREEN \(name)")
    }

    @discardableResult
    private func see(_ label: String, _ name: String, exact: Bool = false,
                     timeout: TimeInterval = 14) -> XCUIElement {
        let view = item(label, exact: exact)
        if !view.waitForExistence(timeout: timeout) {
            print("QA_MISS \(name)")
            moment("missing-" + name)
            XCTFail("Missing stage \(name)")
        }
        print("QA_CHECK \(name)")
        return view
    }

    private func tap(_ label: String, _ name: String, exact: Bool = false) {
        let target = see(label, name, exact: exact)
        if !target.isHittable {
            app.swipeUp()
            print("QA_ACT scroll")
        }
        XCTAssertTrue(target.isHittable)
        target.tap()
        print("QA_TAP \(name)")
    }

    private func enter(_ value: String, capture: Bool = false) {
        let field = app.secureTextFields.firstMatch
        guard field.waitForExistence(timeout: 6) else {
            moment("missing-field")
            return XCTFail("Missing secure entry")
        }
        field.tap()
        print("QA_TAP secure-input")
        if capture { moment("keyboard") }
        field.typeText(value + "\n")
        print("QA_ACT submit")
    }

    private func activate() {
        launch("--qa-reset")
        see("Activate Metadata Editor", "fresh", timeout: 25)
        enter("sample")
        see(home, "home", timeout: 25)
    }

    func testAdmissionAndAppearance() {
        launch("--qa-reset")
        defer { app.terminate() }
        see("Activate Metadata Editor", "start", timeout: 25)
        moment("activate")
        enter("wrong", capture: true)
        see("Check your key", "invalid")
        moment("invalid")
        XCTAssertFalse(item(home).exists)
        print("QA_JOURNEY rejected-input")
        // Invalid credentials are cleared by the real gate on a stored response.
        enter("sample")
        see(home, "home", timeout: 25)
        moment("home")
        print("QA_JOURNEY activated")
        tap("Settings", "settings")
        see("Appearance", "preferences")
        moment("settings")
        tap("Appearance", "open-appearance")
        see("Dark", "dark-choice", exact: true)
        moment("appearance")
        tap("Dark", "dark", exact: true)
        tap("Back to Settings", "close-appearance")
        see("History & storage", "dark-settings")
        moment("settings-dark")
        tap("Back to Home", "back-home")
        see(home, "dark-home")
        moment("home-dark")
        tap(home, "select")
        see("Choose a source", "sources")
        moment("source-sheet")
        app.swipeDown()
        print("QA_ACT dismiss-sources")
        let hidden = XCTNSPredicateExpectation(predicate: NSPredicate(format: "exists == false"),
                                                object: item("Choose a source"))
        wait(for: [hidden], timeout: 5)
        print("QA_JOURNEY settings-and-theme")
        XCUIDevice.shared.press(.home)
        XCTAssertTrue(app.wait(for: .runningBackground, timeout: 5) ||
                      app.wait(for: .runningBackgroundSuspended, timeout: 5))
        print("QA_ACT home-button")
        app.activate()
        see(home, "foreground")
        print("QA_ACT resume")
        app.terminate()
        print("QA_ACT terminate")
        launch("--qa-offline")
        see(home, "offline-cache", timeout: 25)
        moment("reopened")
        print("QA_JOURNEY offline-relaunch")
    }
}
#endif
