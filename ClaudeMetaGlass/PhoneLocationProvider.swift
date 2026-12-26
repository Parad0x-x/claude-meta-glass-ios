import CMGCore
import CoreLocation
import Foundation

/// Reads the phone's position for a question, when the owner allowed it. The position goes only with that question and is not saved.
@MainActor
final class PhoneLocationProvider: NSObject, PhoneLocating, CLLocationManagerDelegate {
    private struct Reading: Sendable {
        let latitude: Double
        let longitude: Double
        let accuracy: Double
        let taken: Date
    }

    private static let freshFor: TimeInterval = 60  // a fix this old is used again, so a run of questions does not wait
    private static let waitFor: Duration = .seconds(2)  // a question is never held up longer than this for a position

    private let manager = CLLocationManager()
    private var last: Reading?
    private var waiting: CheckedContinuation<Reading?, Never>?
    private var generation = 0

    override init() {
        super.init()
        manager.delegate = self
        manager.desiredAccuracy = kCLLocationAccuracyHundredMeters  // a city is enough for weather, and it uses less battery
        if manager.authorizationStatus == .notDetermined {
            manager.requestWhenInUseAuthorization()
        }
    }

    func currentFix() async -> PhoneFix? {
        guard [.authorizedWhenInUse, .authorizedAlways].contains(manager.authorizationStatus),
              CLLocationManager.locationServicesEnabled() else {
            return nil
        }
        if let last, Date().timeIntervalSince(last.taken) < Self.freshFor {
            return fix(last)
        }
        generation += 1
        let mine = generation
        let reading: Reading? = await withCheckedContinuation { continuation in
            finish(nil)  // only one question waits for a position at a time
            waiting = continuation
            manager.requestLocation()
            Task {
                try? await Task.sleep(for: Self.waitFor)
                self.finish(nil, ifGeneration: mine)
            }
        }
        return reading.map(fix)
    }

    private func finish(_ reading: Reading?, ifGeneration expected: Int? = nil) {
        guard expected == nil || expected == generation, let continuation = waiting else {
            return
        }
        waiting = nil
        continuation.resume(returning: reading)
    }

    private func fix(_ reading: Reading) -> PhoneFix {
        PhoneFix(
            latitude: reading.latitude,
            longitude: reading.longitude,
            accuracyMeters: reading.accuracy,
            ageSeconds: max(0, Date().timeIntervalSince(reading.taken))
        )
    }

    nonisolated func locationManager(_ manager: CLLocationManager, didUpdateLocations locations: [CLLocation]) {
        guard let location = locations.last, location.horizontalAccuracy >= 0 else {
            return
        }
        let reading = Reading(
            latitude: location.coordinate.latitude,
            longitude: location.coordinate.longitude,
            accuracy: location.horizontalAccuracy,
            taken: location.timestamp
        )
        Task { @MainActor in
            self.last = reading
            self.finish(reading)
        }
    }

    nonisolated func locationManager(_ manager: CLLocationManager, didFailWithError error: any Error) {
        Task { @MainActor in
            self.finish(nil)
        }
    }
}
