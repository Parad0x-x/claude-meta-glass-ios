import CMGCore
import SwiftUI
import UIKit

/// The Home screen.
///
/// Milestone 0 shows the app name and the turn state.
/// Milestone 2 adds the audio route line and the audio test.
/// Milestone 3 adds the gateway line, the talk button, the live transcript, the answer
/// and the time values of the last answer. The audio check stays below them.
/// Milestone 4 adds the line of armed mode.
struct HomeView: View {
    let composition: AppComposition

    @Environment(\.scenePhase) private var scenePhase
    @State private var gatewayStatus = GatewayStatus.checking
    /// Counts the reasons to check the gateway again. `.task(id:)` runs the check when it changes.
    @State private var gatewayCheckCount = 0
    @State private var showsSettings = false

    private var audio: AudioCheck {
        composition.audioCheck
    }

    private var coordinator: TurnCoordinator {
        composition.coordinator
    }

    var body: some View {
        ScrollView {
            VStack(spacing: 20) {
                header
                gatewayLine
                armedLine
                TalkSection(coordinator: coordinator, audio: audio, wakePhrase: composition.wakePhrase, voice: composition.voice,
                            ownership: composition.ownership)
                audioCheck
            }
            .padding()
        }
        .task(id: gatewayCheckCount) {
            await checkGateway()
        }
        // The screen stays on while a turn runs, so the text of the answer can be read, and may lock again in idle (ADR 0031).
        .onChange(of: coordinator.isBusy, initial: true) { _, isBusy in
            UIApplication.shared.isIdleTimerDisabled = isBusy
        }
        // Armed mode can start only while the app is on the screen (ADR 0035).
        .onChange(of: scenePhase, initial: true) { _, phase in
            guard phase == .active else {
                return
            }
            Task { await composition.followArmedSetting() }
            Task { await composition.camera.refresh() }
            // Notifications may have been allowed or refused in the iOS Settings meanwhile.
            Task { await composition.owner.refresh() }
            Task { await composition.health.refresh() }
        }
        // The audio check has given the audio back, so armed mode can have it.
        .onChange(of: composition.ownership.owner) { _, owner in
            guard owner == nil, composition.voice.armedState == .stopped(.audioInUse) else {
                return
            }
            Task { await composition.followArmedSetting() }
        }
        .sheet(isPresented: $showsSettings, onDismiss: {
            gatewayCheckCount += 1
            composition.camera.cancelTest()
        }) {
            SettingsView(settings: composition.settings, tokens: composition.tokens, voice: composition.voice, watch: composition.watch,
                         health: composition.health, owner: composition.owner, news: composition.news)
                .environment(composition.camera)
                .environment(composition.ownership)
        }
    }

    private var header: some View {
        VStack(spacing: 12) {
            Image(systemName: "eyeglasses")
                .font(.system(size: 56))
                .accessibilityHidden(true)
            Text("Claude Meta Glass")
                .font(.title.bold())
            Text("State: \(coordinator.state.rawValue)")
                .font(.body.monospaced())
                .foregroundStyle(.secondary)
        }
        .frame(maxWidth: .infinity)
        .overlay(alignment: .topTrailing) {
            Button {
                showsSettings = true
            } label: {
                Image(systemName: "gearshape")
                    .font(.title2)
            }
            .accessibilityLabel("Settings")
        }
    }

    private var gatewayLine: some View {
        Label {
            Text("Gateway: \(gatewayStatus.label)")
                .font(.headline)
        } icon: {
            Image(systemName: gatewayStatus.icon)
                .foregroundStyle(gatewayStatus.color)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    private var armedLine: some View {
        let voice = composition.voice
        return Label {
            VStack(alignment: .leading, spacing: 2) {
                Text(voice.armedState.label(since: voice.armedSince))
                    .font(.headline)
                if let advice = voice.armedState.advice(otherHeadset: voice.otherHeadset) {
                    Text(advice)
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
            }
        } icon: {
            Image(systemName: voice.armedState.icon)
                .foregroundStyle(voice.armedState.color)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    private var audioCheck: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text("Audio check")
                .font(.title3.bold())
            if composition.ownership.owner == .voice {
                Text(coordinator.isBusy ? "A voice turn uses the microphone." : "Turn off armed mode in Settings to use the audio check.")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
            AudioCheckSection(audio: audio, glasses: composition.settings.glassesRule)
                // The audio check and voice cannot share the audio (ADR 0033).
                .disabled(composition.ownership.owner == .voice || composition.ownership.owner == .cameraCheck)
        }
    }

    /// Asks the gateway if it is up. Runs when the screen appears and after Settings closes.
    private func checkGateway() async {
        // `checkHealth()` also returns false for a missing setup, so "not set up" is told apart here.
        guard gatewayConfiguration(settings: composition.settings, tokens: composition.tokens) != nil else {
            gatewayStatus = .notSetUp
            return
        }
        gatewayStatus = .checking
        let isReachable = await composition.gateway.checkHealth()
        // A newer check has replaced this one, and the request was cancelled. Its false answer is not true.
        guard !Task.isCancelled else {
            return
        }
        gatewayStatus = isReachable ? .reachable : .notReachable
    }
}

/// What the gateway line says.
private enum GatewayStatus {
    case checking
    case reachable
    case notReachable
    /// No token, or no address that can work.
    case notSetUp

    var label: String {
        switch self {
        case .checking: "checking…"
        case .reachable: "reachable"
        case .notReachable: "not reachable"
        case .notSetUp: "not set up"
        }
    }

    var icon: String {
        switch self {
        case .checking: "ellipsis.circle"
        case .reachable: "checkmark.circle.fill"
        case .notReachable: "xmark.circle.fill"
        case .notSetUp: "exclamationmark.triangle.fill"
        }
    }

    var color: Color {
        switch self {
        case .checking: .secondary
        case .reachable: .green
        case .notReachable: .red
        case .notSetUp: .orange
        }
    }
}

private extension ArmedState {
    func label(since start: Date?) -> String {
        switch self {
        case .off: "Armed mode: off"
        case .starting: "Armed mode: starting…"
        case .armed: "Armed since \(start?.formatted(date: .omitted, time: .shortened) ?? "now")"
        case .paused: "Armed mode: paused by a call or another app"
        case .stopped(.noGlasses): "Armed mode: waiting for glasses"
        case .stopped: "Armed mode stopped"
        }
    }

    /// What the user can do, or nil. `otherHeadset` is the headset that is connected while armed mode waits for the glasses.
    func advice(otherHeadset: String?) -> String? {
        switch self {
        case .off, .starting, .armed: nil
        case .paused: "It comes back when the call or the other audio ends. If not, leave the app and open it again."
        case .stopped(.microphoneDenied): "The microphone is not allowed. Allow it in the Settings app."
        case .stopped(.audioInUse): "The audio check uses the audio. Turn it off."
        case .stopped(.noGlasses):
            if let otherHeadset {
                "Waiting for your glasses. \(otherHeadset) is connected. If these are your glasses, choose them in Settings."
            } else {
                "The microphone is off. It listens again when your glasses connect. If the phone was locked, run the shortcut \"Listen\" or open the app once."
            }
        case let .stopped(.refused(error)): "Leave the app and open it again to restart it. iOS said: \(error)"
        }
    }

    var icon: String {
        switch self {
        case .off: "mic.slash"
        case .starting: "ellipsis.circle"
        case .armed: "mic.circle.fill"
        case .paused: "pause.circle.fill"
        case .stopped(.noGlasses): "eyeglasses"
        case .stopped: "exclamationmark.triangle.fill"
        }
    }

    var color: Color {
        switch self {
        case .off, .starting, .stopped(.noGlasses): .secondary
        case .armed: .green
        case .paused, .stopped: .orange
        }
    }
}

#Preview {
    HomeView(composition: AppComposition())
}
