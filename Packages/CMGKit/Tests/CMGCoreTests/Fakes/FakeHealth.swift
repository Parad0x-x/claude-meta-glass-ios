import CMGCore
import Foundation

/// The Health app of the phone. The test says what it holds and if it is closed.
@MainActor
final class FakeHealth: HealthSource {
    var battery: PhoneBattery? = PhoneBattery(percent: 64, isCharging: false)
    var asked: Bool? = true
    var result: Result<HealthSummary, HealthFailure> = .success(FakeHealth.steps(6_200))
    /// The read waits here when there is one.
    var gate: Gate?
    private(set) var reads = 0

    static func steps(_ count: Int) -> HealthSummary {
        var day = HealthDay(day: "2027-01-15")
        day.steps = count
        return HealthSummary(days: [day])
    }

    func isAsked() async -> Bool? {
        asked
    }

    func ask() async -> String? {
        asked = true
        return nil
    }

    func read() async throws -> HealthSummary {
        reads += 1
        await gate?.wait()
        return try result.get()
    }
}

/// A file of its own for each test. Nothing is in it before the test.
func healthFile() -> URL {
    FileManager.default.temporaryDirectory.appendingPathComponent("health-\(UUID().uuidString).json")
}
