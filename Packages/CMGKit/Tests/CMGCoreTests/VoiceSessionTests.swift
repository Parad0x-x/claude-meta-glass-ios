@testable import CMGCore
import Testing

/// Tests of `VoiceSession` in on-demand mode: the session is active only while a turn runs.
/// `ArmedModeTests` has the tests of armed mode.
// The time limit turns a test that waits forever into a failure.
@Suite(.timeLimit(.minutes(1)))
@MainActor
struct VoiceSessionTests {
    private let log = CallLog()
    private let session: FakeAudioSession
    private let ownership = AudioOwnership()
    private let clock = TestClock()
    private let voice: VoiceSession

    init() {
        session = FakeAudioSession(log: log, routeAfterActivation: .none)
        voice = makeVoiceSession(log: log, session: session, ownership: ownership, clock: clock)
    }

    /// Lets `count` waits between two attempts pass.
    private func passRetryWaits(_ count: Int) async {
        for _ in 0..<count {
            await waitUntil { clock.sleeperCount == 1 }
            clock.advance(by: .milliseconds(500))
            await waitUntil { clock.sleeperCount == 0 }
        }
    }

    @Test func onDemandActivatesForTheTurnAndReleasesAfterIt() async throws {
        #expect(voice.claimForTurn())
        #expect(ownership.owner == .voice)

        try await voice.beginTurn()
        await voice.endTurn(interrupted: false)

        // The engine stops before the session is released (ADR 0014).
        #expect(log.entries == ["activate(default, mixed)", "engine.stop", "deactivate"])
        #expect(ownership.owner == nil)
    }

    @Test func afterAnInterruptionTheSessionIsNotDeactivated() async throws {
        #expect(voice.claimForTurn())
        try await voice.beginTurn()

        await voice.endTurn(interrupted: true)

        // iOS has already deactivated the session.
        #expect(log.entries == ["activate(default, mixed)", "engine.stop"])
        #expect(ownership.owner == nil)
    }

    /// Siri starts the App Intent just before it gives the audio back (ADR 0039).
    @Test func aRefusedActivationIsTriedAgain() async throws {
        session.activationError = FakeAudioError(message: "no")
        #expect(voice.claimForTurn())
        let beginning = Task { try await voice.beginTurn() }
        await passRetryWaits(1)
        await waitUntil { clock.sleeperCount == 1 }

        session.activationError = nil
        clock.advance(by: .milliseconds(500))

        try await beginning.value
        #expect(log.entries == ["activate(default, mixed)", "activate(default, mixed)", "activate(default, mixed)"])
        #expect(ownership.owner == .voice)
    }

    @Test func anActivationThatStaysRefusedThrowsAfterTenAttemptsAndReleasesTheAudio() async {
        session.activationError = FakeAudioError(message: "no")
        #expect(voice.claimForTurn())
        let beginning = Task { try await voice.beginTurn() }

        await passRetryWaits(9)

        await #expect(throws: FakeAudioError(message: "no")) {
            try await beginning.value
        }
        #expect(log.entries == Array(repeating: "activate(default, mixed)", count: 10))
        #expect(clock.sleeperCount == 0)
        #expect(ownership.owner == nil)
    }

    @Test func aTurnThatNeverBeganReleasesTheAudio() {
        #expect(voice.claimForTurn())

        voice.cancelTurn()

        #expect(log.entries.isEmpty)
        #expect(ownership.owner == nil)
    }

    @Test func theClaimIsRefusedWhileTheAudioCheckUsesTheAudio() {
        ownership.claim(.audioCheck)

        #expect(!voice.claimForTurn())
        #expect(ownership.owner == .audioCheck)
    }
}
