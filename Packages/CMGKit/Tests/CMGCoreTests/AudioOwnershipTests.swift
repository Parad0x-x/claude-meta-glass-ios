import CMGCore
import Testing

/// Tests of the rule that one part of the app uses the audio at a time (ADR 0033).
@MainActor
struct AudioOwnershipTests {
    @Test func cameraCheckExcludesBothAudioUsersInBothDirections() {
        for other in [AudioOwnership.Owner.voice, .audioCheck] {
            let ownership = AudioOwnership()
            #expect(ownership.claim(other))
            #expect(!ownership.claim(.cameraCheck))
            ownership.release(other)
            #expect(ownership.claim(.cameraCheck))
            #expect(!ownership.claim(other))
            ownership.release(.cameraCheck)
            #expect(ownership.claim(other))
        }
    }

    @Test func theSecondOwnerIsRefusedUntilTheFirstReleases() {
        let ownership = AudioOwnership()
        #expect(ownership.owner == nil)

        #expect(ownership.claim(.audioCheck))
        // The same owner may claim again.
        #expect(ownership.claim(.audioCheck))
        #expect(!ownership.claim(.voice))

        // Voice does not hold the audio, so its release changes nothing.
        ownership.release(.voice)
        #expect(ownership.owner == .audioCheck)

        ownership.release(.audioCheck)
        #expect(ownership.owner == nil)
        #expect(ownership.claim(.voice))
        #expect(ownership.owner == .voice)
    }
}
