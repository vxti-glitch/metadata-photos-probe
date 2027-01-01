// Swift 5 · LayoutTests.swift · XCUITest on a disposable iOS Simulator.
import XCTest
import UIKit

#if targetEnvironment(simulator) && EDITOR_REMOTE_QA
@MainActor
final class LayoutTests: JourneyBase {
    private var findings = 0

    private func inspect(_ screen: String) throws {
        RunLoop.current.run(until: Date().addingTimeInterval(0.8))
        moment(screen)
        let types: [(XCUIAccessibilityAuditType, String)] = [
            (.elementDetection, "elements"), (.hitRegion, "hit"), (.contrast, "contrast"),
            (.sufficientElementDescription, "name"), (.textClipped, "clip"),
            (.trait, "trait"), (.dynamicType, "type")
        ]
        let requested = types.reduce(XCUIAccessibilityAuditType()) { $0.union($1.0) }
        try app.performAccessibilityAudit(for: requested) { issue in
            let category = types.first { $0.0 == issue.auditType }?.1 ?? "other"
            // A screen location and type allow diagnosis without exporting UI text.
            let frame = issue.element?.frame ?? .zero
            let rect = [frame.minX, frame.minY, frame.width, frame.height]
                .map { $0.isFinite && abs($0) < 10000 ? String(Int($0)) : "none" }
                .joined(separator: "-")
            let role = issue.element?.elementType.rawValue ?? 0
            let blank = issue.element?.label.isEmpty == true
            let reachable = issue.element?.isHittable == true
            print("QA_FAIL audit-\(screen)-\(category)-\(rect)-r\(role)-empty\(blank)-hit\(reachable)")
            self.findings += 1
            // Aggregate all issues so a failure does not truncate the next screen.
            return true
        }
        print("QA_CHECK audited-\(screen)")
    }

    private func scrollTo(_ label: String, _ name: String) -> XCUIElement {
        let target = item(label)
        for _ in 0..<9 {
            if target.exists, target.isHittable { return target }
            app.swipeUp(velocity: .slow)
        }
        moment("miss-" + name)
        XCTFail("Expected \(name)")
        return target
    }

    private func rotate(_ orientation: UIDeviceOrientation, _ name: String) {
        let landscape = orientation.isLandscape
        XCUIDevice.shared.orientation = orientation
        let deadline = ProcessInfo.processInfo.systemUptime + 12
        repeat {
            let frame = app.frame
            if (frame.width > frame.height) == landscape {
                RunLoop.current.run(until: Date().addingTimeInterval(0.7))
                moment(name)
                return
            }
            RunLoop.current.run(until: Date().addingTimeInterval(0.3))
        } while ProcessInfo.processInfo.systemUptime < deadline
        moment("miss-" + name)
        XCTFail("Orientation did not change")
    }

    func testRotationAndAccessibility() throws {
        continueAfterFailure = false
        app.launchEnvironment["TZ"] = "Europe/London"
        app.launchArguments = ["-AppleLanguages", "(en)", "-AppleLocale", "en_GB", "--qa-reset"]
        app.launch()
        defer {
            XCUIDevice.shared.orientation = .portrait
            app.terminate()
        }
        see("Activate Metadata Editor", "fresh", timeout: 35)
        try inspect("gate")
        _ = scrollTo("Show license key", "input")
        enter("sample", capture: true)
        see(home, "admitted", timeout: 30)
        try inspect("home")
        rotate(.landscapeLeft, "landscape")
        scrollTo(home, "rotate-home").tap()
        see("Choose a source", "source")
        moment("sheet-wide")
        rotate(.portrait, "sheet-portrait")
        try inspect("sheet")
        scrollTo("Cancel", "cancel").tap()
        XCTAssertTrue(item("Choose a source").waitForNonExistence(timeout: 8))
        let settings = see("Settings", "open-settings", exact: true)
        let deadline = ProcessInfo.processInfo.systemUptime + 6
        while !settings.isHittable && ProcessInfo.processInfo.systemUptime < deadline {
            RunLoop.current.run(until: Date().addingTimeInterval(0.2))
        }
        if !settings.isHittable {
            moment("settings-anchor")
            // An iOS Flutter tooltip may temporarily shadow its button.
            print("QA_LIMIT settings-hit")
        }
        guard settings.exists, app.frame.contains(CGPoint(x: settings.frame.midX, y: settings.frame.midY)) else {
            return XCTFail("Settings anchor outside app after rotation")
        }
        settings.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.5)).tap()
        if !item("Appearance").waitForExistence(timeout: 5), settings.exists && settings.isHittable {
            print("QA_LIMIT settings-repeat")
            settings.tap()
        }
        _ = scrollTo("Appearance", "appearance")
        try inspect("settings")
        scrollTo("Editing & saving", "defaults").tap()
        _ = scrollTo("Use last ranges", "options")
        try inspect("defaults")
        let opt = scrollTo("Use last ranges", "option")
        let before = opt.value as? String
        opt.tap()
        RunLoop.current.run(until: Date().addingTimeInterval(0.6))
        moment("changed")
        let after = opt.value as? String
        if let before, let after {
            XCTAssertNotEqual(before, after)
            print("QA_CHECK switch-value")
        } else {
            print("QA_LIMIT switch-value")
        }
        rotate(.landscapeRight, "defaults-wide")
        _ = scrollTo("Pause batch on error", "pause")
        moment("end-wide")
        rotate(.portrait, "end")
        goBack("Back to Settings", name: "return-settings", destination: "Editing & saving")
        goBack("Back to Home", name: "return-home", destination: home)
        XCTAssertEqual(findings, 0, "Accessibility audit findings")
        print("QA_JOURNEY accessible-navigation")
    }
}
#endif
