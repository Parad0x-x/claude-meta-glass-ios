import CMGCore
import CMGSpeech
import SwiftUI

/// The Milestone 3 part of the Home screen: the talk button, the live transcript, the answer,
/// the failure sentence and the time values of the last answer.
/// See "Screens" and "Milestone 3: Voice loop" in docs/PLAN.md.
struct TalkSection: View {
    let coordinator: TurnCoordinator
    /// The audio check. The talk button is off while it uses the microphone or holds the audio session,
    /// because the two cannot share them (ADR 0028).
    let audio: AudioCheck
    /// Shown so a missed "Hey Aternis" can be explained on a real phone.
    let wakePhrase: WakePhraseListener
    /// Tells if armed mode waits for the glasses. The wake phrase listener is off then (ADR 0044).
    let voice: VoiceSession
    /// The camera test in Settings also keeps the audio for itself.
    let ownership: AudioOwnership

    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            talkButton
            if let hint = audioCheckHint {
                Text(hint)
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
            if let trigger = coordinator.lastTrigger {
                Text("Last trigger: \(trigger.label)")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
            Text("Hey Aternis: \(voice.armedState == .stopped(.noGlasses) ? "waiting for glasses" : wakePhrase.status)")
                .font(.caption)
                .foregroundStyle(.secondary)
            // The name and the type of the device, so it is clear if the glasses or the phone listen.
            Text("Mic: \(audio.route.inputSummary)")
                .font(.caption)
                .foregroundStyle(.secondary)
            if !wakePhrase.lastHeard.isEmpty {
                Text("Wake heard: \(wakePhrase.lastHeard)")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
            if !coordinator.heardOverAnswer.isEmpty {
                Text("Heard over the answer: \(coordinator.heardOverAnswer)")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
            if let error = coordinator.lastTranscriberError {
                Text("Last speech error: \(error)")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
            textBlock("You said", coordinator.transcript, placeholder: "Your words appear here.")
            textBlock("Answer", coordinator.answer, placeholder: "The answer appears here.")
            if let failure = coordinator.failure {
                Label(failure.spokenSentence, systemImage: "exclamationmark.triangle.fill")
                    .font(.callout)
                    .foregroundStyle(.red)
            }
            Divider()
            timeValues
        }
        .padding()
        .background(.fill.tertiary, in: RoundedRectangle(cornerRadius: 12))
    }

    private var talkButton: some View {
        Button {
            coordinator.trigger()
        } label: {
            Label(
                coordinator.isSendingRecording && coordinator.state == .thinking ? "Stop sending" : coordinator.state.talkLabel,
                systemImage: coordinator.isSendingRecording && coordinator.state == .thinking ? "stop.fill" : coordinator.state.talkIcon
            )
                .font(.title2.bold())
                .frame(maxWidth: .infinity, minHeight: 56)
        }
        .buttonStyle(.borderedProminent)
        .controlSize(.large)
        // While the app thinks, the press does nothing (ADR 0032), so the button says so. It can stop a recording that is sent (ADR 0057).
        .disabled(coordinator.state.ignoresTalkButton && !coordinator.isSendingRecording || isAudioCheckInUse)
    }

    /// True while a test runs or the session changes (`audio.isBusy`), while the user holds the session,
    /// and during the camera test.
    /// A turn would end by releasing that session, and the audio check would still show it as held.
    private var isAudioCheckInUse: Bool {
        audio.isBusy || audio.isSessionActive || ownership.owner == .cameraCheck
    }

    /// Tells why the audio check keeps the talk button off, or nil.
    private var audioCheckHint: String? {
        if audio.isBusy {
            return "The audio check is running. Wait until it has finished."
        }
        if audio.isSessionActive {
            return "Turn off \"Keep the audio session active\" to talk."
        }
        if ownership.owner == .cameraCheck {
            return "The camera test is running. Wait until it has finished."
        }
        return nil
    }

    private func textBlock(_ title: String, _ text: String, placeholder: String) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            Text(title)
                .font(.caption.bold())
                .foregroundStyle(.secondary)
            Text(text.isEmpty ? placeholder : text)
                .foregroundStyle(text.isEmpty ? .secondary : .primary)
                .frame(maxWidth: .infinity, alignment: .leading)
        }
    }

    /// The times of the last answer that was spoken. They stay while a follow-up question runs (ADR 0030).
    private var timeValues: some View {
        let timings = coordinator.lastAnswerTimings
        return VStack(alignment: .leading, spacing: 8) {
            Text("Time of the last answer")
                .font(.headline)
            timeRow("Speech", timings?.endOfSpeech)
            timeRow("End of speech → first text", timings?.speechToFirstText)
            timeRow("First text → first sound", timings?.firstTextToFirstSound)
            // The end of speech is stamped after the silence wait, so the row leaves that wait out. Its target is the sum of
            // the two targets of the plan for the rows above: 1.0 s and 0.8 s (ADR 0030, ADR 0051).
            timeRow("End of speech → first sound", timings?.speechToFirstSound, note: "target under 1.8 s")
        }
    }

    private func timeRow(_ title: String, _ value: Duration?, note: String? = nil) -> some View {
        VStack(alignment: .leading, spacing: 2) {
            LabeledContent(title) {
                Text(Self.seconds(value))
                    .monospacedDigit()
            }
            if let note {
                Text(note)
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
        }
    }

    /// The time in seconds with two decimals, or a dash when it is not known yet.
    /// `String(format:)` always writes a decimal point, so the screen reads the same in every language.
    private static func seconds(_ duration: Duration?) -> String {
        guard let duration else {
            return "–"
        }
        return String(format: "%.2f s", duration / .seconds(1))
    }
}

private extension TriggerRecord {
    /// What started the last trigger, and what came of it when it did nothing.
    var label: String {
        let source = switch kind {
        case .button: "the button"
        case .appIntent: "the App Intent (Action Button, Shortcut or Siri)"
        case .mediaButton: "a media button (tap on the glasses)"
        case .wakePhrase: "the phrase \"Hey Aternis\""
        case .speech: "your voice over the answer"
        case .playCommand: "the command \"play\" of a headset"
        case .pauseCommand: "the command \"pause\" of a headset"
        }
        return switch result {
        case .accepted: source
        case .ignoredWhileThinking: "\(source), ignored while thinking"
        case .audioInUse: "\(source), refused because of the audio check"
        case .ignoredCommand: "\(source), ignored because it may not come from you"
        }
    }
}

private extension TurnState {
    /// The text of the talk button. It tells what a press does now.
    var talkLabel: String {
        switch self {
        case .idle: "Talk"
        case .listening: "Stop"
        case .thinking: "Thinking…"
        case .capturing: "Stop recording"
        case .speaking: "Interrupt"
        }
    }

    var talkIcon: String {
        switch self {
        case .idle: "mic.fill"
        case .listening, .capturing: "stop.fill"
        case .thinking: "ellipsis"
        case .speaking: "hand.raised.fill"
        }
    }

    /// True in the states where the coordinator ignores the trigger.
    var ignoresTalkButton: Bool {
        self == .thinking
    }
}
