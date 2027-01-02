// Swift 5 · MapInteractionTests.swift · iOS 17 · native picker lifecycle and compact layout
import XCTest
import MapKit
@testable import Runner

@MainActor
final class MapInteractionTests: XCTestCase {
    func testMapBridgeAcceptsOnlyACompleteNumericPointOrExplicitlyEmptySelection() throws {
        func read(_ lat: Any, _ lon: Any) throws -> (latitude: Double?, longitude: Double?) {
            try NativeMediaBridge.locationPoint(["latitude": lat, "longitude": lon])
        }
        let empty = try read(NSNull(), NSNull())
        XCTAssertNil(empty.latitude)
        XCTAssertNil(empty.longitude)
        for (latitude, longitude) in [(0.0, 0.0), (-90, 180), (90, -180), (-0.125, 3.5)] {
            let point = try read(latitude, longitude)
            XCTAssertEqual(point.latitude, latitude)
            XCTAssertEqual(point.longitude, longitude)
        }
        let invalid: [Any] = [NSNull(), true, false, "1", Double.nan, Double.infinity, -Double.infinity]
        for value in invalid {
            XCTAssertThrowsError(try read(value, 2))
            XCTAssertThrowsError(try read(1, value))
        }
        XCTAssertThrowsError(try read(90.01, 0))
        XCTAssertThrowsError(try read(-90.01, 0))
        XCTAssertThrowsError(try read(0, 180.01))
        XCTAssertThrowsError(try read(0, -180.01))
        XCTAssertThrowsError(try NativeMediaBridge.locationPoint([:]))
    }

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

    private func record(_ view: UIView, _ name: String) throws {
        // Offscreen UIKit control test. Replace only the tile layer with
        // a neutral fill. No map tiles, positions, real search or account data.
        let map = try XCTUnwrap(view.subviews.compactMap { $0 as? MKMapView }.first)
        guard map.annotations.isEmpty else { return XCTFail("Unexpected map content") }
        map.isHidden = true
        view.backgroundColor = UIColor.systemTeal
        defer { map.isHidden = false }
        let format = UIGraphicsImageRendererFormat()
        format.scale = 2
        let renderer = UIGraphicsImageRenderer(bounds: view.bounds, format: format)
        let png = renderer.pngData { _ in
            XCTAssertTrue(view.drawHierarchy(in: view.bounds, afterScreenUpdates: true))
        }
        let snap = XCTAttachment(data: png, uniformTypeIdentifier: "public.png")
        snap.name = "qa-map-" + name
        snap.lifetime = .keepAlways
        add(snap)
    }

    func testLargestTextLeavesRoomForAnInteractiveMap() throws {
        let layouts: [(String, CGFloat, CGFloat)] = [("compact", 320, 460), ("wide", 667, 288), ("regular", 393, 524)]
        let scene = try XCTUnwrap(UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }
            .first { $0.activationState == .foregroundActive })
        let window = UIWindow(windowScene: scene)
        let host = UIViewController()
        window.rootViewController = host
        window.isHidden = false
        defer {
            window.isHidden = true
            window.rootViewController = nil
        }
        for (name, width, height) in layouts {
            let size = CGSize(width: width, height: height)
            let picker = LocationPickerViewController(initialLat: nil, initialLng: nil) { _ in XCTFail("No point applied") }
            // Attach to a real hierarchy so UIKit propagates appearance and
            // font metrics. Render the unscaled content, excluding window chrome.
            let holder = UIView(frame: CGRect(origin: .zero, size: size))
            holder.center = CGPoint(x: host.view.bounds.midX, y: host.view.bounds.midY)
            holder.transform = CGAffineTransform(scaleX: 0.4, y: 0.4)
            host.view.addSubview(holder)
            host.addChild(picker)
            holder.addSubview(picker.view)
            picker.didMove(toParent: host)
            defer {
                picker.willMove(toParent: nil)
                picker.view.removeFromSuperview()
                picker.removeFromParent()
                holder.removeFromSuperview()
            }
            let label = try status(picker)
            let panel = try XCTUnwrap(label.superview)
            let locate = try XCTUnwrap(picker.view.subviews.compactMap { $0 as? UIButton }.first)
            let search = try XCTUnwrap(picker.view.subviews.compactMap { $0 as? UISearchBar }.first)
            let hint = label.text ?? ""
            picker.view.frame = CGRect(origin: .zero, size: size)
            for style in [UIUserInterfaceStyle.light, .dark] {
                window.overrideUserInterfaceStyle = style
                picker.overrideUserInterfaceStyle = style
                host.view.updateTraitsIfNeeded()
                for scale in [UIContentSizeCategory.large, .accessibilityExtraExtraExtraLarge] {
                    picker.traitOverrides.preferredContentSizeCategory = scale
                    picker.view.updateTraitsIfNeeded()
                    label.updateTraitsIfNeeded()
                    XCTAssertEqual(label.traitCollection.userInterfaceStyle, style)
                    XCTAssertEqual(label.traitCollection.preferredContentSizeCategory, scale)
                    if scale == .large { XCTAssertLessThan(label.font.pointSize, 20) }
                    else { XCTAssertGreaterThan(label.font.pointSize, 35) }
                    let condition = [name, style == .dark ? "dark" : "light", scale == .large ? "regular" : "largest"].joined(separator: "-")
                    for text in [hint, LocationPickerViewController.accessOff] {
                        label.text = text
                        picker.view.setNeedsLayout()
                        picker.view.layoutIfNeeded()
                        if text != hint {
                            try record(picker.view, condition)
                            // At AX5 the instruction panel may show only one line.
                            // The denial itself must fit before scrolling.
                            let status = try XCTUnwrap(text.split(separator: "\n").first)
                            XCTAssertTrue(status.contains("off."))
                            let first = UILabel()
                            first.font = label.font
                            first.text = String(status)
                            XCTAssertLessThanOrEqual(first.intrinsicContentSize.width, label.bounds.width, condition)
                        }
                        let map = try XCTUnwrap(picker.view.subviews.compactMap { $0 as? MKMapView }.first)
                        XCTAssertLessThanOrEqual(map.frame.maxY - map.layoutMargins.bottom, panel.frame.minY - 7, condition)
                        XCTAssertGreaterThanOrEqual(panel.frame.minY - max(locate.frame.maxY, search.frame.maxY), 56, condition)
                        XCTAssertTrue(picker.view.bounds.contains(panel.frame))
                        XCTAssertGreaterThanOrEqual(panel.frame.height, max(44, ceil(label.font.lineHeight) + 20))
                        XCTAssertFalse(search.frame.intersects(locate.frame))
                        XCTAssertTrue(picker.view.bounds.contains(locate.frame))
                        XCTAssertGreaterThanOrEqual(search.frame.height, 48)
                        if scale.isAccessibilityCategory {
                            XCTAssertEqual(search.placeholder, "Search")
                            XCTAssertGreaterThan(search.frame.width, 225)
                        }
                        let required = label.sizeThatFits(CGSize(width: label.bounds.width, height: .greatestFiniteMagnitude))
                        XCTAssertGreaterThanOrEqual(label.bounds.height + 1, required.height)
                        if required.height > panel.bounds.height - 19 {
                            let scroller = (panel as? UIScrollView) ?? panel.superview as? UIScrollView
                            XCTAssertTrue(scroller?.isScrollEnabled == true)
                            XCTAssertGreaterThanOrEqual((scroller?.contentSize.height ?? 0) + 1, required.height + 20)
                            scroller?.scrollRectToVisible(CGRect(x: 1, y: required.height + 16, width: 1, height: 2), animated: false)
                            XCTAssertGreaterThan(scroller?.contentOffset.y ?? 0, 0)
                            scroller?.setContentOffset(.zero, animated: false)
                        }
                    }
                }
            }
        }
    }
}