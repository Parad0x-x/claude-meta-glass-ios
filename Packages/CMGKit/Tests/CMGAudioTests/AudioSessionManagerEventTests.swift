import AVFAudio
@testable import CMGAudio
import CMGCore
import Testing

/// The events stream must observe from the moment it is made. An event posted between
/// reading `events` and the first `next()` must still arrive.
/// The time limit turns a lost event (a wait that never ends) into a failure.
/// Serialized: the tests post to the same shared audio session, so in parallel
/// one test's stream would receive the event of another test.
@Suite(.serialized, .timeLimit(.minutes(1)))
struct AudioSessionManagerEventTests {
    @Test func routeChangeRightAfterSubscribingArrives() async {
        let events = AudioSessionManager().events

        NotificationCenter.default.post(
            name: AVAudioSession.routeChangeNotification,
            object: AVAudioSession.sharedInstance(),
            userInfo: [AVAudioSessionRouteChangeReasonKey: AVAudioSession.RouteChangeReason.oldDeviceUnavailable.rawValue]
        )

        var iterator = events.makeAsyncIterator()
        guard case let .routeChanged(_, reason) = await iterator.next() else {
            Issue.record("Expected a route change")
            return
        }
        #expect(reason == .oldDeviceUnavailable)
    }

    @Test func interruptionRightAfterSubscribingArrives() async {
        let events = AudioSessionManager().events

        NotificationCenter.default.post(
            name: AVAudioSession.interruptionNotification,
            object: AVAudioSession.sharedInstance(),
            userInfo: [AVAudioSessionInterruptionTypeKey: AVAudioSession.InterruptionType.began.rawValue]
        )

        var iterator = events.makeAsyncIterator()
        #expect(await iterator.next() == .interruptionBegan)
    }

    @Test func resetOfTheMediaServicesRightAfterSubscribingArrives() async {
        let events = AudioSessionManager().events

        NotificationCenter.default.post(
            name: AVAudioSession.mediaServicesWereResetNotification,
            object: AVAudioSession.sharedInstance()
        )

        var iterator = events.makeAsyncIterator()
        #expect(await iterator.next() == .mediaServicesReset)
    }

    /// Armed mode waits for this event when the glasses are away (ADR 0044).
    @Test func glassesThatConnectRightAfterSubscribingArrive() async {
        let events = AudioSessionManager().events

        NotificationCenter.default.post(
            name: AVAudioSession.routeChangeNotification,
            object: AVAudioSession.sharedInstance(),
            userInfo: [AVAudioSessionRouteChangeReasonKey: AVAudioSession.RouteChangeReason.newDeviceAvailable.rawValue]
        )

        var iterator = events.makeAsyncIterator()
        guard case let .routeChanged(_, reason) = await iterator.next() else {
            Issue.record("Expected a route change")
            return
        }
        #expect(reason == .newDeviceAvailable)
    }

    /// iOS lists microphones only for a category that records, so the answer would always be no without it.
    /// The simulator has no Bluetooth, so the answer here is no.
    @Test func lookingForTheGlassesSetsACategoryThatListsThem() async throws {
        let session = AVAudioSession.sharedInstance()
        try session.setCategory(.playback)

        let isAvailable = await AudioSessionManager().isBluetoothInputAvailable()

        #expect(!isAvailable)
        #expect(session.category == .playAndRecord)
        #expect(session.categoryOptions.contains([.allowBluetoothHFP, .mixWithOthers]))
    }

    /// The audio check may hold the session without mixing. Looking for the glasses must not change that.
    @Test func lookingForTheGlassesKeepsACategoryThatListsThem() async throws {
        let session = AVAudioSession.sharedInstance()
        try session.setCategory(.playAndRecord, mode: .default, options: [.allowBluetoothHFP])

        _ = await AudioSessionManager().isBluetoothInputAvailable()

        #expect(session.categoryOptions == [.allowBluetoothHFP])
    }

    @available(iOS 26, *)
    @Test func aNewMicrophoneRightAfterSubscribingArrives() async {
        let events = AudioSessionManager().events

        NotificationCenter.default.post(
            name: AVAudioSession.availableInputsChangeNotification,
            object: AVAudioSession.sharedInstance()
        )

        var iterator = events.makeAsyncIterator()
        #expect(await iterator.next() == .inputsChanged)
    }
}
