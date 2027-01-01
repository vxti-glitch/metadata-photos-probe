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
        var boundaryLabels = Set<String>()
        var anonymousHits = 0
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
            if category == "hit", (screen == "settings" || screen == "defaults") {
                if let elem = issue.element {
                    if (elem.elementType == .button || elem.elementType == .switch),
                       !elem.label.isEmpty, frame.width >= 44, frame.height > 0, frame.height < 44 {
                        boundaryLabels.insert(elem.label)
                        print("QA_CHECK audit-candidate-\(screen)-\(rect)-r\(role)")
                        return true
                    }
                } else {
                    anonymousHits += 1
                    print("QA_CHECK audit-unattributed-\(screen)")
                    return true
                }
            }
            print("QA_FAIL audit-\(screen)-\(category)-\(rect)-r\(role)-empty\(blank)-hit\(reachable)")
            self.findings += 1
            // Aggregate all issues so a failure does not truncate the next screen.
            return true
        }
        RunLoop.current.run(until: Date().addingTimeInterval(1.2))
        if anonymousHits > 0 || !boundaryLabels.isEmpty {
            try verifyBoundaryHit(screen, implicated: boundaryLabels, anonymous: anonymousHits)
        }
        print("QA_CHECK audited-\(screen)")
    }

    private func dragList(by distance: CGFloat) {
        let window = app.windows.firstMatch
        let h = max(1, window.frame.height)
        let dy = max(-0.51, min(0.51, distance / h))
        let center: CGFloat = h < 500 ? 0.57 : 0.54
        let start = window.coordinate(withNormalizedOffset: CGVector(dx: 0.42, dy: center + dy / 2))
        let stop = window.coordinate(withNormalizedOffset: CGVector(dx: 0.42, dy: center - dy / 2))
        start.press(forDuration: 0.08, thenDragTo: stop, withVelocity: .slow, thenHoldForDuration: 0.24)
        RunLoop.current.run(until: Date().addingTimeInterval(0.65))
    }

    // Flutter exposes the visible intersection of a scrollable row through
    // XCTest. A partial row must be located again and measured in full. A
    // second Apple audit must pass at the new position, including other rows.
    private func verifyBoundaryHit(_ screen: String, implicated: Set<String>, anonymous: Int) throws {
        let regions = ["settings": "App settings", "defaults": "Editing & saving options"]
        guard let regionName = regions[screen] else {
            findings += 1
            print("QA_FAIL hit-outside-list-\(screen)")
            return
        }
        let region = item(regionName, exact: true)
        guard region.exists, region.frame.height > 200 else {
            findings += 1
            print("QA_FAIL hit-no-region-\(screen)")
            return
        }
        let bounds = region.frame
        var labels = implicated
        var direction: CGFloat = 0
        var clipped = 0
        var edgeLabels = Set<String>()
        for control in app.buttons.allElementsBoundByIndex + app.switches.allElementsBoundByIndex {
            guard control.exists else { continue }
            let rect = control.frame
            guard rect.width > 0, rect.height > 0, rect.intersects(bounds),
                  min(rect.width, rect.height) < 44 else { continue }
            let atTop = abs(rect.minY - bounds.minY) <= 2
            let atBottom = abs(rect.maxY - bounds.maxY) <= 2
            let name = control.label
            guard atTop != atBottom, !name.isEmpty, rect.width >= 44 else {
                findings += 1
                print("QA_FAIL small-interior-\(screen)-\(Int(rect.width))-\(Int(rect.height))")
                continue
            }
            clipped += 1
            direction = atBottom ? 1 : -1
            labels.insert(name)
            edgeLabels.insert(name)
            print("QA_CHECK edge-\(screen)-\(Int(rect.minY))-\(Int(rect.height))")
        }
        guard implicated.isSubset(of: edgeLabels), clipped >= anonymous, clipped > 0, !labels.isEmpty, direction != 0 else {
            findings += 1
            print("QA_FAIL unresolved-hit-\(screen)-clipped\(clipped)-anonymous\(anonymous)")
            return
        }
        moment(screen + "-edge")
        for step in 0..<5 {
            dragList(by: direction * (step == 0 ? 94 : 53))
            var verified = 0
            for name in labels {
                let target = item(name, exact: true)
                guard target.exists else { continue }
                let frame = target.frame
                print("QA_CHECK target-\(screen)-\(step)-\(Int(frame.width))-\(Int(frame.height))")
                if frame.height >= 44, frame.width >= 44, bounds.insetBy(dx: -1, dy: -1).contains(frame),
                   target.isHittable { verified += 1 }
            }
            guard verified == labels.count else { continue }
            var errors = 0
            try app.performAccessibilityAudit(for: .hitRegion) { _ in
                errors += 1
                return true
            }
            if errors == 0 {
                print("QA_LIMIT clipped-hit-\(screen)-remeasured\(verified)-audit-passed")
                moment(screen + "-full")
                return
            }
        }
        findings += 1
        print("QA_FAIL hit-recheck-\(screen)")
    }

    private func scrollTo(_ label: String, _ name: String) -> XCUIElement {
        let target = item(label)
        let nearTop = ["options", "option", "appearance", "defaults"].contains(name)
        if nearTop {
            _ = target.waitForExistence(timeout: 4)
            RunLoop.current.run(until: Date().addingTimeInterval(0.55))
        }
        for step in 0..<13 {
            if target.exists, target.isHittable, (!nearTop || target.frame.height >= 44) { return target }
            if step == 4 || step == 10 { moment("scroll-" + name + (step == 4 ? "-first" : "-later")) }
            var travel = min(app.frame.height * 0.42, 300)
            if target.exists, target.frame.height > 0 {
                travel = target.frame.midY < app.frame.midY ? -134 : 134
            } else if nearTop && (step < 2 || step == 6 || step == 7) {
                travel = -travel
            }
            dragList(by: travel)
        }
        moment("miss-" + name)
        XCTFail("Expected tappable \(name)")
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
        app.launchArguments = ["-AppleLanguages", "(en)", "-AppleLocale", "en_GB", "--qa-reset", "--qa-clock"]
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
        _ = see("Default camera", "options-open", timeout: 18)
        RunLoop.current.run(until: Date().addingTimeInterval(0.65))
        _ = scrollTo("Use last ranges", "options")
        try inspect("defaults")
        // A Dynamic Type audit changes the text scale several times. Wait
        // for the same enabled switch to settle, tap once, then give storage
        // time to finish. A second tap could mask a missed or delayed change.
        let opt = scrollTo("Use last ranges", "option")
        let deadlineForLayout = ProcessInfo.processInfo.systemUptime + 10
        var prior = CGRect.null
        var stable = 0
        repeat {
            RunLoop.current.run(until: Date().addingTimeInterval(0.35))
            let rect = opt.exists ? opt.frame : CGRect.null
            if !rect.isNull && rect == prior && opt.isHittable && opt.isEnabled {
                stable += 1
            } else {
                stable = 0
            }
            prior = rect
        } while stable < 3 && ProcessInfo.processInfo.systemUptime < deadlineForLayout
        guard stable >= 3, (opt.value as? String) == "0" else {
            moment("switch-unready")
            return XCTFail("Expected the original switch to settle off")
        }
        let t0 = ProcessInfo.processInfo.systemUptime
        opt.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.5)).tap()
        var changed = false
        repeat {
            RunLoop.current.run(until: Date().addingTimeInterval(0.25))
            changed = opt.exists && opt.isEnabled && opt.value as? String == "1"
        } while !changed && ProcessInfo.processInfo.systemUptime - t0 < 12
        RunLoop.current.run(until: Date().addingTimeInterval(0.45))
        moment("changed")
        XCTAssertTrue(changed && opt.isEnabled && opt.value as? String == "1")
        print("QA_CHECK switch-value")
        print("QA_CHECK switch-ms-\(Int((ProcessInfo.processInfo.systemUptime - t0) * 1000))")
        let wide = rotate(.landscapeRight, "defaults-wide")
        _ = scrollTo("Pause batch on error", "pause")
        moment(wide ? "end-wide" : "end-still-portrait")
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
