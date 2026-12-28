import CMGCore
import CMGGlasses
import Foundation
import MWDATMockDevice
import Testing

private final class Fixture {}

@MainActor
private final class Reports {
    var all: [Bool?] = []
}

/// The mock kit changes process-wide state. The app host supplies DAT's Info.plist.
@Suite(.serialized)
@MainActor
struct CameraTests {
    private func wait(until ready: () -> Bool) async throws {
        for _ in 0..<200 {
            if ready() { return }
            try await Task.sleep(for: .milliseconds(50))
        }
        try #require(ready())
    }

    private func withGlasses(
        allowed: Bool = true, _ body: (MetaGlassesCamera, any MockGlasses) async throws -> Void
    ) async throws {
        let suite = UUID().uuidString
        let defaults = try #require(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let camera = MetaGlassesCamera(settings: SettingsStore(defaults: defaults))
        #expect(!camera.isReady)
        // Configure DAT before enabling the kit. Build the selector after the mock is active.
        camera.enabled = true
        camera.enabled = false
        let kit = MockDeviceKit.shared
        kit.enable(config: MockDeviceKitConfig(initialPermissionsGranted: allowed))
        camera.enabled = true
        do {
            let glasses = try kit.pairGlasses(model: .rayBanMeta)
            let url = try #require(Bundle(for: Fixture.self).url(forResource: "Pattern", withExtension: "mp4"))
            glasses.services.camera.setCameraFeed(fileURL: url)
            glasses.powerOn()
            glasses.unfold()
            glasses.don()
            try await wait { camera.hasDevice }
            await camera.refresh()
            try await wait { camera.isRegistered && camera.isReady == allowed }
            try await body(camera, glasses)
        } catch {
            camera.enabled = false
            await kit.disable()
            throw error
        }
        camera.enabled = false
        await kit.disable()
    }

    private func record(_ camera: MetaGlassesCamera) async throws -> CameraRecording {
        try await limited(Task { try await camera.record(for: .seconds(1)) })
    }

    private func limited(_ task: Task<CameraRecording, any Error>) async throws -> CameraRecording {
        let deadline = Task {
            try await Task.sleep(for: .seconds(15))
            task.cancel()
        }
        defer { deadline.cancel() }
        return try await task.value
    }

    @Test func twoRecordingsStartWithParameterSetsAndRandomAccessPictures() async throws {
        try await withGlasses { camera, _ in
            for _ in 0..<2 {
                let result = try await record(camera)
                #expect(result.duration >= .seconds(1))
                let bytes = [UInt8](result.hevc)
                var types: [UInt8] = []
                for i in bytes.indices.dropLast(4) where bytes[i...i+3].elementsEqual([0, 0, 0, 1]) {
                    let type = (bytes[i+4] >> 1) & 63
                    types.append(type)
                    // DAT can repeat the parameter sets inside the key frame. Stop at the first picture.
                    if type < 32 { break }
                }
                #expect(types.prefix(3).elementsEqual([32, 33, 34]))
                let first = try #require(types.last)
                #expect((16...23).contains(first))
            }
        }
    }

    @Test func permissionDenied() async throws {
        try await withGlasses(allowed: false) { camera, _ in
            #expect(camera.problem?.step == .permission)
            await #expect(throws: CameraFailure.permissionDenied) { try await record(camera) }
        }
    }

    /// With no permission for the camera, so also with no session (ADR 0065).
    @Test func glassesTellThatTheyAreTakenOffAndPutOnAgain() async throws {
        try await withGlasses(allowed: false) { camera, glasses in
            let reports = Reports()
            camera.onWorn = { reports.all.append($0) }
            glasses.doff()
            try await wait { reports.all.last == .some(false) }
            glasses.don()
            try await wait { reports.all.last == .some(true) }
            #expect(!camera.isRecording)
        }
    }

    @Test func anUnregisteredAppSaysSo() async throws {
        let suite = UUID().uuidString
        let defaults = try #require(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let camera = MetaGlassesCamera(settings: SettingsStore(defaults: defaults))
        #expect(camera.problem == CameraProblem(step: .off))
        // As in `withGlasses`: DAT first, then the mock, then the selector.
        camera.enabled = true
        camera.enabled = false
        let kit = MockDeviceKit.shared
        kit.enable(config: MockDeviceKitConfig(initiallyRegistered: false))
        camera.enabled = true
        await camera.refresh()
        #expect(camera.problem?.step == .registration)
        camera.enabled = false
        await kit.disable()
    }

    @Test func theSwitchOffAndOnBecomesReadyAgain() async throws {
        try await withGlasses { camera, _ in
            #expect(camera.problem == nil)
            camera.enabled = false
            #expect(camera.problem == CameraProblem(step: .off))
            camera.enabled = true
            try await wait { camera.isReady }
        }
    }

    @Test func settingsDecodesTheFirstPictureAndReleasesAudio() async throws {
        try await withGlasses { camera, _ in
            let ownership = AudioOwnership()
            let picture = try await camera.testPicture(ownership: ownership)
            #expect(picture.bytes > 0)
            #expect(picture.total >= picture.first + .seconds(1))
            #expect(ownership.owner == nil)
        }
    }

    @Test func powerOffDuringCapture() async throws {
        try await withGlasses { camera, glasses in
            let task = Task { try await camera.record(for: .seconds(60)) }
            defer { task.cancel() }
            try await wait { camera.firstPictureTime != nil }
            glasses.powerOff()
            // The session tells the end, not the device selector (ADR 0060). When it says nothing, the time limit does it.
            await #expect(throws: (any Error).self) { try await limited(task) }
            try await wait { !camera.isRecording }
        }
    }

    @Test func anOldAppOnTheGlassesNeedsAnUpdate() async throws {
        try await withGlasses { camera, glasses in
            glasses.services.setDATAppUpdateRequirementEnabled(true)
            await #expect(throws: CameraFailure.updateNeeded) { try await record(camera) }
            #expect(camera.update == .app)
            #expect(camera.recordingError != nil)
            glasses.services.setDATAppUpdateRequirementEnabled(false)
            _ = try await record(camera)
            #expect(camera.update == nil)
        }
    }

    @Test func oldFirmwareNeedsAnUpdate() async throws {
        try await withGlasses { camera, glasses in
            glasses.powerOff()
            glasses.services.setFirmwareUpdateRequirementEnabled(true)
            glasses.powerOn()
            glasses.unfold()
            glasses.don()
            for _ in 0..<100 where camera.update == nil {
                await camera.refresh()
                try await Task.sleep(for: .milliseconds(50))
            }
            #expect(camera.update == .firmware)
            await #expect(throws: CameraFailure.updateNeeded) { try await record(camera) }
        }
    }

    @Test func cancelAfterFirstPictureAndStartAgain() async throws {
        try await withGlasses { camera, _ in
            let task = Task { try await camera.record(for: .seconds(10)) }
            defer { task.cancel() }
            try await wait { camera.firstPictureTime != nil }
            task.cancel()
            try await wait { !camera.isRecording }
            await #expect(throws: CancellationError.self) { try await task.value }
            _ = try await record(camera)
        }
    }
}
