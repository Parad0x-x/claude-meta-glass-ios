import AVFAudio
@testable import CMGAudio
import CMGCore
import Testing

struct AudioMappingTests {
    @Test(arguments: [
        (AVAudioSession.Port.bluetoothHFP, AudioPortKind.bluetoothHFP),
        (.bluetoothA2DP, .bluetoothA2DP),
        (.bluetoothLE, .bluetoothLE),
        (.builtInMic, .builtInMicrophone),
        (.builtInReceiver, .builtInReceiver),
        (.builtInSpeaker, .builtInSpeaker),
        (.headsetMic, .wiredHeadsetMicrophone),
        (.headphones, .headphones),
        (.carAudio, .carAudio),
        (.usbAudio, .usbAudio),
        (.airPlay, .airPlay),
    ])
    func portTypeMapsToKind(port: AVAudioSession.Port, kind: AudioPortKind) {
        #expect(AudioPortKind(port) == kind)
    }

    @Test func unknownPortTypeKeepsTheRawValue() {
        #expect(AudioPortKind(AVAudioSession.Port(rawValue: "SomethingNew")) == .other("SomethingNew"))
    }

    @Test(arguments: [
        (AVAudioSession.RouteChangeReason.newDeviceAvailable, AudioRouteChangeReason.newDeviceAvailable),
        (.oldDeviceUnavailable, .oldDeviceUnavailable),
        (.categoryChange, .categoryChange),
        (.override, .override),
        (.wakeFromSleep, .wakeFromSleep),
        (.noSuitableRouteForCategory, .noSuitableRouteForCategory),
        (.routeConfigurationChange, .routeConfigurationChange),
        (.unknown, .unknown),
    ])
    func routeChangeReasonMaps(apple: AVAudioSession.RouteChangeReason, reason: AudioRouteChangeReason) {
        let userInfo: [AnyHashable: Any] = [AVAudioSessionRouteChangeReasonKey: apple.rawValue]
        #expect(AudioRouteChangeReason(userInfo: userInfo) == reason)
    }

    @Test func missingRouteChangeReasonIsUnknown() {
        #expect(AudioRouteChangeReason(userInfo: nil) == .unknown)
        #expect(AudioRouteChangeReason(userInfo: [AVAudioSessionRouteChangeReasonKey: UInt(999)]) == .unknown)
    }

    @Test func interruptionBeganMaps() {
        let userInfo: [AnyHashable: Any] = [
            AVAudioSessionInterruptionTypeKey: AVAudioSession.InterruptionType.began.rawValue,
        ]
        #expect(AudioSessionEvent.interruption(userInfo: userInfo) == .interruptionBegan)
    }

    @Test func interruptionEndedWithResumeHintMaps() {
        let userInfo: [AnyHashable: Any] = [
            AVAudioSessionInterruptionTypeKey: AVAudioSession.InterruptionType.ended.rawValue,
            AVAudioSessionInterruptionOptionKey: AVAudioSession.InterruptionOptions.shouldResume.rawValue,
        ]
        #expect(AudioSessionEvent.interruption(userInfo: userInfo) == .interruptionEnded(shouldResume: true))
    }

    @Test func interruptionEndedWithoutOptionsDoesNotResume() {
        let userInfo: [AnyHashable: Any] = [
            AVAudioSessionInterruptionTypeKey: AVAudioSession.InterruptionType.ended.rawValue,
        ]
        #expect(AudioSessionEvent.interruption(userInfo: userInfo) == .interruptionEnded(shouldResume: false))
    }

    @Test func interruptionWithoutTypeIsIgnored() {
        #expect(AudioSessionEvent.interruption(userInfo: nil) == nil)
        #expect(AudioSessionEvent.interruption(userInfo: [AVAudioSessionInterruptionTypeKey: UInt(99)]) == nil)
    }

    /// Both use the glasses microphone. Without `mixWithOthers`, iOS pauses the other apps (ADR 0043).
    @Test func sharingMapsToApplesOptions() {
        #expect(AudioSharing.mixed.appleOptions == [.allowBluetoothHFP, .mixWithOthers])
        #expect(AudioSharing.exclusive.appleOptions == [.allowBluetoothHFP])
    }

    @Test func sessionModesMapToApplesModes() {
        #expect(AudioSessionMode.standard.appleMode == .default)
        #expect(AudioSessionMode.voiceChat.appleMode == .voiceChat)
    }
}
