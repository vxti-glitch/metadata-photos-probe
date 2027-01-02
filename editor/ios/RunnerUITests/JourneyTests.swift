// Swift 5 · JourneyTests.swift · iOS 17 or later, disposable remote QA simulator.
import XCTest

#if targetEnvironment(simulator) && EDITOR_REMOTE_QA
@MainActor
class JourneyBase: XCTestCase {
    let app = XCUIApplication()
    let home = "Select photos or videos"

    func launch(_ options: String...) {
        continueAfterFailure = false
        app.launchArguments = ["-AppleLanguages", "(en)", "-AppleLocale", "en_US"] + options
        app.launch()
        print("QA_ACT launch")
    }

    func item(_ text: String, exact: Bool = false) -> XCUIElement {
        app.descendants(matching: .any).matching(NSPredicate(
            format: exact ? "label ==[c] %@" : "label CONTAINS[c] %@", text
        )).firstMatch
    }

    func moment(_ name: String) {
        let shot = XCTAttachment(screenshot: XCUIScreen.main.screenshot())
        shot.name = "qa-" + name
        shot.lifetime = .keepAlways
        add(shot)
        print("QA_SCREEN \(name)")
    }

    @discardableResult
    func see(_ label: String, _ name: String, exact: Bool = false,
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

    func tap(_ label: String, _ name: String, exact: Bool = false) {
        let target = see(label, name, exact: exact)
        if !target.isHittable {
            app.swipeUp()
            print("QA_ACT scroll")
        }
        XCTAssertTrue(target.isHittable)
        target.tap()
        print("QA_TAP \(name)")
    }

    func goBack(_ label: String, name: String, destination: String) {
        let anchor = see(label, name, exact: true)
        // iOS can leave a tooltip up when the hosted simulator stalls during a press.
        anchor.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.5)).press(forDuration: 0.05)
        if !item(destination).waitForExistence(timeout: 5), anchor.exists && anchor.isHittable {
            print("QA_LIMIT repeated-\(name)")
            moment("held-" + name)
            anchor.tap()
        }
        see(destination, "after-" + name)
    }

    func enter(_ value: String, capture: Bool = false) {
        // Flutter may expose the obscured input as a generic accessibility node
        // before keyboard focus. Use its semantic frame, never the key value.
        let control = app.descendants(matching: .any).matching(
            NSPredicate(format: "identifier == %@ OR label ==[c] %@", "activation.key", "License key")
        ).firstMatch
        if control.waitForExistence(timeout: 5) {
            if !control.isHittable { app.swipeDown() }
            control.coordinate(withNormalizedOffset: CGVector(dx: 0.4, dy: 0.5)).tap()
        } else {
            let field = app.secureTextFields.firstMatch
            if field.exists {
                field.tap()
            } else {
                let suffix = see("Show license key", "field-anchor")
                suffix.coordinate(withNormalizedOffset: CGVector(dx: 0, dy: 0.5))
                    .withOffset(CGVector(dx: -48, dy: 0)).tap()
            }
        }
        print("QA_TAP secure-input")
        guard app.keyboards.firstMatch.waitForExistence(timeout: 10) else {
            moment("missing-keyboard")
            return XCTFail("Keyboard did not appear on the selected credential field")
        }
        if capture { moment("keyboard") }
        app.typeText(value)
        if capture { moment("masked") }
        app.typeText("\n")
        print("QA_ACT submit")
    }

    func requireFresh(_ name: String) {
        let welcome = "Activate Metadata Editor"
        let delayed = "Verification timed out"
        let state = app.descendants(matching: .any).matching(
            NSPredicate(format: "label CONTAINS[c] %@ OR label CONTAINS[c] %@", welcome, delayed)
        ).firstMatch
        // Record unusually slow runner starts separately, without restarting the app.
        let began = ProcessInfo.processInfo.systemUptime
        guard state.waitForExistence(timeout: 120) else {
            moment("missing-" + name)
            return XCTFail("No first-use result")
        }
        if ProcessInfo.processInfo.systemUptime - began > 25 { print("QA_LIMIT cold-activation-slow") }
        // Timed out locally before a key existed. Capture that condition and
        // drive the real retry control once. Every other state still fails.
        if item(delayed).exists {
            print("QA_LIMIT initial-check-timeout")
            XCTAssertFalse(item(home).exists)
            XCTAssertFalse(item("Show license key").exists)
            moment("cold-verification")
            tap("Retry verification", "retry-cold-check")
        }
        see(welcome, name, timeout: 30)
    }

    func activate() {
        launch("--qa-reset")
        requireFresh("fresh")
        enter("sample")
        see(home, "home", timeout: 25)
    }

}

@MainActor
final class JourneyTests: JourneyBase {
    // Scroll by less than one page so a short row cannot be skipped on SE.
    @discardableResult
    private func reveal(_ label: String, _ step: String) -> XCUIElement {
        let match = item(label)
        for _ in 0..<6 {
            if match.waitForExistence(timeout: 1), match.isHittable {
                print("QA_CHECK \(step)")
                return match
            }
            let origin = app.coordinate(withNormalizedOffset: CGVector(dx: 0.55, dy: 0.74))
            let end = app.coordinate(withNormalizedOffset: CGVector(dx: 0.55, dy: 0.33))
            origin.press(forDuration: 0.06, thenDragTo: end, withVelocity: .slow, thenHoldForDuration: 0.1)
        }
        moment("missing-" + step)
        XCTFail("Missing control \(step)")
        return match
    }

    private func reviewLicenseRestore() {
        tap("License", "license-settings", exact: true)
        see("Activated on this iPhone", "live-status")
        moment("license-verified")
        reveal("Restore license", "restore-valid").tap()
        print("QA_TAP restore-saved")
        see("Using saved verification", "cached-status")
        XCTAssertFalse(item("License verified.").exists)
        XCTAssertFalse(item("Activated on this iPhone").exists)
        moment("license-cached")
        reveal("Troubleshooting", "linked-troubleshooting").tap()
        see("Back to License", "link-origin", exact: true)
        moment("linked-diagnostics")
        reveal("License & restore", "return-license").tap()
        see("Back to Settings", "link-unwound", exact: true)
        see("Using saved verification", "cached-return")
        goBack("Back to Settings", name: "close-license", destination: "Appearance")
        moment("license-return")
        print("QA_JOURNEY cached-restore-and-back")
    }

    private func reviewHelpAndDiagnostics() {
        reveal("Error Codes & Fixes", "guide-link").tap()
        see("Error reference guide", "guide")
        if item("Browse all errors").exists { tap("Browse all errors", "expand-catalog") }
        moment("guide")
        let search = app.textFields.firstMatch
        XCTAssertTrue(search.waitForExistence(timeout: 8))
        if !search.isHittable { app.swipeUp() }
        XCTAssertTrue(search.isHittable)
        search.doubleTap()
        XCTAssertTrue(app.keyboards.firstMatch.waitForExistence(timeout: 8))
        app.typeText("ver-01")
        see("Clear search", "populated-search")
        moment("guide-keyboard")
        app.typeText("\n")
        XCTAssertTrue(app.keyboards.firstMatch.waitForNonExistence(timeout: 8))
        let result = reveal("A copy failed verification", "matched-code")
        moment("matched-code")
        result.tap()
        reveal("What to try", "remedy")
        moment("remedy")
        goBack("Back to Settings", name: "close-help", destination: "Error Codes & Fixes")
        print("QA_JOURNEY error-reference")

        reveal("Diagnostics", "diagnostics-link").tap()
        let run = see("Run diagnostics", "diagnostics")
        moment("checks")
        run.tap()
        see("Check results", "checks-done")
        reveal("NET-01", "limited-service")
        // Each result must be readable as a separate accessibility stop.
        for (name, marker) in [("Temporary storage", "storage-check"),
                               ("Workspace database", "ledger-check"),
                               ("JPEG write and readback", "engine-check")] {
            let row = reveal(name, marker)
            let lines = row.label.split(whereSeparator: { $0.isNewline }).joined(separator: " ")
            moment(marker)
            XCTAssertEqual(lines, name + " Passed")
        }
        moment("checks-done")
        goBack("Back to Settings", name: "close-checks", destination: "Diagnostics")
        print("QA_JOURNEY service-and-device-checks")
    }

    func testAdmissionAndAppearance() {
        launch("--qa-reset", "--qa-offline-on-restore")
        defer { app.terminate() }
        requireFresh("start")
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
        moment("dark-appearance")
        goBack("Back to Settings", name: "close-appearance", destination: "Editing & saving")
        moment("settings-dark")
        reviewLicenseRestore()
        reviewHelpAndDiagnostics()
        goBack("Back to Home", name: "back-home", destination: home)
        moment("home-dark")
        tap(home, "select")
        see("Choose a source", "sources")
        moment("source-sheet")
        tap("Cancel", "dismiss-sources", exact: true)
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

        // Reopen the same ledger while a disposable second connection holds
        // it. Switching to Home releases only that connection. No mock reply.
        app.terminate()
        launch("--qa-offline", "--qa-locked-projects")
        see("read local projects", "workspace-read", timeout: 25)
        let retry = see("Retry startup", "retry-available")
        XCTAssertTrue(retry.isHittable)
        XCTAssertFalse(item(home).exists)
        XCTAssertFalse(item("Free up space").exists)
        XCTAssertFalse(item("Local history could not be saved").exists)
        moment("locked-projects")
        XCUIDevice.shared.press(.home)
        XCTAssertTrue(app.wait(for: .runningBackground, timeout: 6) ||
                      app.wait(for: .runningBackgroundSuspended, timeout: 6))
        app.activate()
        see("read local projects", "failure-retained", timeout: 25)
        tap("Retry startup", "retry-projects")
        see(home, "workspace-reopened", timeout: 25)
        XCTAssertFalse(item("Retry startup").exists)
        XCTAssertFalse(item("Free up space").exists)
        moment("projects-restored")
        tap("Settings", "recovered-settings")
        see("Appearance", "appearance-restored")
        see("Dark", "theme-restored")
        moment("restored-appearance")
        print("QA_JOURNEY startup-recovery")
    }
}
#endif
