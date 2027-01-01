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
        if !has("Library"), let start = button(["Continue", "Get Started"]) {
            moment("intro")
            start.tap()
            print("QA_TAP welcome")
        }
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
        let cells = videos.allElementsBoundByIndex.filter { $0.isHittable && $0.frame.width > 10 }
        guard let clip = cells.last else {
            moment("missing-cell")
            return XCTFail("Cannot select sample")
        }
        clip.tap()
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
