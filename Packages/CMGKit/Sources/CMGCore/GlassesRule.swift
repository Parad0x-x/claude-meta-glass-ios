/// Tells the glasses from other Bluetooth headsets, such as AirPods. Armed mode listens only through the glasses (ADR 0050).
public struct GlassesRule: Sendable, Equatable {
    /// The ID of the headset that the user chose in Settings. Nil: the glasses are known by their name.
    private let chosenID: String?

    public init(chosenID: String? = nil) {
        self.chosenID = chosenID
    }

    /// True when the port is the microphone of the glasses. A choice of the user replaces the rule of the names.
    public func matches(_ port: AudioPort) -> Bool {
        guard port.kind == .bluetoothHFP else {
            return false
        }
        if let chosenID {
            return port.id == chosenID
        }
        // For example "Ray-Ban | Meta 0A1B" and "RB Meta 00XY". "Meta" counts only as a word, so "Metallica" does not.
        let name = port.name.lowercased()
        return name.filter(\.isLetter).contains("rayban") || name.split { !$0.isLetter }.contains("meta")
    }
}
