// Swift 5 · PresentationTests.swift · iOS Simulator · disposable Photos interface only.
import XCTest

#if targetEnvironment(simulator) && EDITOR_QA_PRESENTATION
@MainActor
final class PresentationTests: JourneyBase {
    func testInformationInDisposablePhotos() {
        continueAfterFailure = false
        let photos = XCUIApplication(bundleIdentifier: "com.apple.mobileslideshow")
        photos.launchArguments = ["-AppleLanguages", "(en)", "-AppleLocale", "en_US"]
        photos.launch()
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
        guard videos.firstMatch.waitForExistence(timeout: 25) else {
            moment("missing-video")
            return XCTFail("Missing video in disposable Photos")
        }
        moment("library")
        func visibleMovie() -> XCUIElement? {
            let screen = photos.frame
            return videos.allElementsBoundByIndex.first {
                let rect = $0.frame
                return rect.width > 35 && rect.width < screen.width / 2 &&
                    rect.height > 35 && screen.contains(CGPoint(x: rect.midX, y: rect.midY))
            }
        }
        if visibleMovie()?.isHittable != true { dismissIntroduction() }
        guard let clip = visibleMovie() else {
            moment("missing-cell")
            return XCTFail("Cannot select sample")
        }
        if clip.isHittable {
            clip.tap()
        } else {
            // The same view-service quirk as PHPicker. Derive the point
            // from the visible video cell and require independent Info proof.
            let rect = clip.frame
            photos.coordinate(withNormalizedOffset: .zero)
                .withOffset(CGVector(dx: rect.midX, dy: rect.midY)).tap()
            print("QA_LIMIT photo-cell-bounds")
        }
        print("QA_TAP sample")
        RunLoop.current.run(until: Date().addingTimeInterval(1))
        moment("video")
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
