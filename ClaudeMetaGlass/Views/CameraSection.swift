import CMGCore
import CMGGlasses
import SwiftUI

struct CameraSection: View {
    @Environment(MetaGlassesCamera.self) private var camera
    @Environment(AudioOwnership.self) private var ownership
    @State private var picture: MetaGlassesCamera.Picture?
    @State private var failure: String?
    @State private var test: Task<Void, Never>?
    @State private var requesting = false

    var body: some View {
        @Bindable var camera = camera
        Section("Glasses camera") {
            Toggle("Use the glasses camera", isOn: $camera.enabled)
            if camera.enabled {
                if camera.isReady {
                    Text("Ready")
                    Button("Take a test picture", action: takePicture)
                        .disabled(ownership.owner != nil || test != nil)
                    if test != nil {
                        ProgressView("Taking a picture…")
                    } else if ownership.owner != nil {
                        Text("Finish the voice turn or audio check and turn off armed mode to test.")
                    }
                } else {
                    Text(camera.isRegistered ? "Camera access is not allowed." : "This app is not registered.")
                    Button(camera.isRegistered ? "Allow camera in Meta AI" : "Register in Meta AI") {
                        requesting = true
                        failure = nil
                        Task {
                            await camera.nextStep()
                            requesting = false
                        }
                    }
                    .disabled(requesting)
                }
                if camera.isRegistered && !camera.hasDevice {
                    Text("Put on the glasses and check the Bluetooth connection.")
                }
                if let failure { Text(failure) }
                if let detail = camera.detail {
                    Text(detail).font(.caption).foregroundStyle(.secondary)
                }
                if let picture {
                    Image(decorative: picture.image, scale: 1)
                        .resizable().scaledToFit()
                        .accessibilityLabel("First picture from your glasses")
                    Text("\(Double(picture.bytes) / 1000, specifier: "%.1f") KB")
                    Text("First picture in \(picture.first / .seconds(1), specifier: "%.2f") s, total \(picture.total / .seconds(1), specifier: "%.2f") s")
                }
            }
        }
        .onChange(of: camera.enabled) { _, enabled in
            if !enabled { clear() }
        }
        .onDisappear { clear() }
    }

    private func clear() {
        test?.cancel()
        picture = nil
        failure = nil
    }

    private func takePicture() {
        guard test == nil else { return }
        clear()
        test = Task {
            defer { test = nil }
            do {
                let result = try await camera.testPicture(ownership: ownership)
                if !Task.isCancelled { picture = result }
            } catch is CancellationError {
                return
            } catch {
                failure = switch error as? CameraFailure {
                case .permissionDenied: "Allow the glasses camera in Meta AI."
                case .notConnected: "Reconnect your glasses and try again."
                case .notWorn: "Put on your glasses and try again."
                case .folded: "Unfold your glasses and try again."
                case .hot: "Let the glasses cool down."
                case .batteryLow: "Charge the glasses and try again."
                case .timeout: "The glasses did not respond in time."
                default: "Could not take a picture. Try again."
                }
            }
        }
    }
}
