import AVFAudio
import CMGCore

// Conversions from Apple's audio session types to the CMGCore types.

extension AudioPortKind {
    init(_ port: AVAudioSession.Port) {
        switch port {
        case .bluetoothHFP: self = .bluetoothHFP
        case .bluetoothA2DP: self = .bluetoothA2DP
        case .bluetoothLE: self = .bluetoothLE
        case .builtInMic: self = .builtInMicrophone
        case .builtInReceiver: self = .builtInReceiver
        case .builtInSpeaker: self = .builtInSpeaker
        case .headsetMic: self = .wiredHeadsetMicrophone
        case .headphones: self = .headphones
        case .carAudio: self = .carAudio
        case .usbAudio: self = .usbAudio
        case .airPlay: self = .airPlay
        default: self = .other(port.rawValue)
        }
    }
}

extension AudioPort {
    init(_ description: AVAudioSessionPortDescription) {
        self.init(id: description.uid, name: description.portName, kind: AudioPortKind(description.portType))
    }
}

extension AudioRoute {
    init(_ description: AVAudioSessionRouteDescription) {
        self.init(
            inputs: description.inputs.map(AudioPort.init),
            outputs: description.outputs.map(AudioPort.init)
        )
    }
}

extension AudioRouteChangeReason {
    /// Reads the reason from the `userInfo` of `AVAudioSession.routeChangeNotification`.
    init(userInfo: [AnyHashable: Any]?) {
        guard
            let rawValue = userInfo?[AVAudioSessionRouteChangeReasonKey] as? UInt,
            let reason = AVAudioSession.RouteChangeReason(rawValue: rawValue)
        else {
            self = .unknown
            return
        }
        switch reason {
        case .newDeviceAvailable: self = .newDeviceAvailable
        case .oldDeviceUnavailable: self = .oldDeviceUnavailable
        case .categoryChange: self = .categoryChange
        case .override: self = .override
        case .wakeFromSleep: self = .wakeFromSleep
        case .noSuitableRouteForCategory: self = .noSuitableRouteForCategory
        case .routeConfigurationChange: self = .routeConfigurationChange
        case .unknown: self = .unknown
        @unknown default: self = .unknown
        }
    }
}

extension AudioSessionEvent {
    /// Reads `AVAudioSession.interruptionNotification`. Returns nil when the type is missing or unknown.
    static func interruption(userInfo: [AnyHashable: Any]?) -> AudioSessionEvent? {
        guard
            let rawType = userInfo?[AVAudioSessionInterruptionTypeKey] as? UInt,
            let type = AVAudioSession.InterruptionType(rawValue: rawType)
        else {
            return nil
        }
        switch type {
        case .began:
            return .interruptionBegan
        case .ended:
            let rawOptions = userInfo?[AVAudioSessionInterruptionOptionKey] as? UInt ?? 0
            let options = AVAudioSession.InterruptionOptions(rawValue: rawOptions)
            return .interruptionEnded(shouldResume: options.contains(.shouldResume))
        @unknown default:
            return nil
        }
    }
}

extension AudioSharing {
    /// `.allowBluetoothHFP` is the current name. Before the iOS 26 SDK it was `.allowBluetooth`.
    var appleOptions: AVAudioSession.CategoryOptions {
        switch self {
        case .mixed: [.allowBluetoothHFP, .mixWithOthers]
        case .exclusive: [.allowBluetoothHFP]
        }
    }
}

extension AudioSessionMode {
    var appleMode: AVAudioSession.Mode {
        switch self {
        case .standard: .default
        case .voiceChat: .voiceChat
        }
    }
}
