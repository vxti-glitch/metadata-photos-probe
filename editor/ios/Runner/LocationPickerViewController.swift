// Swift 5 · LocationPickerViewController.swift · iOS 17 · map selection and on-demand location
import UIKit
import MapKit
import CoreLocation

// Core Location delivers callbacks on the run loop where we create the
// manager below. Its SDK protocol does not express that actor contract.
@MainActor
final class LocationPickerViewController: UIViewController, MKMapViewDelegate, UISearchBarDelegate, @preconcurrency CLLocationManagerDelegate {
    private let initialLat: Double?
    private let initialLng: Double?
    private let onSelect: (CLLocationCoordinate2D?) -> Void
    private var mapView: MKMapView!
    private var annotation: MKPointAnnotation?
    private let instructionView = UIScrollView()
    private let pinHint = "Tap to drop a pin. Touch and hold to drag it. Search needs internet."
    private let instructionLabel = UILabel()
    private var search: MKLocalSearch?
    private var searchTimeout: Task<Void, Never>?
    private var manager: CLLocationManager?
    var isRequestingLocation: Bool { manager != nil }
    private var waitingForLocation = false
    private var timeout: Task<Void, Never>?
    private let searchBar = UISearchBar()
    private let locate = UIButton(type: .system)
    private var stacked: [NSLayoutConstraint] = []
    private var inline: [NSLayoutConstraint] = []
    private var sideBySide = false
    private var lineHeightFloor: NSLayoutConstraint?
    private var lineHeightCeiling: NSLayoutConstraint?

    init(initialLat: Double?, initialLng: Double?, onSelect: @escaping (CLLocationCoordinate2D?) -> Void) {
        self.initialLat = initialLat
        self.initialLng = initialLng
        self.onSelect = onSelect
        super.init(nibName: nil, bundle: nil)
    }
    required init?(coder: NSCoder) { fatalError() }

    override func viewDidLoad() {
        super.viewDidLoad()
        title = "Choose location"
        view.backgroundColor = .systemBackground

        mapView = MKMapView(frame: view.bounds)
        mapView.autoresizingMask = [.flexibleWidth, .flexibleHeight]
        mapView.delegate = self
        mapView.insetsLayoutMarginsFromSafeArea = false
        mapView.accessibilityHint = "Tap the map to place a location pin."
        view.addSubview(mapView)
        searchBar.delegate = self
        searchBar.searchBarStyle = .minimal
        searchBar.backgroundColor = .secondarySystemBackground
        searchBar.layer.cornerRadius = 15
        searchBar.placeholder = "Search for a place or address"
        searchBar.searchTextField.accessibilityLabel = searchBar.placeholder
        searchBar.returnKeyType = .search
        searchBar.translatesAutoresizingMaskIntoConstraints = false
        view.addSubview(searchBar)
        locate.setImage(UIImage(systemName: "location.fill"), for: .normal)
        locate.backgroundColor = .secondarySystemBackground
        locate.layer.cornerRadius = 23
        locate.accessibilityLabel = "Use current location"
        locate.accessibilityHint = "Ask this iPhone for one position and place a pin."
        locate.addTarget(self, action: #selector(currentLocation), for: .touchUpInside)
        locate.translatesAutoresizingMaskIntoConstraints = false
        view.addSubview(locate)
        let guide = view.safeAreaLayoutGuide
        stacked = [
            searchBar.trailingAnchor.constraint(equalTo: guide.trailingAnchor, constant: -12),
            locate.topAnchor.constraint(equalTo: searchBar.bottomAnchor, constant: 8)
        ]
        inline = [
            searchBar.trailingAnchor.constraint(equalTo: locate.leadingAnchor, constant: -8),
            locate.centerYAnchor.constraint(equalTo: searchBar.centerYAnchor)
        ]
        NSLayoutConstraint.activate(stacked + [
            searchBar.topAnchor.constraint(equalTo: guide.topAnchor, constant: 8),
            searchBar.heightAnchor.constraint(greaterThanOrEqualToConstant: 48),
            searchBar.leadingAnchor.constraint(equalTo: guide.leadingAnchor, constant: 12),
            locate.trailingAnchor.constraint(equalTo: guide.trailingAnchor, constant: -12),
            locate.widthAnchor.constraint(equalToConstant: 46),
            locate.heightAnchor.constraint(equalToConstant: 46)
        ])

        let gesture = UILongPressGestureRecognizer(target: self, action: #selector(handleLongPress(_:)))
        mapView.addGestureRecognizer(gesture)

        let tap = UITapGestureRecognizer(target: self, action: #selector(handleTap(_:)))
        mapView.addGestureRecognizer(tap)

        navigationItem.leftBarButtonItem = UIBarButtonItem(title: "Cancel", style: .plain, target: self, action: #selector(cancelTapped))
        navigationItem.rightBarButtonItem = UIBarButtonItem(title: "Apply", style: .done, target: self, action: #selector(applyTapped))
        navigationItem.rightBarButtonItem?.isEnabled = false

        instructionView.backgroundColor = .secondarySystemBackground
        instructionView.layer.cornerRadius = 12
        instructionView.translatesAutoresizingMaskIntoConstraints = false
        instructionView.isAccessibilityElement = true
        instructionView.accessibilityLabel = "Tap the map to place a location pin."
        instructionLabel.text = pinHint
        instructionView.accessibilityLabel = instructionLabel.text
        instructionLabel.textColor = .label
        instructionLabel.font = .preferredFont(forTextStyle: .subheadline)
        instructionLabel.adjustsFontForContentSizeCategory = true
        instructionLabel.textAlignment = .center
        instructionLabel.numberOfLines = 0
        instructionLabel.isAccessibilityElement = false
        instructionLabel.translatesAutoresizingMaskIntoConstraints = false
        view.addSubview(instructionView)
        instructionView.addSubview(instructionLabel)
        instructionView.contentInsetAdjustmentBehavior = .never
        instructionView.isDirectionalLockEnabled = true
        instructionLabel.setContentCompressionResistancePriority(.required, for: .vertical)
        let content = instructionView.contentLayoutGuide
        let frame = instructionView.frameLayoutGuide
        // Let a short coordinate fit its text. Longer announcements at
        // accessibility sizes scroll without covering the whole map.
        let fit = frame.heightAnchor.constraint(equalTo: content.heightAnchor)
        fit.priority = .defaultHigh
        let third = frame.heightAnchor.constraint(lessThanOrEqualTo: guide.heightAnchor, multiplier: 1.0 / 3)
        third.priority = UILayoutPriority(850)
        let touchRoom = frame.topAnchor.constraint(greaterThanOrEqualTo: locate.bottomAnchor, constant: 56)
        touchRoom.priority = UILayoutPriority(980)
        let belowSearch = frame.topAnchor.constraint(greaterThanOrEqualTo: searchBar.bottomAnchor, constant: 56)
        belowSearch.priority = touchRoom.priority
        let minimum = frame.heightAnchor.constraint(greaterThanOrEqualToConstant: 44)
        lineHeightFloor = minimum
        lineHeightCeiling = third
        minimum.priority = UILayoutPriority(990)
        NSLayoutConstraint.activate([
            fit, third, touchRoom, belowSearch, minimum,
            instructionView.leadingAnchor.constraint(equalTo: guide.leadingAnchor, constant: 16),
            instructionView.trailingAnchor.constraint(equalTo: guide.trailingAnchor, constant: -16),
            instructionView.bottomAnchor.constraint(equalTo: guide.bottomAnchor, constant: -16),
            content.widthAnchor.constraint(equalTo: frame.widthAnchor),
            instructionLabel.leadingAnchor.constraint(equalTo: content.leadingAnchor, constant: 14),
            instructionLabel.trailingAnchor.constraint(equalTo: content.trailingAnchor, constant: -14),
            instructionLabel.topAnchor.constraint(equalTo: content.topAnchor, constant: 10),
            instructionLabel.bottomAnchor.constraint(equalTo: content.bottomAnchor, constant: -10)
        ])

        if let lat = initialLat, let lng = initialLng, abs(lat) <= 90, abs(lng) <= 180 {
            let coord = CLLocationCoordinate2D(latitude: lat, longitude: lng)
            setPin(at: coord)
            mapView.setRegion(MKCoordinateRegion(center: coord, latitudinalMeters: 2000, longitudinalMeters: 2000), animated: false)
        }
    }

    override func viewWillLayoutSubviews() {
        super.viewWillLayoutSubviews()
        let size = view.safeAreaLayoutGuide.layoutFrame.size
        let large = traitCollection.preferredContentSizeCategory.isAccessibilityCategory
        let compact = size.height < 390 || large
        if compact != sideBySide {
            NSLayoutConstraint.deactivate(sideBySide ? inline : stacked)
            sideBySide = compact
            NSLayoutConstraint.activate(sideBySide ? inline : stacked)
        }
        let hint = large ? "Search" : "Search for a place or address"
        if searchBar.placeholder != hint { searchBar.placeholder = hint }
        let line = ceil(instructionLabel.font.lineHeight)
        let minimum = max(44, line + 20)
        if let floor = lineHeightFloor, floor.constant != minimum { floor.constant = minimum }
        // For long messages, finish the first viewport at a full line.
        let allowance = size.height / 3
        let lines = max(1, ((allowance - 20) / line).rounded(.down))
        let extra = large ? max(minimum, lines * line + 20) - allowance : 0
        if let limit = lineHeightCeiling, limit.constant != extra { limit.constant = extra }
    }

    override func viewDidLayoutSubviews() {
        super.viewDidLayoutSubviews()
        // Keep the map's attribution and built-in controls clear of both panels.
        let space = view.safeAreaLayoutGuide.layoutFrame
        let top = max(locate.frame.maxY, searchBar.frame.maxY) - view.bounds.minY + 8
        let bottom = max(0, view.bounds.maxY - instructionView.frame.minY + 8)
        let margins = UIEdgeInsets(top: top, left: space.minX + 12, bottom: bottom, right: view.bounds.maxX - space.maxX + 12)
        if mapView.layoutMargins != margins { mapView.layoutMargins = margins }
    }

    @objc private func cancelTapped() {
        cancelRequests()
        dismiss(animated: true) { self.onSelect(nil) }
    }

    @objc private func applyTapped() {
        guard let coord = annotation?.coordinate, CLLocationCoordinate2DIsValid(coord) else { return }
        cancelRequests()
        dismiss(animated: true) { self.onSelect(coord) }
    }

    @objc private func handleTap(_ gesture: UITapGestureRecognizer) {
        if gesture.state == .ended {
            let point = gesture.location(in: mapView)
            let coord = mapView.convert(point, toCoordinateFrom: mapView)
            setPin(at: coord)
        }
    }

    @objc private func handleLongPress(_ gesture: UILongPressGestureRecognizer) {
        if gesture.state == .began {
            let point = gesture.location(in: mapView)
            let coord = mapView.convert(point, toCoordinateFrom: mapView)
            setPin(at: coord)
            let generator = UIImpactFeedbackGenerator(style: .medium)
            generator.impactOccurred()
        }
    }

    func setPin(at coord: CLLocationCoordinate2D) {
        guard CLLocationCoordinate2DIsValid(coord) else { return }
        cancelRequests()
        searchBar.resignFirstResponder()
        if let existing = annotation {
            existing.coordinate = coord
        } else {
            let pin = MKPointAnnotation()
            pin.coordinate = coord
            pin.title = "Selected location"
            mapView.addAnnotation(pin)
            annotation = pin
        }
        navigationItem.rightBarButtonItem?.isEnabled = true
        describe(coord)
    }

    private func message(_ text: String) {
        instructionView.setContentOffset(.zero, animated: false)
        instructionLabel.text = text
        instructionView.accessibilityLabel = text
        UIAccessibility.post(notification: .announcement, argument: text)
    }

    private func describe(_ coord: CLLocationCoordinate2D) {
        message(String(format: "%.6f, %.6f", locale: Locale(identifier: "en_US_POSIX"), coord.latitude, coord.longitude))
    }

    private func choose(_ coord: CLLocationCoordinate2D) {
        guard CLLocationCoordinate2DIsValid(coord) else { return }
        setPin(at: coord)
        mapView.setRegion(MKCoordinateRegion(center: coord, latitudinalMeters: 1200, longitudinalMeters: 1200),
                          animated: !UIAccessibility.isReduceMotionEnabled)
    }

    func mapView(_ mapView: MKMapView, viewFor annotation: MKAnnotation) -> MKAnnotationView? {
        guard annotation is MKPointAnnotation else { return nil }
        let view = MKMarkerAnnotationView(annotation: annotation, reuseIdentifier: "selected")
        view.isDraggable = true
        view.canShowCallout = false
        view.accessibilityLabel = "Selected pin"
        view.accessibilityHint = "Drag to adjust the position."
        return view
    }

    func mapView(_ mapView: MKMapView, annotationView view: MKAnnotationView,
                 didChange newState: MKAnnotationView.DragState, fromOldState oldState: MKAnnotationView.DragState) {
        if newState == .starting { cancelRequests() }
        if newState == .ending || newState == .canceling {
            view.setDragState(.none, animated: false)
            if let coord = annotation?.coordinate { describe(coord) }
        }
    }

    override func viewDidDisappear(_ animated: Bool) {
        super.viewDidDisappear(animated)
        cancelRequests()
    }

    private func cancelRequests() {
        searchTimeout?.cancel()
        timeout?.cancel()
        search?.cancel()
        search = nil
        waitingForLocation = false
        manager?.delegate = nil
        manager = nil
        locate.isEnabled = true
    }

    private func restorePinDescription() {
        if let point = annotation?.coordinate {
            describe(point)
        } else { message(pinHint) }
    }

    func searchBar(_ searchBar: UISearchBar, textDidChange searchText: String) {
        guard search != nil else { return }
        cancelRequests()
        restorePinDescription()
    }

    func searchBarSearchButtonClicked(_ searchBar: UISearchBar) {
        let phrase = (searchBar.text ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
        searchBar.resignFirstResponder()
        guard !phrase.isEmpty else { return }
        cancelRequests()
        message("Searching Apple Maps…")
        let req = MKLocalSearch.Request()
        req.naturalLanguageQuery = String(phrase.prefix(240))
        if annotation != nil { req.region = mapView.region }
        let operation = MKLocalSearch(request: req)
        search = operation
        searchTimeout = Task { @MainActor [weak self, weak operation] in
            do { try await Task.sleep(nanoseconds: 15_000_000_000) } catch { return }
            guard let self, let operation, self.search === operation else { return }
            self.cancelRequests()
            self.message("Search timed out. Check your connection or enter coordinates.")
        }
        Task { @MainActor [weak self] in
            do {
                guard self?.search === operation else { return }
                let answer = try await operation.start()
                guard let self, self.search === operation else { return }
                self.searchTimeout?.cancel()
                self.search = nil
                let places = Array(answer.mapItems.prefix(8))
                guard !places.isEmpty else { self.message("No matches. Try a different place or address."); return }
                let menu = UIAlertController(title: "Choose a result", message: nil, preferredStyle: .actionSheet)
                for place in places {
                    let detail = [place.name, place.placemark.locality, place.placemark.country]
                        .compactMap { $0 }.joined(separator: ", ")
                    let point = place.placemark.coordinate
                    menu.addAction(UIAlertAction(title: detail.isEmpty ? "Map result" : detail, style: .default) { [weak self] _ in
                        self?.choose(point)
                    })
                }
                menu.addAction(UIAlertAction(title: "Cancel", style: .cancel) { [weak self] _ in
                    self?.restorePinDescription()
                })
                menu.popoverPresentationController?.sourceView = self.searchBar
                menu.popoverPresentationController?.sourceRect = self.searchBar.bounds
                self.present(menu, animated: true)
            } catch {
                guard let self, self.search === operation else { return }
                self.cancelRequests()
                self.message("No results. Try another place or check your connection.")
            }
        }
    }

    @objc private func currentLocation() {
        cancelRequests()
        searchBar.resignFirstResponder()
        locate.isEnabled = false
        message("Finding your location…")
        let location = CLLocationManager()
        location.desiredAccuracy = kCLLocationAccuracyHundredMeters
        manager = location
        location.delegate = self
        if location.authorizationStatus == .notDetermined { location.requestWhenInUseAuthorization() }
        else { locationManagerDidChangeAuthorization(location) }
    }

    func locationManagerDidChangeAuthorization(_ location: CLLocationManager) {
        guard location === manager else { return }
        switch location.authorizationStatus {
        case .authorizedWhenInUse, .authorizedAlways:
            guard !waitingForLocation else { return }
            waitingForLocation = true
            location.requestLocation()
            timeout = Task { @MainActor [weak self, weak location] in
                do { try await Task.sleep(nanoseconds: 18_000_000_000) } catch { return }
                guard let self, let location, location === self.manager else { return }
                self.cancelRequests()
                self.message("No position received. Drop a pin or enter coordinates.")
            }
        case .notDetermined: return
        default:
            cancelRequests()
            message("Location access is off. Drop a pin or use coordinates. You can also change access in Settings.")
        }
    }

    func locationManager(_ location: CLLocationManager, didUpdateLocations locations: [CLLocation]) {
        guard location === manager else { return }
        guard let latest = locations.last, latest.horizontalAccuracy >= 0,
              abs(latest.timestamp.timeIntervalSinceNow) <= 60, CLLocationCoordinate2DIsValid(latest.coordinate) else {
            cancelRequests()
            message("No recent reading. Drop a pin or enter coordinates.")
            return
        }
        choose(latest.coordinate)
        message("Estimated accuracy ±\(Int(min(latest.horizontalAccuracy, 1_000_000).rounded())) m. Adjust the pin before applying.")
    }

    func locationManager(_ location: CLLocationManager, didFailWithError error: Error) {
        guard location === manager else { return }
        cancelRequests()
        message("Position unavailable. You can still place the pin yourself.")
    }
}
