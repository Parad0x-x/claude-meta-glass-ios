# 0061. Arm without opening the app

- Date: 2026-12-25
- Status: Accepted
- Adds to [0035](0035-armed-mode-keeps-the-engine-running.md) and [0044](0044-listen-only-while-the-glasses-are-connected.md)

## Context

The owner had to open the app before "Hey Aternis" worked: after the glasses were folded with the phone locked, after a restart of the phone, and after iOS ended the app. iOS lets an app start to record only while it is on the screen, and a suspended app hears nothing.

There is one exception for an app like this. An [`AudioRecordingIntent`](https://developer.apple.com/documentation/appintents/audiorecordingintent) may start a recording from the background: "If you don't start a Live Activity, the audio recording stops." A [`LiveActivityIntent`](https://developer.apple.com/documentation/appintents/liveactivityintent) runs in the process of the app and may start that activity from the background. A Live Activity needs a widget extension.

Developers say more ([OpenBot](https://github.com/openbot-hub/openbot/pull/20629), [notes for iOS 26 to 27.2](https://github.com/expo/exact/issues/710)): one intent can be both. The activity must start within about 3 seconds. The session must mix with other audio, and ours does. Without `alwaysAllowed`, iOS asks for Face ID.

The Shortcuts app can run an action when a chosen Bluetooth device connects, without asking and while the phone is locked. No source says if iOS lets such a run use the microphone.

## Decision

We will add `StartArmedIntent`, "Listen for Hey Aternis", for iOS 26 and later.

1. It turns armed mode on, as the switch in Settings does. It starts no question.
2. It starts the Live Activity "Listening" first, and then the recording.
3. iOS lists the microphone of the glasses a moment after Bluetooth connects, so it looks for them up to 8 times, once a second. In all it takes less than 20 seconds. During a call it only waits, and during a turn armed mode follows at the end of the turn.
4. When iOS refuses in the background, it brings the app to the screen, and the app arms there as always. A locked phone then asks to unlock.
5. The activity ends when armed mode stops, for example because the glasses were folded. The next run of the intent starts a new one. Armed mode that was started with the app on the screen has no activity until the intent runs.
6. The app renews the activity every 4 minutes. After 10 minutes without that it says "Not listening. Open the app.", because an app that iOS ended cannot take its own text back.
7. The user sets up the automation. An app cannot do that.

## Consequences

- With the automation the user puts the glasses on and talks. Without it, one press of the Action Button does the same.
- The app has a second target, `ClaudeMetaGlassWidget`, and a second App ID. A free Apple account may make 10 App IDs in 7 days.
- **VERIFY** on the phone: does the automation get the microphone while the phone is locked, also after iOS ended the app, and each time the glasses are unfolded?
- **VERIFY:** iOS ends a Live Activity after 8 hours. Does the recording go on then?
- The tests cover the wait for the glasses and the refusals, with fakes. The intent, the activity and the widget have no tests: Linux cannot build them, and the simulator has no Bluetooth.
- We did not choose these alternatives:
  - Make "Talk" (`StartListeningIntent`) do this too. It starts a question, and an automation must not do that each time the glasses connect.
  - "Hey Meta, open Aternis" through the voice invocations of Meta's toolkit. It is experimental, and Meta does not say what a locked phone does.
  - Core Bluetooth can wake an app when a device comes near, but iOS still refuses the microphone.
  - PushToTalk needs a paid account, and CallKit is only for calls.
  - Keep the app awake with silence while the glasses are away. See ADR 0044: it costs battery, and iOS may still refuse the microphone.
