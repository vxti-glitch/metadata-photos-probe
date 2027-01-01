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
        func has(_ value: String) -> Bool {
            all.matching(NSPredicate(format: "label CONTAINS[c] %@", value)).firstMatch.exists
        }
        func button(_ names: [String]) -> XCUIElement? {
            photos.buttons.matching(NSPredicate(format: "label IN[c] %@", names as NSArray))
                .allElementsBoundByIndex.first { $0.isHittable && $0.isEnabled }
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
        moment("library")
        var sample = sampleOnScreen()
        if sample == nil {
            dismissIntroduction()
            for _ in 0..<8 {
                RunLoop.current.run(until: Date().addingTimeInterval(0.75))
                sample = sampleOnScreen()
                if sample != nil { break }
            }
        }
        guard let point = sample else {
            moment("missing-sample")
            return XCTFail("Synthetic marker not visible")
        }
        moment("marker")
        photos.coordinate(withNormalizedOffset: CGVector(dx: point.x, dy: point.y)).tap()
        print("QA_TAP sample")
        RunLoop.current.run(until: Date().addingTimeInterval(1))
        moment("video")
        XCTAssertNotNil(sampleOnScreen(expanded: true), "The tapped video must match the seeded colors.")
        if let info = button(["Info", "Information", "Show Info"]) {
            info.tap()
            print("QA_TAP information")
        } else {
            photos.swipeUp()
            print("QA_ACT information")
        }
        RunLoop.current.run(until: Date().addingTimeInterval(2))
        moment("information")
        let expected = [
            ("device", "iPhone 15 Pro Max"), ("brand", "Apple iPhone"),
            ("lens", "Main Camera"), ("technical", "back triple camera"),
            ("equivalent", "24 mm"), ("aperture", "1.78"),
            ("missing", "No camera information"), ("codec", "H.264"),
            ("pixels", "576"), ("fps", "30 FPS"), ("info", "Adjust")
        ]
        for (key, label) in expected where has(label) { print("QA_CHECK info-" + key) }
        XCTAssertTrue(has("Adjust") || has("576") || has("30 FPS") || has("Add a Caption"))
        print("QA_JOURNEY photos-information")
    }
}
#endif
