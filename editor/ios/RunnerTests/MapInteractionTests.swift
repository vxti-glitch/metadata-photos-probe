// Swift 5 · MapInteractionTests.swift · iOS 17 · native picker lifecycle and compact layout
import XCTest
import MapKit
@testable import Runner

@MainActor
final class MapInteractionTests: XCTestCase {
    private func status(_ picker: LocationPickerViewController) throws -> UILabel {
        try XCTUnwrap(picker.view.subviews.first { $0.isAccessibilityElement && $0.accessibilityLabel?.hasPrefix("Tap to drop") == true }?.subviews.compactMap { $0 as? UILabel }.first)
    }

    func testEditingOrClearingAQueryCancelsItsPendingResult() async throws {
        let picker = LocationPickerViewController(initialLat: nil, initialLng: nil) { _ in XCTFail("No point applied") }
        let bar = try XCTUnwrap(picker.view.subviews.compactMap { $0 as? UISearchBar }.first)
        let label = try status(picker)
        let hint = label.text
        let apply = try XCTUnwrap(picker.navigationItem.rightBarButtonItem)
        for replacement in ["", "new query"] {
            bar.text = "Golden Gate Bridge"
            picker.searchBarSearchButtonClicked(bar)
            XCTAssertEqual(label.text, "Searching Apple Maps…")
            bar.text = replacement
            bar.delegate?.searchBar?(bar, textDidChange: replacement)
            XCTAssertEqual(label.text, hint)
            XCTAssertFalse(apply.isEnabled)
            XCTAssertFalse(picker.isRequestingLocation)
        }
        picker.viewDidDisappear(false)
        await Task.yield()
        XCTAssertNil(picker.presentedViewController)
    }

    func testMovingPinSupersedesSearchAndEditingKeepsTheSelectedPosition() async throws {
        let picker = LocationPickerViewController(initialLat: nil, initialLng: nil) { _ in XCTFail("No point applied") }
        let bar = try XCTUnwrap(picker.view.subviews.compactMap { $0 as? UISearchBar }.first)
        let label = try status(picker)
        let apply = try XCTUnwrap(picker.navigationItem.rightBarButtonItem)
        let untouched = label.text
        bar.text = "  "
        picker.searchBarSearchButtonClicked(bar)
        XCTAssertEqual(label.text, untouched)
        bar.text = "Tower Bridge"
        picker.searchBarSearchButtonClicked(bar)
        picker.setPin(at: CLLocationCoordinate2D(latitude: 1, longitude: 2))
        let chosen = label.text
        XCTAssertTrue(apply.isEnabled)
        XCTAssertNotEqual(untouched, chosen)
        picker.searchBarSearchButtonClicked(bar)
        bar.text = ""
        bar.delegate?.searchBar?(bar, textDidChange: "")
        XCTAssertEqual(label.text, chosen)
        XCTAssertTrue(apply.isEnabled)
        picker.viewDidDisappear(false)
        await Task.yield()
        XCTAssertNil(picker.presentedViewController)
    }

    func testLargestTextLeavesRoomForAnInteractiveMap() throws {
        for size in [CGSize(width: 320, height: 460), CGSize(width: 667, height: 288), CGSize(width: 393, height: 524)] {
            let picker = LocationPickerViewController(initialLat: nil, initialLng: nil) { _ in XCTFail("No point applied") }
            let label = try status(picker)
            let panel = try XCTUnwrap(label.superview)
            let locate = try XCTUnwrap(picker.view.subviews.compactMap { $0 as? UIButton }.first)
            let search = try XCTUnwrap(picker.view.subviews.compactMap { $0 as? UISearchBar }.first)
            let category = UITraitCollection(preferredContentSizeCategory: .accessibilityExtraExtraExtraLarge)
            picker.view.frame = CGRect(origin: .zero, size: size)
            picker.view.traitOverrides.preferredContentSizeCategory = .accessibilityExtraExtraExtraLarge
            label.font = UIFont.preferredFont(forTextStyle: .subheadline, compatibleWith: category)
            for text in [label.text ?? "", "Location access is off. Drop a pin or use coordinates. You can also change access in Settings."] {
                label.text = text
                picker.view.setNeedsLayout()
                picker.view.layoutIfNeeded()
                XCTAssertGreaterThanOrEqual(panel.frame.minY - max(locate.frame.maxY, search.frame.maxY), 56, "No usable map strip at \(size)")
                XCTAssertTrue(picker.view.bounds.contains(panel.frame))
                let required = label.sizeThatFits(CGSize(width: label.bounds.width, height: .greatestFiniteMagnitude))
                if required.height > label.bounds.height + 1 {
                    let scroller = (panel as? UIScrollView) ?? panel.superview as? UIScrollView
                    XCTAssertTrue(scroller?.isScrollEnabled == true)
                    XCTAssertGreaterThanOrEqual((scroller?.contentSize.height ?? 0) + 1, required.height)
                }
            }
        }
    }
}
