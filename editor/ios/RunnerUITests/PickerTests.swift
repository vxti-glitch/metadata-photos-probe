// Swift 5 · PickerTests.swift · iOS 17 or later, ephemeral GitHub simulator only.
import XCTest

#if targetEnvironment(simulator) && EDITOR_REMOTE_QA
@MainActor
final class PickerTests: JourneyBase {
    private var system: XCUIApplication { XCUIApplication(bundleIdentifier: "com.apple.springboard") }

    private func native(_ labels: [String], _ name: String, wait: TimeInterval = 9,
                        strict: Bool = true, includeSystem: Bool = false) -> Bool {
        let predicate = NSPredicate(format: "label IN[c] %@", labels as NSArray)
        let deadline = ProcessInfo.processInfo.systemUptime + wait
        repeat {
            for owner in includeSystem ? [system, app] : [app] {
                for view in owner.buttons.matching(predicate).allElementsBoundByIndex where view.isHittable && view.isEnabled {
                    view.tap()
                    print("QA_TAP \(name)")
                    return true
                }
            }
            RunLoop.current.run(until: Date().addingTimeInterval(0.25))
        } while ProcessInfo.processInfo.systemUptime < deadline
        if strict {
            moment("missing-" + name)
            XCTFail("Missing system action \(name)")
        }
        return false
    }

    private func pickerSource(_ photos: Bool) {
        tap(home, "choose")
        see("Choose a source", "source")
        tap(photos ? "Original photos and videos" : "Choose from your device", "source-picked")
    }

    private func untilHittable(_ label: String, _ name: String, tries: Int = 4,
                               upwards: Bool = true) -> XCUIElement {
        let found = item(label)
        for _ in 0..<tries {
            if found.waitForExistence(timeout: 1), found.isHittable { return found }
            if upwards { app.swipeUp() } else { app.swipeDown() }
        }
        if !found.exists || !found.isHittable {
            moment("missing-" + name)
            XCTFail("Cannot reach \(name)")
        }
        return found
    }

    private func chooseCamera() {
        untilHittable("Your phone", "choose-model").tap()
        see("Select Camera Model", "phones")
        moment("camera-list")
        let search = app.textFields.firstMatch
        guard search.waitForExistence(timeout: 5) else {
            moment("missing-model-search")
            return XCTFail("Search field not accessible")
        }
        search.tap()
        app.typeText("15 Pro Max")
        moment("camera-filter")
        let model = see("iPhone 15 Pro Max", "phone-model")
        if !model.isHittable { app.swipeUp() }
        model.tap()
        see("Your phone", "set-phone")
        print("QA_JOURNEY model-selection")
    }

    private func reviewAndProcess(count: Int) {
        let batch = count > 1
        let review = batch ? "Review \(count) files" : "Review changes"
        see(review, "editor", timeout: 45)
        moment("editor")
        chooseCamera()
        tap(review, "review-copy")
        let submit = batch ? "Create \(count) copies" : "Create edited copy"
        see(submit, "confirm")
        moment("review")
        tap(submit, "commit")
        let ready = batch ? "\(count) new copies created" : "Copy created"
        if batch {
            see(ready, "batch-result", timeout: 80)
            moment("batch-result")
            app.swipeUp()
            see("Copy created", "per-file")
            moment("batch-items")
        } else {
            see(ready, "result", timeout: 50)
            moment("result")
            let export = see("Export to Files", "export")
            if !export.isEnabled {
                let accept = untilHittable("I accept the stated", "acknowledge", tries: 12)
                moment("checks")
                accept.tap()
                XCTAssertTrue(export.isEnabled)
            }
        }
        print("QA_JOURNEY \(batch ? "many" : "one")-processed")
    }

    func testDenyThenOpenFiles() {
        activate()
        defer { app.terminate() }
        pickerSource(true)
        _ = native(["Don’t Allow", "Don't Allow", "Don’t allow access", "Don't allow access",
                    "Don't Allow Access to Photos", "Don’t Allow Access to Photos", "Deny", "None"],
                   "deny", wait: 20, includeSystem: true)
        see("access", "denied", timeout: 15)
        moment("denied")
        tap("Browse Files", "try-files")
        _ = native(["Cancel", "Close"], "cancel-files", wait: 18)
        see(home, "back-after-cancel")
        moment("after-cancel")
        print("QA_JOURNEY permission-denial")
    }

    private func chooseSample(_ alias: String) {
        let entry = item(alias)
        let section = item("Metadata Editor", exact: true)
        for i in 0..<8 {
            if entry.waitForExistence(timeout: 2), entry.isHittable {
                moment("picker-content")
                entry.tap()
                print("QA_TAP fixture")
                _ = native(["Open", "Done"], "open", wait: 2, strict: false)
                return
            }
            if i == 0 { moment("picker-open") }
            if section.exists && section.isHittable {
                section.tap()
                print("QA_TAP documents")
            } else if item("On My iPhone").exists && item("On My iPhone").isHittable {
                item("On My iPhone").tap()
                print("QA_TAP on-device")
            } else if item("Browse", exact: true).exists && item("Browse", exact: true).isHittable {
                item("Browse", exact: true).tap()
                print("QA_TAP browse")
            } else if app.navigationBars.buttons.firstMatch.exists &&
                        app.navigationBars.buttons.firstMatch.label != "Cancel" {
                app.navigationBars.buttons.firstMatch.tap()
                print("QA_TAP up")
            } else {
                app.swipeDown()
            }
        }
        moment("missing-documents")
        XCTFail("No seeded sample in Files")
    }

    func testDocumentEditHandoffs() {
        activate()
        defer { app.terminate() }
        tap("Browse Files", "files")
        chooseSample("Canvas")
        reviewAndProcess(count: 1)
        tap("Share copy", "share")
        see("Copy", "share-open", timeout: 20)
        moment("share")
        if !native(["Close", "Cancel", "Dismiss"], "cancel-share", wait: 3, strict: false) {
            app.swipeDown()
        }
        see("Export to Files", "resume-share")
        moment("share-canceled")
        tap("Export to Files", "delivery")
        _ = native(["Save"], "save", wait: 20)
        see("Back to edit", "resume-export", timeout: 25)
        moment("sent")
        print("QA_JOURNEY files-delivery")
    }

    func testPickPhotosBatch() {
        activate()
        defer { app.terminate() }
        pickerSource(true)
        // PHPicker on a new, disposable library. Imported samples are the latest.
        let photo = app.descendants(matching: .any).matching(NSPredicate(
            format: "(label BEGINSWITH[c] 'Photo,' OR label BEGINSWITH[c] 'Video,' OR label BEGINSWITH[c] 'Screenshot,')"
        ))
        guard photo.firstMatch.waitForExistence(timeout: 15) else {
            moment("missing-photo")
            return XCTFail("Unable to locate media in picker")
        }
        moment("photos")
        let assets = photo.allElementsBoundByIndex.filter { $0.isHittable }
        let movie = assets.first { $0.label.lowercased().hasPrefix("video") }
        let still = assets.first { !$0.label.lowercased().hasPrefix("video") }
        print("QA_STATE available-assets-\(assets.count)")
        guard let movie, let still else {
            moment("missing-selection")
            return XCTFail("Both registered picker formats required")
        }
        still.tap()
        movie.tap()
        moment("selected")
        _ = native(["Add", "Add (2)", "Done", "Open", "Select"], "add", wait: 6)
        reviewAndProcess(count: 2)
        print("QA_JOURNEY photos-batch")
    }

    func testInterruptedActivationAndRevocation() {
        launch("--qa-reset", "--qa-hold")
        defer { app.terminate() }
        see("Activate Metadata Editor", "start", timeout: 25)
        enter("sample")
        moment("waiting")
        app.terminate()
        launch("--qa-connected")
        see(home, "restored", timeout: 25)
        moment("connected")
        print("QA_JOURNEY interrupted-activation")
        app.terminate()
        launch("--qa-revoked")
        see("Subscription inactive", "blocked", timeout: 25)
        XCTAssertFalse(item(home).exists)
        moment("inactive")
        print("QA_JOURNEY rejected-renewal")
        app.terminate()
        launch("--qa-connected")
        see(home, "restored-again", timeout: 25)
        moment("recovered")
        print("QA_JOURNEY restored-subscription")
    }
}
#endif
