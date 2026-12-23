@testable import CMGAudio
import Testing

/// The rules for the one tap on input bus 0 (ADR 0028). A second tap on the same bus crashes the app,
/// so the recording and the speech recogniser must never hold it at the same time.
struct InputBusTapTests {
    @Test func startsFree() {
        #expect(InputBusTap().owner == nil)
    }

    @Test func aFreeBusCanBeClaimedByEitherOwner() throws {
        var forRecording = InputBusTap()
        try forRecording.claim(.recording)
        #expect(forRecording.owner == .recording)

        var forRecognition = InputBusTap()
        try forRecognition.claim(.recognition)
        #expect(forRecognition.owner == .recognition)
    }

    @Test func theRecognitionCannotTakeTheBusFromTheRecording() throws {
        var bus = InputBusTap()
        try bus.claim(.recording)
        #expect(throws: AudioEngineError.inputInUse) { try bus.claim(.recognition) }
        #expect(bus.owner == .recording)
    }

    @Test func theRecordingCannotTakeTheBusFromTheRecognition() throws {
        var bus = InputBusTap()
        try bus.claim(.recognition)
        #expect(throws: AudioEngineError.inputInUse) { try bus.claim(.recording) }
        #expect(bus.owner == .recognition)
    }

    @Test func aSecondRecordingCannotTakeTheBus() throws {
        var bus = InputBusTap()
        try bus.claim(.recording)
        #expect(throws: AudioEngineError.inputInUse) { try bus.claim(.recording) }
        #expect(bus.owner == .recording)
    }

    @Test func theRecognitionMayReplaceItsOwnTap() throws {
        var bus = InputBusTap()
        try bus.claim(.recognition)
        // The controller removes the old tap, releases it, and then claims again.
        bus.release(.recognition)
        try bus.claim(.recognition)
        #expect(bus.owner == .recognition)
    }

    @Test func availabilityCheckDoesNotChangeTheBus() throws {
        var bus = InputBusTap()
        try bus.checkAvailable(to: .recognition)
        #expect(bus.owner == nil)
        try bus.claim(.recognition)
        // The recognition may start again: it replaces its own tap.
        try bus.checkAvailable(to: .recognition)
        #expect(throws: AudioEngineError.inputInUse) { try bus.checkAvailable(to: .recording) }
        #expect(bus.owner == .recognition)
    }

    @Test func onlyTheOwnerCanReleaseTheBus() throws {
        var bus = InputBusTap()
        try bus.claim(.recording)
        bus.release(.recognition)
        #expect(bus.owner == .recording)
        bus.release(.recording)
        #expect(bus.owner == nil)
        // The bus is free again, so the other owner can take it.
        try bus.claim(.recognition)
        #expect(bus.owner == .recognition)
    }

    @Test func theErrorSaysInPlainEnglishThatTheMicrophoneIsInUse() {
        let text = AudioEngineError.inputInUse.description
        #expect(text.contains("in use"))
        #expect(text.contains("microphone"))
    }
}

/// The two entry points that tap input bus 0 must refuse, and not crash, when the other one holds the bus.
/// The guards run before the engine is touched, so these tests need no audio hardware.
@MainActor
struct AudioEngineControllerInputBusTests {
    @Test func startInputTapThrowsWhileTheRecordingHoldsTheBus() throws {
        let controller = AudioEngineController()
        try controller.inputBusTap.claim(.recording)
        #expect(throws: AudioEngineError.inputInUse) {
            try controller.startInputTap({ _ in }, onLost: {})
        }
        #expect(controller.inputBusTap.owner == .recording)
    }

    @Test func recordThrowsWhileTheRecognitionHoldsTheBus() async throws {
        let controller = AudioEngineController()
        try controller.inputBusTap.claim(.recognition)
        await #expect(throws: AudioEngineError.inputInUse) {
            try await controller.record(for: .seconds(1))
        }
        #expect(controller.inputBusTap.owner == .recognition)
    }

    @Test func recordThrowsWhileAnotherRecordingHoldsTheBus() async throws {
        let controller = AudioEngineController()
        try controller.inputBusTap.claim(.recording)
        await #expect(throws: AudioEngineError.inputInUse) {
            try await controller.record(for: .seconds(1))
        }
        #expect(controller.inputBusTap.owner == .recording)
    }

    @Test func stopInputTapKeepsTheTapOfTheRecording() throws {
        let controller = AudioEngineController()
        try controller.inputBusTap.claim(.recording)
        controller.stopInputTap()
        #expect(controller.inputBusTap.owner == .recording)
    }

    @Test func stopInputTapReleasesTheTapOfTheRecognition() throws {
        let controller = AudioEngineController()
        try controller.inputBusTap.claim(.recognition)
        controller.stopInputTap()
        #expect(controller.inputBusTap.owner == nil)
    }

    @Test func anEngineThatGoesAwayReportsTheLostTapOfTheRecognition() throws {
        let controller = AudioEngineController()
        var losses = 0
        controller.onInputTapLost = { losses += 1 }
        try controller.inputBusTap.claim(.recognition)

        controller.stop()

        #expect(losses == 1)
        #expect(controller.inputBusTap.owner == nil)
    }

    @Test func aTapThatWasGivenBackIsNotReportedAsLost() throws {
        let controller = AudioEngineController()
        var losses = 0
        controller.onInputTapLost = { losses += 1 }
        try controller.inputBusTap.claim(.recognition)

        controller.stopInputTap()
        controller.stop()

        #expect(losses == 0)
    }
}
