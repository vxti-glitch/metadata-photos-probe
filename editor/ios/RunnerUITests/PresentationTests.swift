// Swift 5 · PresentationTests.swift · iOS Simulator · disposable Photos interface only.
import UIKit
import XCTest

#if targetEnvironment(simulator) && EDITOR_QA_PRESENTATION
@MainActor
final class PresentationTests: JourneyBase {
    // Photos can give a video an accessibility identity but a zero frame.
    // Locate this run's mint frame on purple without assuming a grid position.
    // Only a disposable simulator seeded with one such sample runs this test.
    private func sampleOnScreen(expanded: Bool = false) -> CGPoint? {
        guard let frame = XCUIScreen.main.screenshot().image.cgImage else { return nil }
        let width = 180, height = frame.height * width / frame.width
        var data = [UInt8](repeating: 0, count: width * height * 4)
        let drawn = data.withUnsafeMutableBytes { buffer -> Bool in
            guard let context = CGContext(data: buffer.baseAddress, width: width, height: height,
                                          bitsPerComponent: 8, bytesPerRow: width * 4,
                                          space: CGColorSpaceCreateDeviceRGB(),
                                          bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)
            else { return false }
            context.draw(frame, in: CGRect(x: 0, y: 0, width: width, height: height))
            return true
        }
        guard drawn else { return nil }
        var purple = Set<Int>(), mint = Set<Int>()
        for i in 0..<(width * height) {
            let r = Int(data[4 * i]), g = Int(data[4 * i + 1]), b = Int(data[4 * i + 2])
            if abs(r - 100) < 32 && abs(g - 232) < 31 && abs(b - 176) < 30 { mint.insert(i) }
            if abs(r - 82) < 34 && abs(g - 69) < 30 && abs(b - 156) < 32 { purple.insert(i) }
        }
        guard mint.count > 45, purple.count > 300 else { return nil }
        if expanded && purple.count < width * height / 7 { return nil }
        // Pick the center of a purple span bracketed by two mint vertical edges.
        var centers = [Int]()
        for i in mint {
            for distance in 15..<width where (i % width + distance) < width && mint.contains(i + distance) {
                let middle = i + distance / 2
                guard purple.contains(middle), purple.contains(middle - 4), purple.contains(middle + 4),
                      mint.contains(i + width), mint.contains(i + distance + width) else { continue }
                centers.append(middle)
                break
            }
        }
        guard centers.count >= 12 else { return nil }
        let center = centers.sorted()[centers.count / 2]
        return CGPoint(x: CGFloat(center % width) / CGFloat(width),
                       y: CGFloat(center / width) / CGFloat(height))
    }

    func testInformationInDisposablePhotos() {
        continueAfterFailure = false
        let photos = XCUIApplication(bundleIdentifier: "com.apple.mobileslideshow")
        // The shell preopens this unusually slow system application before XCTest.
        if photos.state != .runningForeground { photos.activate() }
        XCTAssertTrue(photos.wait(for: .runningForeground, timeout: 35))
        defer { photos.terminate() }
        print("QA_ACT open-photos")
        let all = photos.descendants(matching: .any)
        func panelIsVisible() -> Bool {
            all.matching(NSPredicate(format: "label CONTAINS[c] 'Adjust' OR label CONTAINS[c] '576' OR label CONTAINS[c] '30 FPS' OR label CONTAINS[c] 'Add a Caption'"))
                .firstMatch.waitForExistence(timeout: 5)
        }
        func button(_ names: [String]) -> XCUIElement? {
            photos.buttons.matching(NSPredicate(format: "label IN[c] %@", names as NSArray))
                .allElementsBoundByIndex.first { $0.isHittable && $0.isEnabled }
        }
        let springboard = XCUIApplication(bundleIdentifier: "com.apple.springboard")
        func dismissNotificationRequest() {
            // On first use the grid can appear several seconds before this
            // optional system prompt. No other permission is handled here.
            for host in [springboard, photos] {
                let alert = host.alerts.firstMatch
                guard alert.exists, let snapshot = try? alert.snapshot() else { continue }
                func labels(_ node: XCUIElementSnapshot) -> String {
                    ([node.label] + node.children.map(labels)).joined(separator: " ")
                }
                let question = labels(snapshot).lowercased()
                    .split(whereSeparator: { $0.isWhitespace }).joined(separator: " ")
                guard question.contains("photos"), question.contains("send you notifications") else { continue }
                let refuse = alert.buttons.matching(NSPredicate(
                    format: "label IN[c] %@", ["Don’t Allow", "Don't Allow"] as NSArray
                )).firstMatch
                guard refuse.exists, refuse.isHittable else { continue }
                moment("notification-prompt")
                refuse.tap()
                XCTAssertTrue(alert.waitForNonExistence(timeout: 15))
                print("QA_TAP decline-notifications")
                return
            }
        }
        func dismissIntroduction() {
            // Photos presents its first-run sheet after showing the grid. During
            // that transition the library tab still exists behind the sheet.
            let next = photos.buttons.matching(
                NSPredicate(format: "label IN[c] %@", ["Continue", "Get Started"] as NSArray)
            ).firstMatch
            if next.waitForExistence(timeout: 10), next.isHittable, next.isEnabled {
                moment("intro")
                next.tap()
                print("QA_TAP welcome")
                RunLoop.current.run(until: Date().addingTimeInterval(1))
            }
        }
        dismissIntroduction()
        if let library = button(["Library"]) {
            library.tap()
            print("QA_TAP library")
        }
        let videos = all.matching(NSPredicate(format: "label BEGINSWITH[c] 'Video,' OR label CONTAINS[c] '6 seconds'"))
        _ = videos.firstMatch.waitForExistence(timeout: 15)
        dismissNotificationRequest()
        moment("library")
        var sample = sampleOnScreen()
        if sample == nil {
            dismissIntroduction()
            for attempt in 0..<8 {
                if attempt == 0 || attempt == 4 { dismissNotificationRequest() }
                RunLoop.current.run(until: Date().addingTimeInterval(0.75))
                sample = sampleOnScreen()
                if sample != nil { break }
            }
        }
        // Re-read after the last system UI check so the tap belongs to the
        // current grid. A changed or absent marker remains a hard failure.
        dismissNotificationRequest()
        guard let point = sampleOnScreen() else {
            moment("missing-sample")
            return XCTFail("Synthetic marker not visible")
        }
        moment("marker")
        photos.coordinate(withNormalizedOffset: CGVector(dx: point.x, dy: point.y)).tap()
        print("QA_TAP sample")
        RunLoop.current.run(until: Date().addingTimeInterval(1))
        moment("video")
        XCTAssertNotNil(sampleOnScreen(expanded: true), "The tapped video must match the seeded colors.")
        // With autoplay hiding the toolbar during a tap, Photos may only
        // reveal controls. Pull from the image, clear of both the carousel
        // and scrubber. Require the real sheet to appear.
        let pull = photos.coordinate(withNormalizedOffset: CGVector(dx: 0.50, dy: 0.65))
        pull.press(forDuration: 0.07, thenDragTo: photos.coordinate(withNormalizedOffset: CGVector(dx: 0.50, dy: 0.18)))
        print("QA_ACT pull-information")
        RunLoop.current.run(until: Date().addingTimeInterval(1.4))
        moment("pulled")
        var visible = panelIsVisible()
        if !visible, let info = button(["Info", "Information", "Show Info"]) {
            info.tap()
            print("QA_TAP information")
            visible = panelIsVisible()
        }
        if !visible {
            photos.swipeUp()
            print("QA_ACT information")
            visible = panelIsVisible()
        }
        RunLoop.current.run(until: Date().addingTimeInterval(2))
        moment("information")
        XCTAssertTrue(visible, "Missing Photos information sheet")
        #if EDITOR_QA_PORTRAIT
        let codec = "HEVC", pixels = "1080"
        #else
        let codec = "H.264", pixels = "576"
        #endif
        let expected = [
            ("device", "iPhone 15 Pro Max"), ("brand", "Apple iPhone"),
            ("lens", "Main Camera"), ("technical", "back triple camera"),
            ("equivalent", "24 mm"), ("aperture", "1.78"),
            ("missing", "No camera information"), ("codec", codec),
            ("pixels", pixels), ("fps", "30 FPS"), ("info", "Adjust")
        ]
        // One snapshot across all fields avoids waiting for playback to
        // idle after each query. Never print system accessibility contents.
        guard let hierarchy = try? photos.snapshot() else { return XCTFail("Cannot read Photos hierarchy") }
        func text(_ node: XCUIElementSnapshot) -> String {
            let value = (node.value as? String) ?? ""
            return ([node.label, value] + node.children.map { text($0) }).joined(separator: " ")
        }
        let labels = text(hierarchy).split(whereSeparator: { $0.isWhitespace }).joined(separator: " ")
        var matches = Set<String>()
        for (key, label) in expected where labels.localizedCaseInsensitiveContains(label) {
            matches.insert(key)
            print("QA_CHECK info-" + key)
        }
        let required: Set<String> = ["device", "brand", "lens", "aperture", "codec", "pixels", "fps", "info"]
        XCTAssertTrue(matches.isSuperset(of: required) && matches.isDisjoint(with: ["missing", "technical"]),
                      "Camera, lens and real stream details must be visible in Photos")
        #if EDITOR_QA_PORTRAIT
        print("QA_CHECK info-hevc")
        #endif
        print("QA_JOURNEY photos-information")
    }
}
#endif
