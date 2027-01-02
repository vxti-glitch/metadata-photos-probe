// Swift 5 · PickerTests.swift · iOS 17 or later, ephemeral GitHub simulator only.
import XCTest

#if targetEnvironment(simulator) && EDITOR_REMOTE_QA
import CryptoKit
import CoreLocation

private extension CGRect {
    var centerPoint: CGPoint { CGPoint(x: midX, y: midY) }
}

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

    private func openSources(_ name: String) {
        // A returning Flutter route can still expose the previous activation
        // point during the slide. Use the media card's current visible bounds.
        XCTAssertTrue(item("File information").waitForNonExistence(timeout: 12))
        let card = see(home, name)
        let files = see("Browse Files", name + "-anchor", exact: true)
        XCTAssertTrue(card.isHittable && files.isHittable)
        let target = card.frame.intersection(app.frame)
        XCTAssertGreaterThan(target.height, 0)
        XCTAssertLessThan(target.midY, files.frame.minY)
        let point = CGVector(dx: target.midX - app.frame.minX, dy: target.midY - app.frame.minY)
        app.coordinate(withNormalizedOffset: .zero).withOffset(point).tap()
        print("QA_TAP \(name)")
        see("Choose a source", name + "-sheet")
    }

    private func pickerSource(_ photos: Bool) {
        openSources("choose")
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
        search.doubleTap()
        XCTAssertTrue(app.keyboards.firstMatch.waitForExistence(timeout: 10))
        print("QA_ACT double-tap-search")
        app.typeText("15 Pro Max")
        // The first open of an ordinary keyboard can display Apple's typing guide.
        if app.staticTexts.matching(NSPredicate(format: "label BEGINSWITH %@", "Speed up your typing")).firstMatch.exists {
            _ = native(["Continue"], "dismiss-keyboard-guide", wait: 3, strict: false)
        }
        moment("camera-filter")
        let model = see("iPhone 15 Pro Max", "phone-model")
        if !model.isHittable { app.swipeUp() }
        model.tap()
        see("Your phone", "set-phone")
        print("QA_JOURNEY model-selection")
    }

    private func restoreSelectedFile() {
        tap("Change selection", "edit-selection")
        see("Selected files", "checked-list")
        moment("both")
        tap("PNG", "omit-image")
        tap("Use 1 file", "apply-one", exact: true)
        see("Review 1 file", "one-included")
        moment("one-included")
        tap("Change selection", "restore-selection")
        see("Selected files", "recover-list")
        tap("Select all", "restore-both", exact: true)
        tap("Use 2 files", "apply-two", exact: true)
        see("Review 2 files", "both-included")
        moment("both-included")
        print("QA_JOURNEY selection-restored")
    }

    private func cancelReplacement() {
        tap("Choose different files", "replace")
        see("Current file", "swap-options")
        moment("swap")
        tap("Choose from Files", "replace-files")
        _ = native(["Cancel", "Close"], "cancel-replacement", wait: 24)
        see("Review changes", "same-draft", timeout: 25)
        XCTAssertFalse(item("Current file").exists)
        XCTAssertFalse(item(home).exists)
        moment("same-draft")
        print("QA_JOURNEY replacement-cancelled")
    }

    private func reviewAndProcess(count: Int, verifySwap: Bool = false) {
        let batch = count > 1
        let review = batch ? "Review \(count) files" : "Review changes"
        see(review, "editor", timeout: 45)
        let reviewButton = item(review)
        let until = ProcessInfo.processInfo.systemUptime + 12
        while !reviewButton.isEnabled && ProcessInfo.processInfo.systemUptime < until {
            RunLoop.current.run(until: Date().addingTimeInterval(0.2))
        }
        XCTAssertTrue(reviewButton.isEnabled)
        moment("editor")
        if batch {
            restoreSelectedFile()
        } else if verifySwap {
            cancelReplacement()
        }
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
            if !item("Copy created").exists { app.swipeUp() }
            see("Copy created", "per-file")
            moment("batch-items")
            if item("Review checks", exact: true).exists {
                tap("Review checks", "batch-review-checks", exact: true)
                let consent = see("Accept the listed limitations for ready copies", "batch-confirmation")
                XCTAssertTrue(consent.isHittable)
                XCTAssertFalse(item("Export 2 copies").isEnabled)
                moment("batch-checks")
                consent.tap()
                XCTAssertTrue(see("Export 2 copies", "batch-can-save").isEnabled)
                moment("batch-accepted")
            }
        } else {
            see(ready, "result", timeout: 50)
            moment("result")
            let export = see("Export to Files", "export")
            if !export.isEnabled {
                tap("Review checks", "review-checks", exact: true)
                let accept = see("I accept these limitations", "acknowledge")
                XCTAssertTrue(accept.isHittable)
                XCTAssertFalse(export.isEnabled)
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
        tap("Browse Files", "try-files", exact: true)
        see("Browse", "file-picker", exact: true, timeout: 25)
        moment("choose-files")
        _ = native(["Cancel", "Close"], "cancel-files", wait: 18)
        XCTAssertTrue(item("Browse", exact: true).waitForNonExistence(timeout: 15))
        see(home, "back-after-cancel")
        moment("after-cancel")
        print("QA_JOURNEY permission-denial")
    }

    private func chooseSample(_ alias: String, compare: Bool = false, expected: String? = nil) {
        let goal = expected ?? (compare ? "File information" : "Review changes")
        let entry = item(alias)
        // Wait for the remote document browser to replace the Flutter tree.
        // The input lives in another app's visible Documents folder. This
        // requires a genuine cross-container File Provider read grant.
        let browse = see("Browse", "file-browser", exact: true, timeout: 35)
        let section = item("Picker Lab", exact: true)
        let local = item("On My iPhone")
        var openedFolder = false
        var openedLocation = false
        for i in 0..<10 {
            if entry.waitForExistence(timeout: 2), entry.isHittable {
                // File Provider can be drawing placeholders when the name first appears.
                // Let it finish loading before selecting the document.
                RunLoop.current.run(until: Date().addingTimeInterval(2.5))
                guard entry.exists, entry.isHittable else { continue }
                moment("picker-content")
                entry.tap()
                print("QA_TAP fixture")
                if compare {
                    let partner = see("TestFilm", "pair-in-folder")
                    XCTAssertTrue(partner.isHittable)
                    partner.tap()
                    print("QA_TAP second-fixture")
                }
                if item(goal).waitForExistence(timeout: 1) { return }
                let choices = app.buttons.matching(NSPredicate(format: "label IN[c] %@",
                                                                 ["Open", "Done"] as NSArray))
                let fileChosen = ProcessInfo.processInfo.systemUptime
                let deadline = fileChosen + 45
                var retriedSingle = false
                repeat {
                    // Single selection can dismiss the document service without
                    // an Open button. Wait for the requested app response too.
                    if item(goal).exists {
                        print("QA_CHECK single-file-opened")
                        return
                    }
                    // Single-file pickers close automatically. Enumerating their
                    // disappearing buttons during dismissal races File Provider.
                    let confirmations = expected == nil ? choices.allElementsBoundByIndex : []
                    for button in confirmations where button.exists && button.isEnabled && button.isHittable {
                        let point = button.frame.centerPoint
                        guard point.x > app.frame.midX, app.frame.contains(point) else { continue }
                        RunLoop.current.run(until: Date().addingTimeInterval(1.3))
                        moment("selected-document")
                        print("QA_CHECK open-\(Int(point.x))-\(Int(point.y))-of-\(Int(app.frame.width))-\(Int(app.frame.height))")
                        button.tap()
                        print("QA_TAP open")
                        // UIKit hides the bottom tabs while an item is selected.
                        if item(goal).waitForExistence(timeout: 12) { return }
                        moment("browser-after-open")
                        print("QA_LIMIT browser-open-repeated")
                        if button.exists && button.isHittable && button.isEnabled && entry.exists {
                            app.coordinate(withNormalizedOffset: .zero)
                                .withOffset(CGVector(dx: point.x - app.frame.minX,
                                                     dy: point.y - app.frame.minY)).tap()
                        }
                        if item(goal).waitForExistence(timeout: 32) { return }
                        if entry.exists && entry.isHittable {
                            print("QA_LIMIT document-still-in-browser")
                        }
                        moment("failed-confirmation")
                        return XCTFail("System Files selection did not open")
                    }
                    // Some provider presentations materialize the local
                    // original on the first click and stay in Browse. Only
                    // retry the same single-file row while it remains visible.
                    if expected != nil, !retriedSingle,
                       ProcessInfo.processInfo.systemUptime - fileChosen >= 10,
                       entry.exists, entry.isHittable, browse.exists, browse.isHittable,
                       !app.alerts.firstMatch.exists, !item(goal).exists {
                        retriedSingle = true
                        print("QA_LIMIT provider-still-visible")
                        moment("single-provider")
                        entry.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.38)).tap()
                    }
                    RunLoop.current.run(until: Date().addingTimeInterval(0.4))
                } while ProcessInfo.processInfo.systemUptime < deadline
                moment("missing-open")
                return XCTFail("Files did not allow selection")
            }
            if i == 0 { moment("picker-open") }
            if !openedFolder && section.exists && section.isHittable && section.frame.midY > 100 {
                section.tap()
                openedFolder = true
                print("QA_TAP documents")
            } else if !openedLocation && !openedFolder && local.exists && local.isHittable {
                local.tap()
                openedLocation = true
                print("QA_TAP on-device")
            } else if !openedLocation && !openedFolder && browse.exists && browse.isHittable {
                browse.tap()
                print("QA_TAP browse")
            } else if !openedFolder, let back = app.navigationBars.buttons.allElementsBoundByIndex.first(where: {
                $0.isHittable && $0.frame.midX < 80
            }) {
                back.tap()
                openedLocation = false
                print("QA_TAP browse-parent")
            } else if i == 5 {
                moment("document-browser")
            }
        }
        moment("missing-documents")
        XCTFail("No seeded sample in Files")
    }

    // A separate UIKit executable runs on this same simulator. This tests the
    // public Files picker with no editor, Flutter, licensing or metadata code.
    private func compareProvider(_ flags: [String]) {
        continueAfterFailure = false
        let control = XCUIApplication(bundleIdentifier: "io.local.fixture.PickerControl")
        control.launchArguments = ["-AppleLanguages", "(en)", "-AppleLocale", "en_US"] + flags
        control.launch()
        defer { control.terminate() }
        func match(_ label: String, _ exact: Bool = false) -> XCUIElement {
            control.descendants(matching: .any).matching(NSPredicate(
                format: exact ? "label ==[c] %@" : "label CONTAINS[c] %@", label
            )).firstMatch
        }
        let external = flags.contains("--external")
        let entry = match(external ? "Canvas" : "TestCard")
        let section = match(external ? "Metadata Editor" : "Picker Lab", true)
        let local = match("On My iPhone")
        let browse = match("Browse", true)
        let ready = match("Opened control PNG")
        let back = control.navigationBars.buttons.firstMatch
        guard browse.waitForExistence(timeout: 45) || entry.exists else {
            moment("no-browser")
            return XCTFail("Control picker did not open")
        }
        moment("initial")
        var root = false
        var inFolder = false
        for step in 0..<9 {
            if entry.waitForExistence(timeout: 2), entry.isHittable { break }
            if !inFolder && section.exists && section.isHittable && section.frame.midY > 100 {
                section.tap()
                inFolder = true
            } else if !root && !inFolder && local.exists && local.isHittable {
                local.tap()
                root = true
            } else if !root && !inFolder && step < 2 && browse.isHittable {
                browse.tap()
            } else if !inFolder && back.exists && back.isHittable && back.frame.midX < 82 {
                back.tap()
            }
        }
        guard entry.exists && entry.isHittable else {
            moment("no-sample")
            return XCTFail("Could not select comparator fixture")
        }
        RunLoop.current.run(until: Date().addingTimeInterval(1.5))
        moment("contents")
        entry.tap()
        print("QA_TAP control-fixture")
        if !flags.contains("--single") && !ready.waitForExistence(timeout: 1) {
            let open = control.buttons.matching(NSPredicate(format: "label IN[c] %@",
                                               ["Open", "Done"] as NSArray)).firstMatch
            guard open.waitForExistence(timeout: 14), open.isHittable && open.isEnabled else {
                moment("unavailable")
                return XCTFail("Control selection disabled")
            }
            moment("selected")
            open.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.5)).tap()
            print("QA_TAP control-open")
        }
        let received = ready.waitForExistence(timeout: 19)
        RunLoop.current.run(until: Date().addingTimeInterval(0.6))
        moment("outcome")
        if !received {
            if entry.exists { print("QA_LIMIT system-picker-retained") }
            if match("Unreadable selection").exists { print("QA_LIMIT unreadable-provider") }
            if match("System cancellation").exists { print("QA_LIMIT provider-cancel") }
            return XCTFail("UIKit control did not read the selection")
        }
        print("QA_CHECK opened-control")
    }

    func testOpenInPlace() { compareProvider([]) }
    func testOpenCopy() { compareProvider(["--copy"]) }
    func testOpenSingle() { compareProvider(["--single"]) }
    func testOpenExternal() { compareProvider(["--external"]) }

    private func dismissSave() {
        if !native(["Cancel", "Close"], "cancel-save", wait: 3, strict: false) {
            // In a child folder Files replaces Cancel with Back. Exercise
            // interactive dismissal from the system navigation bar.
            let save = see("Save", "export-bar", exact: true)
            let origin = app.coordinate(withNormalizedOffset: .zero)
            let start = origin.withOffset(CGVector(dx: app.frame.width * 0.48, dy: save.frame.midY))
            start.press(forDuration: 0.12, thenDragTo: app.coordinate(withNormalizedOffset: CGVector(dx: 0.48, dy: 0.90)))
            print("QA_ACT dismiss-export")
        }
    }

    func testLocateMissingOriginalsFromFilesAndPhotosAfterRelaunch() {
        activate()
        defer { app.terminate() }
        func locate(_ via: String, _ stage: String) {
            untilHittable("Locate original", stage + "-row").tap()
            see("Select the unedited file", stage + "-guide")
            moment(stage + "-choice")
            tap(via, stage + "-source", exact: true)
        }
        func openPending(_ stage: String) {
            // A newly exposed Flutter element can have a stale activation
            // point. Require the visible row, then use its current bounds.
            let row = see("Resume batch", stage)
            let bounds = app.frame
            let target = row.frame.intersection(bounds)
            guard row.isHittable, !target.isEmpty, target.height < bounds.height / 2 else {
                moment("missing-" + stage)
                return XCTFail("Missing resume action")
            }
            moment("ready-" + stage)
            app.coordinate(withNormalizedOffset: .zero).withOffset(
                CGVector(dx: target.midX - bounds.minX, dy: target.midY - bounds.minY)
            ).press(forDuration: 0.05)
            print("QA_TAP \(stage)")
            XCTAssertTrue(row.waitForNonExistence(timeout: 15))
            print("QA_CHECK opened-\(stage)")
        }
        openPending("recover")
        see("Check your files", "absent")
        moment("missing-originals")
        locate("Files", "cancel")
        _ = native(["Cancel", "Close"], "close-recovery", wait: 30)
        see("Check your files", "cancelled", timeout: 25)
        XCTAssertFalse(item("Resume 1 file").exists)
        moment("unchanged")
        locate("Files", "wrong")
        chooseSample("TestFilm", expected: "Choose the unedited original")
        see("Choose the unedited original", "mismatch")
        XCTAssertFalse(item("Resume 1 file").exists)
        moment("different-file")
        locate("Files", "first")
        chooseSample("TestCard", expected: "Resume 1 file")
        see("Resume 1 file", "one-file")
        XCTAssertFalse(item("Choose the unedited original").exists)
        moment("first-match")
        app.terminate()
        launch("--qa-offline")
        see(home, "cold-open", timeout: 30)
        openPending("open-again")
        see("Resume 1 file", "only-one")
        moment("cold-recovery")
        locate("Photos", "second")
        // Require the first-use system prompt on this disposable library.
        _ = native(["Allow Full Access", "Allow Access to All Photos", "Allow All Photos"],
                   "grant-test-library", wait: 30, includeSystem: true)
        print("QA_STATE recovery-photos-prompt")
        chooseMovie("original")
        if !item("Resume 2 files").waitForExistence(timeout: 3) {
            _ = native(["Add", "Add (1)", "Done", "Open", "Select", "Add 1 Item"],
                       "confirm-video", wait: 6, strict: false)
        }
        see("Resume 2 files", "two-files", timeout: 35)
        XCTAssertFalse(item("Locate original").exists)
        moment("second-match")
        tap("Resume 2 files", "resume")
        see("2 of 2 ready", "processed-again", timeout: 60)
        see("Export 2 copies", "both-ready")
        moment("matched")
        app.terminate()
        launch("--qa-offline")
        see(home, "finished", timeout: 35)
        XCTAssertFalse(item("Resume batch").exists)
        moment("nothing-waiting")
        print("QA_JOURNEY located-originals")
    }

    func testPresetFileRoundTrip() {
        activate()
        defer { app.terminate() }
        func library(_ stage: String) {
            tap("Settings", stage + "-settings")
            untilHittable("Saved presets", stage + "-menu").tap()
            see("Import preset", stage + "-open")
            moment(stage)
        }
        func load(_ stage: String) {
            tap("Import preset", stage)
            chooseSample("RecipeKit", expected: "Existing presets stay intact")
            see("Quiet Morning", stage + "-names")
            see("Evening", stage + "-pair")
            moment(stage + "-review")
        }
        func exportPair(_ stage: String) {
            tap("Export all presets", stage)
            see("The preset file contains", stage + "-preview")
            moment(stage + "-review")
            tap("Export", stage + "-approve", exact: true)
            see("Save", stage + "-destination", exact: true, timeout: 30)
            moment(stage + "-destination")
        }

        library("before-import")
        see("No saved presets", "clean-library")
        load("decline")
        tap("Cancel", "decline-import", exact: true)
        see("No saved presets", "still-empty")
        XCTAssertFalse(item("Export all presets").exists)
        moment("unchanged")
        load("import")
        tap("Import", "accept-import", exact: true)
        see("2 presets saved.", "two-presets")
        moment("imported")
        exportPair("first")
        dismissSave()
        see("Export canceled.", "export-interrupted", timeout: 30)
        moment("declined")
        exportPair("second")
        _ = native(["Save"], "commit-pair", wait: 20)
        see("Preset file exported.", "pair-saved", timeout: 35)
        moment("exported")
        load("again")
        tap("Import", "accept-duplicate", exact: true)
        _ = untilHittable("Quiet Morning (2)", "renamed")
        moment("duplicates")
        app.terminate()
        launch("--qa-offline")
        see(home, "offline-reopen", timeout: 30)
        library("restored")
        _ = untilHittable("Evening (2)", "fourth")
        moment("restored-names")
        print("QA_JOURNEY preset-file-delivery")
    }

    func testDocumentEditHandoffs() {
        activate()
        defer { app.terminate() }
        tap("Browse Files", "files", exact: true)
        chooseSample("TestCard")
        reviewAndProcess(count: 1, verifySwap: true)
        tap("Share copy", "share")
        see("Copy", "share-open", exact: true, timeout: 25)
        moment("share")
        if !native(["Close", "Cancel", "Dismiss"], "cancel-share", wait: 6, strict: false) {
            app.swipeDown()
        }
        see("Share canceled.", "resume-share", timeout: 20)
        moment("share-canceled")
        tap("Export to Files", "delivery")
        _ = see("Save", "files-export", exact: true, timeout: 25)
        moment("destination")
        _ = native(["Save"], "save", wait: 20)
        see("Copy saved to Files.", "resume-export", timeout: 30)
        moment("sent")
        print("QA_JOURNEY files-delivery")
    }

    private func openSampleMap() {
        activate()
        tap("Browse Files", "files", exact: true)
        chooseSample("TestCard")
        see("Review changes", "project", timeout: 45)
        untilHittable("Choose on map", "open-map").tap()
        see("Choose location", "map-title")
        XCTAssertFalse(see("Apply", "empty-map", exact: true).isEnabled)
    }

    func testDenyMapCancelAndSaveCopyToPhotos() {
        defer { app.terminate() }
        openSampleMap()
        moment("empty-map")
        tap("Use current location", "current-location")
        _ = native(["Don’t Allow", "Don't Allow"], "deny-location", wait: 22, includeSystem: true)
        let denial = see("Access off.", "denied")
        XCTAssertTrue(denial.label.contains("Allow location access in Settings."))
        moment("map-denied")
        _ = native(["Cancel"], "cancel-map")
        see("Choose on map", "no-pin")
        print("QA_JOURNEY map-denied")
        reviewAndProcess(count: 1)
        untilHittable("Save options", "save-options").tap()
        tap("Destination", "destination")
        see("Save to", "chooser")
        moment("save-destinations")
        tap("Photos", "photos-destination", exact: true)
        tap("Save to Photos", "prepare", exact: true)
        see("Add to Photos?", "confirm-photos")
        moment("photos-confirm")
        tap("Cancel", "cancel-add", exact: true)
        XCTAssertTrue(item("Add to Photos?", exact: true).waitForNonExistence(timeout: 6))
        tap("Save to Photos", "again", exact: true)
        tap("Add to Photos", "approve", exact: true)
        see("Copy added to Photos.", "added", timeout: 45)
        moment("photos-saved")
        print("QA_JOURNEY photo-saved")
    }

    // This test never exports a recording or any XCTest attachments.
    private func searchForPublicLandmark(before: String) {
        let field = app.searchFields.firstMatch
        XCTAssertTrue(field.waitForExistence(timeout: 15))
        field.tap()
        XCTAssertTrue(app.keyboards.firstMatch.waitForExistence(timeout: 12))
        field.typeText("Golden Gate Bridge\n")
        let sheet = app.sheets.firstMatch
        let fallback = app.descendants(matching: .any).matching(NSPredicate(
            format: "label BEGINSWITH 'No results.' OR label BEGINSWITH 'Search timed out.' OR label BEGINSWITH 'No matches.'"
        )).firstMatch
        let end = ProcessInfo.processInfo.systemUptime + 30
        while ProcessInfo.processInfo.systemUptime < end {
            if sheet.exists && item("Choose a result", exact: true).exists {
                let match = sheet.buttons.matching(NSPredicate(format: "label != 'Cancel'")).firstMatch
                XCTAssertTrue(match.waitForExistence(timeout: 6))
                match.tap()
                let changed = app.descendants(matching: .any).matching(NSPredicate(
                    format: "label MATCHES %@ AND label != %@", #"-?\d{1,3}\.\d{6}, -?\d{1,3}\.\d{6}"#, before
                )).firstMatch
                guard changed.waitForExistence(timeout: 12) else { return XCTFail("Search choice did not move the pin") }
                print("QA_CHECK map-result-selected")
                return
            }
            if fallback.exists {
                XCTAssertTrue(item("Apply", exact: true).isEnabled)
                print("QA_LIMIT map-provider-no-results")
                return
            }
            RunLoop.current.run(until: Date().addingTimeInterval(0.35))
        }
        XCTFail("Search did not resolve or report a service issue")
    }

    func testPrivateMapPinRoundTrip() {
        let simulatorPoint = CLLocation(latitude: 8.125, longitude: -42.25)
        XCUIDevice.shared.location = XCUILocation(location: simulatorPoint)
        defer {
            app.terminate()
            XCUIDevice.shared.location = nil
        }
        // Keep the previous delivery and its original as controls. Reuse
        // that project to isolate map input from a second system picker.
        activate()
        tap("Settings", "settings")
        untilHittable("Local projects", "projects").tap()
        see("Local projects", "open-projects")
        untilHittable("TestCard.png", "retained-image").tap()
        see("Saved copy", "retained-result", timeout: 25)
        tap("Back to edit", "edit-again", exact: true)
        see("Review changes", "reopened-draft", timeout: 25)
        untilHittable("Choose on map", "open-map").tap()
        see("Choose location", "map-title")
        XCTAssertFalse(see("Apply", "empty-map", exact: true).isEnabled)
        print("QA_CHECK retained-project-no-pin")
        // MKMapView has no semantic action for choosing an arbitrary point.
        let point = app.coordinate(withNormalizedOffset: CGVector(dx: 0.42, dy: 0.57))
        point.press(forDuration: 0.9)
        let coords = app.descendants(matching: .any).matching(
            NSPredicate(format: "label MATCHES %@", #"-?\d{1,3}\.\d{6}, -?\d{1,3}\.\d{6}"#)
        ).firstMatch
        guard coords.waitForExistence(timeout: 10) else { return XCTFail("No pin") }
        let firstPin = coords.label
        app.coordinate(withNormalizedOffset: CGVector(dx: 0.65, dy: 0.61)).tap()
        let changed = app.descendants(matching: .any).matching(
            NSPredicate(format:"label MATCHES %@ AND label != %@", #"-?\d{1,3}\.\d{6}, -?\d{1,3}\.\d{6}"#, firstPin)
        ).firstMatch
        guard changed.waitForExistence(timeout: 10) else { return XCTFail("Tap did not update the marker") }
        print("QA_CHECK long-press-and-tap")
        searchForPublicLandmark(before: changed.label)
        tap("Use current location", "explicit-position")
        see("Estimated accuracy", "proxy-position", timeout: 30)
        let coordinate = simulatorPoint.coordinate
        let label = String(format: "%.6f, %.6f", locale: Locale(identifier: "en_US_POSIX"),
                           coordinate.latitude, coordinate.longitude)
        let digest = SHA256.hash(data: Data(label.utf8)).map { String(format: "%02x", $0) }.joined()
        print("PICKED_DIGEST " + digest)
        XCTAssertTrue(see("Apply", "pinned", exact: true).isEnabled)
        _ = native(["Apply"], "apply-map")
        XCTAssertTrue(item("Choose location", exact: true).waitForNonExistence(timeout: 12))
        reviewAndProcess(count: 1)
        print("QA_JOURNEY pin-applied")
    }

    func testLimitedAccess() {
        launch("--qa-reset", "--editor-qa-photos")
        defer { app.terminate() }
        _ = native(["Limit Access…", "Limit Access...", "Select Photos…", "Select Photos...",
                    "Allow Limited Access", "Select Photos", "Limit Access"],
                   "limited", wait: 28, includeSystem: true)
        let predicate = NSPredicate(format:
            "label BEGINSWITH[c] 'Photo,' OR label BEGINSWITH[c] 'Screenshot,' OR label BEGINSWITH[c] 'Video,'")
        let until = ProcessInfo.processInfo.systemUptime + 18
        var chosen = false
        while !chosen && ProcessInfo.processInfo.systemUptime < until {
            for owner in [app, system] {
                let items = owner.descendants(matching: .any).matching(predicate).allElementsBoundByIndex
                guard let first = items.first(where: { cell in
                    cell.frame.width > 35 && cell.frame.width < app.frame.width / 2 &&
                        cell.frame.height > 35 && app.frame.contains(cell.frame.centerPoint)
                }) else { continue }
                moment("limited-grid")
                let point = first.frame.centerPoint
                app.coordinate(withNormalizedOffset: CGVector(dx: 0, dy: 0))
                    .withOffset(CGVector(dx: point.x, dy: point.y)).tap()
                chosen = true
                break
            }
            RunLoop.current.run(until: Date().addingTimeInterval(0.35))
        }
        guard chosen else {
            moment("limited-empty")
            return XCTFail("No limited picker assets")
        }
        moment("limited-picked")
        _ = native(["Done", "Add", "Add (1)", "Add 1 Item", "Select", "Allow", "Allow Limited Access"],
                   "limited-add", wait: 12, includeSystem: true)
        let status = app.staticTexts["editor.limited.1"]
        if !status.waitForExistence(timeout: 6) {
            moment("limited-confirm")
            _ = native(["Allow", "Continue", "Allow Access", "OK", "Allow Limited Access"],
                       "limited-confirm", wait: 6, strict: false, includeSystem: true)
        }
        if !status.waitForExistence(timeout: 14) {
            moment("limited-missing")
            return XCTFail("PhotoKit could not verify a one-item limited grant")
        }
        moment("limited-visible")
        print("QA_JOURNEY permission-limited")
    }

    private func visibleAssetFrames(_ query: XCUIElementQuery) -> [CGRect] {
        // PHPicker uses a separate view service. On some runtimes isHittable
        // is false for every thumbnail despite valid accessible bounds.
        let assets = query.allElementsBoundByIndex
        let screen = app.frame
        var rectangles: [CGRect] = []
        for element in assets {
            let bounds: CGRect = element.frame
            guard bounds.width > 35, bounds.width < screen.width / 2,
                  bounds.height > 35, screen.contains(bounds.centerPoint) else { continue }
            rectangles.append(bounds)
        }
        rectangles.sort { (a: CGRect, b: CGRect) -> Bool in
            if a.minY == b.minY { return a.minX < b.minX }
            return a.minY < b.minY
        }
        return rectangles
    }

    private func chooseMovie(_ stage: String) {
        let movie = app.descendants(matching: .any).matching(
            NSPredicate(format: "label BEGINSWITH[c] 'Video,'")
        )
        guard movie.firstMatch.waitForExistence(timeout: 22) else {
            moment("missing-" + stage)
            return XCTFail("No video in the disposable library")
        }
        // Use the first visible video cell. The readback separately verifies
        // its bytes against the generated original; a wrong selection fails.
        let visible = visibleAssetFrames(movie)
        guard let rect = visible.first else {
            moment("missing-cell-" + stage)
            return XCTFail("No visible video cell")
        }
        moment("grid-" + stage)
        let point = rect.centerPoint
        app.coordinate(withNormalizedOffset: .zero).withOffset(CGVector(dx: point.x, dy: point.y)).tap()
        print("QA_TAP video-cell")
    }

    func testInspectOriginalAndCompareWithoutProjects() {
        activate()
        defer { app.terminate() }
        openSources("choose-inspection")
        tap("Inspect in Photos", "observe")
        chooseMovie("reading")
        if !item("File information").waitForExistence(timeout: 3) {
            _ = native(["Add", "Done", "Open"], "one-read", wait: 3, strict: false)
        }
        see("File information", "read-only", timeout: 40)
        see("Read only", "no-project")
        moment("summary")
        untilHittable("Advanced", "all-tags").tap()
        moment("video-tags")
        tap("Privacy", "privacy", exact: true)
        see("Reports may contain", "privacy-warning")
        moment("privacy")
        tap("Report options", "reports")
        see("Export JSON", "json-option")
        moment("report-options")
        tap("Export JSON", "prepare-json")
        see("Review report", "review-report")
        tap("Cancel", "cancel-report", exact: true)
        XCTAssertTrue(item("Review report").waitForNonExistence(timeout: 10))
        goBack("Back", name: "dismiss-report", destination: home)
        print("QA_JOURNEY observe-no-export")
        // Flutter can retain the semantic offset from Choose files until
        // the Inspector route is replaced. Exercise cold offline reentry too.
        app.terminate()
        launch("--qa-offline")
        see(home, "reopen-inspector", timeout: 30)
        openSources("choose-files")
        tap("Inspect files", "compare-files")
        chooseSample("TestCard", compare: true)
        see("File information", "dual-inspector", timeout: 40)
        moment("pair")
        untilHittable("Compare", "compare").tap()
        see("Differences", "diff")
        let left = see("A · ", "left").label
        XCTAssertTrue(["A · TestCard.png", "A · TestFilm.mp4"].contains(left))
        let first = left == "A · TestCard.png" ? "TestCard.png" : "TestFilm.mp4"
        let second = first == "TestCard.png" ? "TestFilm.mp4" : "TestCard.png"
        see("A · " + first, "first-file", exact: true)
        see("B · " + second, "second-file", exact: true)
        let filmFirst = first == "TestFilm.mp4"
        func checkDimensions(_ filmLeft: Bool, _ stage: String) {
            let movie = see("576 × 1024", stage + "-movie-size")
            let image = see("1125 × 2436", stage + "-image-size")
            // A ListTile provides a combined label on some OS releases.
            // Match text in A/B order independently of whitespace grouping.
            let label = (movie.label + " " + image.label)
                .split(whereSeparator: { $0.isWhitespace }).joined(separator: " ")
            let expected = filmLeft ? "A 576 × 1024 B 1125 × 2436" : "A 1125 × 2436 B 576 × 1024"
            XCTAssertTrue(label.contains(expected))
            print("QA_CHECK " + stage + "-sides")
        }
        checkDimensions(filmFirst, "original")
        moment("differences")
        tap("Swap files", "swap")
        // Wait for both updated semantic labels, independent of tap latency.
        see("A · " + second, "new-left")
        see("B · " + first, "new-right")
        XCTAssertFalse(item("A · " + first).exists)
        XCTAssertFalse(item("B · " + second).exists)
        checkDimensions(!filmFirst, "swapped")
        moment("swapped")
        goBack("Back", name: "close-comparison", destination: home)
        print("QA_JOURNEY compare-and-swap")
    }

    func testPhotoVideoToFiles() {
        activate()
        defer { app.terminate() }
        pickerSource(true)
        // The remote Photos view swaps its loading toolbar after fetching
        // assets. Wait for real cells, then use the stable close-button bounds.
        let video = app.descendants(matching: .any).matching(
            NSPredicate(format: "label BEGINSWITH[c] 'Video,'")
        ).firstMatch
        XCTAssertTrue(video.waitForExistence(timeout: 42))
        let close = app.buttons.matching(NSPredicate(format: "label IN[c] %@", ["Cancel", "Close"] as NSArray)).firstMatch
        XCTAssertTrue(close.waitForExistence(timeout: 16))
        moment("selection-before-close")
        let bounds = close.frame.intersection(app.frame)
        XCTAssertGreaterThan(bounds.width, 0)
        XCTAssertGreaterThan(bounds.height, 0)
        XCTAssertLessThan(bounds.midX, app.frame.midX)
        XCTAssertLessThan(bounds.midY, video.frame.midY)
        app.coordinate(withNormalizedOffset: .zero).withOffset(CGVector(dx: bounds.midX, dy: bounds.midY)).tap()
        print("QA_TAP close-photos")
        see(home, "returned-from-photos")
        moment("cancelled-selection")
        pickerSource(true)
        chooseMovie("editing")
        if !native(["Add", "Add (1)", "Done", "Open", "Select", "Add 1 Item"],
                   "one-video", wait: 6, strict: false) {
            let header = see("Photos", "header", exact: true)
            let point = CGVector(dx: app.frame.width - 31, dy: header.frame.midY)
            app.coordinate(withNormalizedOffset: .zero).withOffset(point).tap()
            print("QA_LIMIT header-relative-accept")
        }
        reviewAndProcess(count: 1)
        tap("Export to Files", "first-export")
        see("Save", "choose-destination", exact: true, timeout: 30)
        moment("first-save")
        dismissSave()
        see("Export canceled.", "still-available", timeout: 35)
        moment("cancelled-export")
        tap("Export to Files", "retry-export")
        see("Save", "files-retry", exact: true, timeout: 30)
        moment("retry-save")
        _ = native(["Save"], "confirm-export", wait: 20)
        see("Copy saved to Files.", "file-delivered", timeout: 45)
        moment("exported-video")
        print("QA_JOURNEY library-to-files")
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
        let screen = app.frame
        let rectangles = visibleAssetFrames(photo)
        let origin = app.coordinate(withNormalizedOffset: CGVector(dx: 0, dy: 0))
        let header = item("Photos", exact: true)
        print("QA_STATE bounded-assets-\(rectangles.count)")
        let positions = rectangles.reduce(into: [CGPoint]()) { points, frame in
            if !points.contains(frame.centerPoint) { points.append(frame.centerPoint) }
        }
        let taps: [CGPoint]
        if positions.count >= 2 && abs(positions[0].y - positions[1].y) < 5 {
            taps = Array(positions.prefix(2))
        } else {
            guard header.exists, header.frame.midY < screen.height * 0.32 else {
                moment("missing-selection")
                return XCTFail("Picker heading unavailable")
            }
            print("QA_LIMIT header-relative-grid")
            let w = screen.width / 3
            let y = header.frame.maxY + 12 + w / 2
            taps = [CGPoint(x: w / 2, y: y), CGPoint(x: w * 1.5, y: y)]
        }
        for point in taps {
            origin.withOffset(CGVector(dx: point.x, dy: point.y)).tap()
        }
        moment("selected")
        if !native(["Add", "Add (2)", "Done", "Open", "Select", "Add 2 Items"],
                   "add", wait: 6, strict: false) {
            guard header.exists else { return XCTFail("Picker not in expected state") }
            print("QA_LIMIT header-relative-accept")
            origin.withOffset(CGVector(dx: screen.width - 31, dy: header.frame.midY)).tap()
        }
        reviewAndProcess(count: 2)
        print("QA_JOURNEY photos-batch")
    }

    func testInterruptedActivationAndRevocation() {
        launch("--qa-reset", "--qa-hold")
        defer { app.terminate() }
        requireFresh("start")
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
        untilHittable("Use a different key", "replacement").tap()
        see("Show license key", "new-key")
        untilHittable("Activate / retry", "submit-empty").tap()
        XCTAssertTrue(app.keyboards.firstMatch.waitForExistence(timeout: 8))
        XCTAssertFalse(item(home).exists)
        moment("empty-key")
        // A controlled refusal must leave the saved identity recoverable.
        untilHittable("Restore saved license", "restore-saved", tries: 8).tap()
        see("Use a different key", "still-inactive", timeout: 25)
        XCTAssertFalse(item(home).exists)
        moment("restored-refusal")
        print("QA_JOURNEY explicit-restore")
        app.terminate()
        launch("--qa-connected")
        see(home, "restored-again", timeout: 25)
        moment("recovered")
        print("QA_JOURNEY restored-subscription")

        // A reply that arrives after Flutter's deadline must not expose the
        // workspace. Only an explicit, fresh check may open the editor.
        app.terminate()
        launch("--qa-reset", "--qa-late-answer")
        requireFresh("late-start")
        enter("sample")
        see("Verification timed out", "check-delayed", timeout: 65)
        XCTAssertFalse(item("Connection timed out").exists)
        XCTAssertFalse(item("Show license key").exists)
        XCTAssertFalse(item(home).exists)
        moment("delayed")
        // The first simulated transport returns about two seconds after the
        // deadline. Keep the screen visible past that reply before retrying.
        RunLoop.current.run(until: Date().addingTimeInterval(5))
        XCTAssertFalse(item(home).exists)
        tap("Retry verification", "check-again")
        see(home, "check-restored", timeout: 30)
        moment("verified-again")
        print("QA_JOURNEY late-reply-recovery")
    }
}
#endif
