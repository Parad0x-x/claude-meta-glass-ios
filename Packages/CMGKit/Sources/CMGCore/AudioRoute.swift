/// The kind of an audio input or output, such as the glasses over Bluetooth HFP.
///
/// `CMGAudio` maps Apple's port types to these values. `CMGCore` cannot import
/// Apple's audio frameworks, so it keeps its own copy of the kinds it needs.
public enum AudioPortKind: Sendable, Hashable {
    /// Bluetooth Hands-Free Profile: a headset with microphone and speaker, as in a phone call.
    /// The glasses use this when the app records.
    case bluetoothHFP
    /// Bluetooth A2DP: output only, high quality, as for music.
    case bluetoothA2DP
    /// Bluetooth Low Energy audio.
    case bluetoothLE
    case builtInMicrophone
    /// The small speaker at the top of the iPhone, used for calls.
    case builtInReceiver
    case builtInSpeaker
    /// A microphone on a wired headset.
    case wiredHeadsetMicrophone
    case headphones
    case carAudio
    case usbAudio
    case airPlay
    /// A port type this app does not know. The value is Apple's raw port type.
    case other(String)

    /// A short name for the Home screen.
    public var label: String {
        switch self {
        case .bluetoothHFP: "Bluetooth HFP"
        case .bluetoothA2DP: "Bluetooth A2DP"
        case .bluetoothLE: "Bluetooth LE"
        case .builtInMicrophone: "iPhone microphone"
        case .builtInReceiver: "iPhone earpiece"
        case .builtInSpeaker: "iPhone speaker"
        case .wiredHeadsetMicrophone: "wired headset microphone"
        case .headphones: "headphones"
        case .carAudio: "car audio"
        case .usbAudio: "USB audio"
        case .airPlay: "AirPlay"
        case let .other(rawType): rawType
        }
    }
}

/// One audio input or output of the current route.
public struct AudioPort: Sendable, Hashable, Identifiable {
    /// Apple's unique ID of the port.
    public let id: String
    /// The name the device reports, for example the name of the glasses.
    public let name: String
    public let kind: AudioPortKind

    public init(id: String, name: String, kind: AudioPortKind) {
        self.id = id
        self.name = name
        self.kind = kind
    }

    /// The name and the kind, for example "Ray-Ban Meta (Bluetooth HFP)".
    public var summary: String {
        "\(name) (\(kind.label))"
    }
}

/// The inputs and outputs that iOS uses for this app's audio at the moment.
public struct AudioRoute: Sendable, Hashable {
    public let inputs: [AudioPort]
    public let outputs: [AudioPort]

    /// A route with no input and no output.
    public static let none = AudioRoute(inputs: [], outputs: [])

    public init(inputs: [AudioPort], outputs: [AudioPort]) {
        self.inputs = inputs
        self.outputs = outputs
    }

    /// True when the microphone is a Bluetooth HFP device: the glasses or another headset.
    public var hasBluetoothHFPInput: Bool {
        inputs.contains { $0.kind == .bluetoothHFP }
    }

    /// True when the app hears the glasses microphone. See "Audio session" in docs/PLAN.md.
    public func usesGlasses(_ glasses: GlassesRule) -> Bool {
        inputs.contains(where: glasses.matches)
    }

    /// The Bluetooth HFP microphones that iOS lists or uses now, each one once.
    public func headsets(among available: [AudioPort]) -> [AudioPort] {
        let unlisted = inputs.filter { input in !available.contains { $0.id == input.id } }
        return (available + unlisted).filter { $0.kind == .bluetoothHFP }
    }

    /// The inputs for the Home screen, or "none".
    public var inputSummary: String {
        Self.summary(of: inputs)
    }

    /// The outputs for the Home screen, or "none".
    public var outputSummary: String {
        Self.summary(of: outputs)
    }

    /// The input to prefer when several inputs exist: the glasses, or else the first Bluetooth HFP port.
    /// Returns nil when no HFP port is available. Then iOS keeps its own choice.
    public static func preferredInput(among available: [AudioPort], glasses: GlassesRule) -> AudioPort? {
        available.first(where: glasses.matches) ?? available.first { $0.kind == .bluetoothHFP }
    }

    /// The input to ask iOS for, or nil when nothing has to change: the route has the glasses, or it has another headset
    /// and the glasses are away, or there is no HFP microphone.
    ///
    /// - Parameter askedFor: The ID of the input that iOS still remembers from the last request. It is not asked for
    ///   again, because every request can cause a route change, and a route change leads here.
    public func inputToAskFor(among available: [AudioPort], askedFor: String?, glasses: GlassesRule) -> AudioPort? {
        guard
            !usesGlasses(glasses),
            let input = Self.preferredInput(among: available, glasses: glasses),
            glasses.matches(input) || !hasBluetoothHFPInput,
            input.id != askedFor
        else {
            return nil
        }
        return input
    }

    private static func summary(of ports: [AudioPort]) -> String {
        ports.isEmpty ? "none" : ports.map(\.summary).joined(separator: ", ")
    }
}
