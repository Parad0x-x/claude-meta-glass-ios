import CMGCore
import SwiftUI

/// The Milestone 2 part of the Home screen: the audio route line and the audio test.
/// See "Milestone 2: Audio path proof" in docs/PLAN.md.
struct AudioCheckSection: View {
    let audio: AudioCheck
    /// Tells the glasses from another headset (ADR 0050).
    let glasses: GlassesRule

    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            routeStatus
            Divider()
            testControls
        }
        .padding()
        .background(.fill.tertiary, in: RoundedRectangle(cornerRadius: 12))
    }

    private var routeStatus: some View {
        let usesGlasses = audio.route.usesGlasses(glasses)
        return VStack(alignment: .leading, spacing: 6) {
            Label {
                Text(usesGlasses ? "Glasses microphone in use" : "The glasses are not the microphone")
                    .font(.headline)
            } icon: {
                Image(systemName: usesGlasses ? "checkmark.circle.fill" : "exclamationmark.triangle.fill")
                    .foregroundStyle(usesGlasses ? .green : .orange)
            }
            Text("Input: \(audio.route.inputSummary)")
            Text("Output: \(audio.route.outputSummary)")
            Text("Session: \(audio.isSessionActive ? "held active" : "active only during the test")")
            if let change = audio.lastRouteChange {
                Text("Last route change: \(change.label)")
            }
        }
        .font(.callout.monospaced())
    }

    private var testControls: some View {
        VStack(alignment: .leading, spacing: 12) {
            Picker("Audio mode", selection: modeBinding) {
                ForEach(AudioSessionMode.allCases, id: \.self) { mode in
                    Text(mode.rawValue).tag(mode)
                }
            }
            .pickerStyle(.segmented)

            Toggle("Keep the audio session active", isOn: sessionBinding)

            Button {
                Task { await audio.runLoopbackTest() }
            } label: {
                Label("Record 5 seconds and play back", systemImage: "waveform")
                    .frame(maxWidth: .infinity)
            }
            .buttonStyle(.borderedProminent)

            Text(audio.phase.label)
                .font(.callout)
                .foregroundStyle(audio.phase.isFailure ? .red : .secondary)
        }
        .disabled(audio.isBusy)
    }

    private var modeBinding: Binding<AudioSessionMode> {
        Binding(
            get: { audio.mode },
            set: { mode in Task { await audio.setMode(mode) } }
        )
    }

    private var sessionBinding: Binding<Bool> {
        Binding(
            get: { audio.isSessionActive },
            set: { active in Task { await audio.setSessionActive(active) } }
        )
    }
}

private extension AudioRouteChangeReason {
    var label: String {
        switch self {
        case .unknown: "unknown"
        case .newDeviceAvailable: "a device was connected"
        case .oldDeviceUnavailable: "the device in use went away"
        case .categoryChange: "the audio category changed"
        case .override: "the route was overridden"
        case .wakeFromSleep: "the phone woke from sleep"
        case .noSuitableRouteForCategory: "no route fits the category"
        case .routeConfigurationChange: "the route configuration changed"
        }
    }
}

private extension AudioCheckPhase {
    var label: String {
        switch self {
        case .idle: "Put the glasses on, then start the test."
        case .starting: "Starting the audio session…"
        case .recording: "Recording. Speak now."
        case .playingBack: "Playing back. Listen in the glasses."
        case .finished: "Done. Did you hear your own voice in the glasses?"
        case let .failed(failure): failure.label
        }
    }

    var isFailure: Bool {
        if case .failed = self {
            return true
        }
        return false
    }
}

private extension AudioCheckFailure {
    var label: String {
        switch self {
        case .microphoneDenied: "The microphone is not allowed. Allow it in Settings, Privacy and Security, Microphone."
        case let .sessionFailed(error): "iOS refused the audio session: \(error)"
        case .routeLost: "Stopped: the audio device went away, for example the glasses were folded."
        case .interrupted: "Stopped: a call or another app took the audio."
        case let .audioFailed(error): "Recording or playback failed: \(error)"
        case let .releaseFailed(error): "iOS did not release the audio session, so it is still active: \(error)"
        }
    }
}
