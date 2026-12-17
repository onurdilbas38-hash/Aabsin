import CoreLocation
import SwiftUI

enum LocationError: LocalizedError {
    case denied, unavailable
    var errorDescription: String? {
        switch self {
        case .denied:
            return "Aabsin darf deinen Standort nicht nutzen. Erlaube ihn in den iPhone-Einstellungen unter Aabsin."
        case .unavailable:
            return "Dein Standort ließ sich nicht bestimmen. Versuche es noch einmal oder gib einen Start ein."
        }
    }
}

struct LocationFix: Equatable, Sendable {
    var point: GeoPoint
    var accuracy: Double
    var date: Date
    /// Bewegungsrichtung in Grad, nur während du dich bewegst.
    var course: Double?
}

@MainActor
@Observable
final class LocationService: NSObject {
    private(set) var fix: LocationFix?
    private(set) var denied = false

    @ObservationIgnored var onFix: ((LocationFix) -> Void)?
    @ObservationIgnored private let manager = CLLocationManager()
    @ObservationIgnored private var waiting: [UUID: CheckedContinuation<GeoPoint, Error>] = [:]
    @ObservationIgnored private var tracking = false

    override init() {
        super.init()
        manager.delegate = self
        manager.desiredAccuracy = kCLLocationAccuracyHundredMeters
        updateDenied(manager.authorizationStatus)
    }

    /// Einmaliger Standort. Ein Wert, der jünger als 45 Sekunden ist, wird wiederverwendet.
    func current(maxAge: TimeInterval = 45) async throws -> GeoPoint {
        if let fix, Date().timeIntervalSince(fix.date) < maxAge, fix.accuracy < 300 { return fix.point }
        if denied { throw LocationError.denied }
        let id = UUID()
        return try await withCheckedThrowingContinuation { continuation in
            waiting[id] = continuation
            if manager.authorizationStatus == .notDetermined {
                manager.requestWhenInUseAuthorization()
            } else {
                manager.requestLocation()
            }
            Task { [weak self] in
                try? await Task.sleep(for: .seconds(20))
                self?.finish(id, with: .failure(LocationError.unavailable))
            }
        }
    }

    private func finish(_ id: UUID, with result: Result<GeoPoint, Error>) {
        waiting.removeValue(forKey: id)?.resume(with: result)
    }

    private func finishAll(with result: Result<GeoPoint, Error>) {
        for id in Array(waiting.keys) { finish(id, with: result) }
    }

    private func updateDenied(_ status: CLAuthorizationStatus) {
        denied = status == .denied || status == .restricted
    }

    // MARK: Begleitung im Hintergrund

    func askPermission() {
        if manager.authorizationStatus == .notDetermined { manager.requestWhenInUseAuthorization() }
    }

    /// Hält die App während einer Reise wach. Das iPhone zeigt dabei das Standortsymbol.
    func startTracking(precise: Bool) {
        manager.desiredAccuracy = precise ? kCLLocationAccuracyHundredMeters : kCLLocationAccuracyKilometer
        guard !tracking, !denied, manager.authorizationStatus != .notDetermined else { return }
        tracking = true
        manager.activityType = .otherNavigation
        manager.pausesLocationUpdatesAutomatically = false
        manager.allowsBackgroundLocationUpdates = true
        manager.showsBackgroundLocationIndicator = true
        manager.startUpdatingLocation()
    }

    func stopTracking() {
        guard tracking else { return }
        tracking = false
        manager.stopUpdatingLocation()
        manager.allowsBackgroundLocationUpdates = false
        manager.desiredAccuracy = kCLLocationAccuracyHundredMeters
    }

    private func received(_ new: LocationFix) {
        fix = new
        finishAll(with: .success(new.point))
        onFix?(new)
    }

    private func authorizationChanged(_ status: CLAuthorizationStatus) {
        updateDenied(status)
        if denied {
            finishAll(with: .failure(LocationError.denied))
        } else if status != .notDetermined, !waiting.isEmpty {
            manager.requestLocation()
        }
    }
}

extension LocationService: CLLocationManagerDelegate {
    nonisolated func locationManager(_ manager: CLLocationManager, didUpdateLocations locations: [CLLocation]) {
        guard let last = locations.last, last.horizontalAccuracy >= 0 else { return }
        let fix = LocationFix(point: GeoPoint(lat: last.coordinate.latitude, lon: last.coordinate.longitude),
                              accuracy: last.horizontalAccuracy, date: last.timestamp,
                              course: last.course >= 0 && last.speed > 2 ? last.course : nil)
        Task { @MainActor in self.received(fix) }
    }

    nonisolated func locationManager(_ manager: CLLocationManager, didFailWithError error: Error) {
        let transient = (error as? CLError)?.code == .locationUnknown
        guard !transient else { return }
        Task { @MainActor in self.finishAll(with: .failure(LocationError.unavailable)) }
    }

    nonisolated func locationManagerDidChangeAuthorization(_ manager: CLLocationManager) {
        let status = manager.authorizationStatus
        Task { @MainActor in self.authorizationChanged(status) }
    }
}
