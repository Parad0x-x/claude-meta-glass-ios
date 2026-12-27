import CMGCore
import CoreLocation
import Foundation
import UIKit

/// Reads the phone's position for a question, when the owner allowed it. The position goes only with that question and is not saved.
@MainActor
final class PhoneLocationProvider: NSObject, PhoneLocating, CLLocationManagerDelegate {
    private struct Reading: Sendable {
        let latitude: Double
        let longitude: Double
        let accuracy: Double
        let taken: Date
    }

    private static let freshFor: TimeInterval = 60  // an older fix is still sent, but a new one is asked for
    private static let usableFor: TimeInterval = 30 * 60  // the gateway takes none that is older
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
        let age = last.map { Date().timeIntervalSince($0.taken) } ?? .infinity
        if age < Self.freshFor {
            return last.map(fix)
        }
        // With "when in use", iOS may never answer an app in the background, and there the glasses are used most (ADR 0062).
        if age < Self.usableFor || UIApplication.shared.applicationState != .active {
            manager.requestLocation()  // for the next question
            return age < Self.usableFor ? last.map(fix) : nil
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
