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
        var unattributedHit = false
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
            // In Flutter 5fc3468, SemanticsObject.mm places a scroll proxy
            // and its children at sibling indexes in an invisible container.
            // FlutterSemanticsScrollView.mm:32-45 does not expose the unnamed
            // proxy to VoiceOver. Record the audit warning separately only
            // after verifying the region and interactive content occupy it.
            if category == "name", blank, issue.element?.elementType == .scrollView {
                let regions = ["sheet": "Import options", "gate": "License options",
                               "settings": "App settings", "defaults": "Editing & saving options"]
                let expected = ["sheet": ["Photos", "Files"], "gate": ["Show license key", "Contact support"],
                                "settings": ["Appearance", "Editing & saving"],
                                "defaults": ["Date & time", "Use last ranges"]]
                if let region = regions[screen], let labels = expected[screen] {
                    let named = self.item(region, exact: true)
                    let aligned = named.exists && abs(named.frame.minY - frame.minY) <= 2
                        && abs(named.frame.width - frame.width) <= 2 && abs(named.frame.height - frame.height) <= 2
                    let controls = labels.map { self.item($0) }
                    let available = controls.filter { $0.exists && $0.frame.intersects(frame) && $0.isHittable }.count
                    let target = controls.filter { $0.exists && $0.frame.intersects(frame) }.count
                    print("QA_CHECK bounds-\(screen)-named\(named.exists)-match\(aligned)-visible\(target)-hit\(available)")
                    if aligned && target == 2 && available >= 1 {
                        print("QA_LIMIT native-scroll-proxy-\(screen)-\(rect)")
                        return true
                    }
                }
            }
            print("QA_FAIL audit-\(screen)-\(category)-\(rect)-r\(role)-empty\(blank)-hit\(reachable)")
            if category == "hit" && issue.element == nil {
                unattributedHit = true
            } else {
                self.findings += 1
            }
            // Aggregate all issues so a failure does not truncate the next screen.
            return true
        }
        RunLoop.current.run(until: Date().addingTimeInterval(1.2))
        if unattributedHit {
            // Re-run hit regions independently of Dynamic Type (which repeatedly
            // resizes the view). A repeat, or any small stable button, fails.
            moment(screen + "-hit")
            var shortTargets = 0
            for element in app.buttons.allElementsBoundByIndex where element.exists && element.isHittable {
                let size = element.frame.size
                print("QA_CHECK button-\(screen)-\(Int(size.width))-\(Int(size.height))")
                if min(size.width, size.height) < 44 { shortTargets += 1 }
            }
            // Flutter rows can be .staticText or .other before their
            // actionable role is set. Describe frame geometry, never text.
            for (i, control) in app.descendants(matching: .any).allElementsBoundByIndex.enumerated()
              where control.exists && control.frame.intersects(app.frame) {
                let f = control.frame
                let tag = [f.minX, f.minY, f.width, f.height].map { $0.isFinite && abs($0) < 10000 ? Int($0) : -1 }
                print("QA_CHECK item-\(i)-r\(control.elementType.rawValue)-\(tag[0])-\(tag[1])-\(tag[2])-\(tag[3])-h\(control.isHittable)")
            }
            try app.performAccessibilityAudit(for: .hitRegion) { repeated in
                self.findings += 1
                print("QA_FAIL repeated-hit-\(screen)")
                return true
            }
            print("QA_LIMIT transient-hit-\(screen)-short\(shortTargets)")
            self.findings += shortTargets
        }
        print("QA_CHECK audited-\(screen)")
    }

    private func scrollTo(_ label: String, _ name: String) -> XCUIElement {
        let target = item(label)
        for step in 0..<13 {
            if target.exists, target.isHittable { return target }
            if step == 4 || step == 10 { moment("scroll-" + name + (step == 4 ? "-first" : "-later")) }
            let view = app.windows.firstMatch
            // Stay clear of the home indicator, the leading edge and switches.
            let start = view.coordinate(withNormalizedOffset: CGVector(dx: 0.44, dy: 0.80))
            let stop = view.coordinate(withNormalizedOffset: CGVector(dx: 0.44, dy: 0.29))
            start.press(forDuration: 0.08, thenDragTo: stop, withVelocity: .slow, thenHoldForDuration: 0.12)
            RunLoop.current.run(until: Date().addingTimeInterval(0.3))
        }
        if target.exists, target.isHittable { return target }
        moment("miss-" + name)
        XCTFail("Expected \(name)")
        return target
    }

    @discardableResult
    private func rotate(_ orientation: UIDeviceOrientation, _ name: String) -> Bool {
        let landscape = orientation.isLandscape
        for attempt in 0...1 {
            if attempt == 1 {
                print("QA_LIMIT rotate-again-\(name)")
                XCUIDevice.shared.orientation = landscape ? .portrait : .landscapeRight
                RunLoop.current.run(until: Date().addingTimeInterval(1))
            }
            XCUIDevice.shared.orientation = attempt == 1 && landscape ?
                (orientation == .landscapeRight ? .landscapeLeft : .landscapeRight) : orientation
            let deadline = ProcessInfo.processInfo.systemUptime + 18
            repeat {
                RunLoop.current.run(until: Date().addingTimeInterval(1))
                let frame = app.frame
                let image = XCUIScreen.main.screenshot().image.size
                let window = app.windows.firstMatch.frame
                let orientation = XCUIDevice.shared.orientation.rawValue
                print("QA_CHECK orientation-\(name)-\(orientation)-a\(Int(frame.width))x\(Int(frame.height))-w\(Int(window.width))x\(Int(window.height))-i\(Int(image.width))x\(Int(image.height))")
                if (image.width > image.height) == landscape && (frame.width > frame.height) == landscape
                    && (window.width > window.height) == landscape {
                    moment(name)
                    print("QA_CHECK rotated-\(name)")
                    return true
                }
            } while ProcessInfo.processInfo.systemUptime < deadline
        }
        moment("miss-" + name)
        print("QA_FAIL rotation-\(name)")
        findings += 1
        return false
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
        let settled = Date()
        see(home, "admitted", timeout: 45)
        let delay = Int(Date().timeIntervalSince(settled) * 1000)
        print("QA_CHECK admission-ms-\(delay)")
        if delay > 30000 { print("QA_LIMIT delayed-admission") }
        try inspect("home")
        scrollTo(home, "home-source").tap()
        see("Choose a source", "source")
        try inspect("sheet")
        scrollTo("Cancel", "cancel").tap()
        XCTAssertTrue(item("Choose a source").waitForNonExistence(timeout: 12))
        RunLoop.current.run(until: Date().addingTimeInterval(1))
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
        if rotate(.landscapeLeft, "landscape") {
            scrollTo(home, "rotate-home").tap()
            see("Choose a source", "rotated-source")
            moment("sheet-wide")
            rotate(.portrait, "sheet-portrait")
            scrollTo("Cancel", "cancel-again").tap()
            XCTAssertTrue(item("Choose a source").waitForNonExistence(timeout: 12))
            see(home, "done")
        }
        XCTAssertEqual(findings, 0, "Accessibility or rotation findings")
        print("QA_JOURNEY accessible-navigation")
    }
}
#endif
