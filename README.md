# Claude Meta Glass: iOS app

A personal iPhone app that lets you talk through Ray-Ban Meta glasses. Fix11 adds an optional glasses camera for a compatible gateway.

The app listens through the glasses microphone and turns your speech into text on the phone. It sends the text to the gateway, with up to 4 seconds of your voice so that the gateway can tell who speaks ([ADR 0063](docs/adr/0063-send-the-voice-of-a-question.md)) and the time zone of the phone, so that times are right where you are ([ADR 0067](docs/adr/0067-send-the-time-zone.md)), and speaks the answer in the glasses speakers. When the glasses were folded or taken off, the next question says so, and the gateway can check again who wears them. Without folding, the app notices it only while **Use the glasses camera** is on in Settings and Meta AI knows the app ([ADR 0065](docs/adr/0065-notice-glasses-that-are-taken-off.md)). With a gateway that supports it, the app also speaks first: in armed mode it hears that there is news, waits until nobody talks, plays a soft tone and tells it ([ADR 0066](docs/adr/0066-let-aternis-speak-first.md)). Over the same connection the gateway sends uncommon words, such as the names of your projects, and the app teaches them to the speech recogniser on the phone ([ADR 0069](docs/adr/0069-learn-uncommon-words-for-questions.md)). The gateway is a small Go server that holds the Claude API key and the conversation history. It lives in a second repository: [claude-meta-glass-gateway](https://github.com/EmadMokhtar/claude-meta-glass-gateway).

This is a personal build, installed from Xcode. It is not for the App Store.

## Status

Milestone 0 is done: the Xcode project definition, the app target, the `CMGKit` package with empty modules, and one unit test.

Milestone 2 (audio path proof) is done. The hardware check passed on 4 December 2026 with Ray-Ban Meta Wayfarer glasses (see "Hardware results"). The Home screen shows the current audio route and has a test that records 5 seconds and plays them back.

Milestone 3 (voice loop): the code is done and has unit tests. You press Talk, ask a question, and the app speaks the answer in the glasses. Then it listens for a follow-up question. The Settings screen holds the gateway address, the gateway token (in the Keychain) and the language. The owner ran the hardware check and reported on 19 December 2026 that the results are good (see "Hardware results"). The answer times are not measured yet: they are the first steps of the Milestone 4 check.

Milestone 4 (hands-free trigger and background) has unit tests. An App Intent starts a question from the Action Button, a Shortcut or Siri. A tap on the glasses may do the same. With armed mode enabled in Settings, this works while the phone is locked. Armed mode listens only through the Meta glasses ([ADR 0050](docs/adr/0050-only-the-meta-glasses-arm-the-app.md)). The Milestone 4 hardware check is open.

Fix11 uses Meta Wearables DAT 1.2.0. Camera access is off by default. See the [Fix11 hardware check](#fix11-hardware-check) for registration, a local preview and testing with a compatible gateway.

The full plan is in [`docs/PLAN.md`](docs/PLAN.md).
Every decision, including each difference from the plan, is an ADR (architecture decision record) in [`docs/adr/`](docs/adr/README.md).
The mapping from the plan's names to the names in the code is in [`docs/decisions.md`](docs/decisions.md).

## Requirements

| Item | Needed for | Details |
| --- | --- | --- |
| Mac with Xcode 26.4 or later (Swift 6.3 or later) | All iOS work | These versions match Meta's toolkit documentation and sample apps. |
| XcodeGen | Creating the Xcode project | `brew install xcodegen` |
| iPhone with iOS 17.2 or later | Running the app | The minimum version of Meta's toolkit. |
| Apple account, free | Voice (Milestones 2 to 4) | Xcode can install the app on your own phone. The app stops working after 7 days and must be installed again. |
| Verified Meta developer account and linked test account | Optional glasses camera | Fix11 uses Bluetooth Classic with a free Apple account. See [ADR 0054](docs/adr/0054-opt-in-bluetooth-camera.md). |
| Apple Watch with watchOS 10 or later, and the watchOS platform in Xcode (Settings, Components) | Optional heart rate. Xcode needs the platform for every build. | See [ADR 0064](docs/adr/0064-measure-the-heart-rate-when-asked.md). |
| Steps, sleep, rings and the like in the Health app | Optional questions about them | The app reads them after you allow it in Settings, and keeps the last two weeks on the phone. See [ADR 0072](docs/adr/0072-read-health-while-it-is-open.md). |
| Ray-Ban Meta glasses, paired in the Meta AI app | Everything | Update the glasses firmware and the Meta AI app first. |

## Build and install

```bash
brew install xcodegen
```

```bash
cp Config/Secrets.example.xcconfig Config/Secrets.xcconfig
```

Edit `Config/Secrets.xcconfig`. Set `CMG_DEVELOPMENT_TEAM` to your Apple team ID and `CMG_BUNDLE_ID` to a bundle ID that is unique to you. Git ignores this file.

```bash
make open
```

`make open` creates `ClaudeMetaGlass.xcodeproj` from `project.yml` and opens it. Without `make`, run `xcodegen generate` and then `open ClaudeMetaGlass.xcodeproj`.

Then, in Xcode:

1. Connect the iPhone with a cable. Choose it as the run destination.
2. Under Signing and Capabilities, check that your team is selected.
3. Press Run.

The first time, the iPhone needs two settings:

- **Developer Mode of iOS.** Settings, Privacy and Security, Developer Mode. iOS asks for a restart. This is a different switch from Meta's Developer Mode in the Meta AI app.
- **Trust the developer.** With a free account: Settings, General, VPN and Device Management, then trust your Apple account.

## Build and test from the command line

```bash
make build
```

```bash
make test
```

`make build` builds the app for the iOS Simulator without signing. `make test` runs the unit tests on the first available iPhone simulator. To choose another simulator, set `DESTINATION`:

```bash
make test DESTINATION='platform=iOS Simulator,name=iPhone 17'
```

`make test-kit` runs the `CMGKit` tests from the package alone. `make help` lists all targets.

Without a Mac, `scripts/test-on-linux.sh` runs 618 of the 795 tests on Linux. These cover `CMGCore` and the SSE parser and need no Apple framework. It needs Swift 6.3 and `rsync`.

## Set up Claude Code for Meta's toolkit

Meta ships a Claude Code plugin with the toolkit. It gives Claude Code skills, a search over Meta's documentation, and a mock device server. The mock device server needs Python 3.8 or later.

This repository's `.claude/settings.json` already registers the plugin's marketplace. Claude Code registers it when you trust this folder. Then install the plugin once:

```bash
claude plugin install mwdat-ios@mwdat-ios-marketplace --scope project
```

Without the project settings, use the two commands from the plan:

```bash
claude plugin marketplace add meta/meta-wearables-dat-ios
```

```bash
claude plugin install mwdat-ios@mwdat-ios-marketplace
```

## Connect the app to the gateway

This works from Milestone 3. Start the gateway first: in the gateway repository, run `just run`. Its README explains the one-time set-up.

1. On the Mac, run `ipconfig getifaddr en0`. It prints the Mac's address on the Wi-Fi network. If it prints nothing, the Wi-Fi interface may have another name, for example `en1`.
2. On the iPhone, open the app. Tap the gear button at the top right of the Home screen. The Settings screen opens.
3. Under "Gateway address", enter `http://<that address>:8080`. The app adds `http://` when you leave it out.
4. Under "Gateway token", enter the token of the gateway. It is the gateway's `GATEWAY_TOKEN` setting. The gateway README shows how to print it.
5. Tap "Save token". The app keeps the token in the Keychain (the iOS store for secrets) and never shows it again. The text under the field changes to "A token is saved".
6. Under "Language", check the language that you speak. It starts as the language of the phone with its region, for example `en-US` ([ADR 0029](docs/adr/0029-default-speech-language.md)).
7. "PC voice" plays the answer with the voice that the gateway sends. The iPhone voice speaks when the gateway sends no sound. With a gateway that never sends sound, turn it off: the answer then starts sooner ([ADR 0046](docs/adr/0046-play-the-voice-of-the-gateway.md)).
8. "Wait after you stop talking" is how long the app waits after your last word before it answers: 2.2 seconds, or a value from 1.0 to 4.0. When your words sound unfinished, it waits 1.8 seconds longer ([ADR 0051](docs/adr/0051-wait-for-the-rest-of-the-question.md)).
9. "Let Aternis speak first" is on from the start and works only in armed mode. With it, the app tells you news of the gateway by itself, when nobody has talked for 4 seconds. A gateway without news changes nothing ([ADR 0066](docs/adr/0066-let-aternis-speak-first.md)).
10. Tap "Done". The Home screen checks the gateway and shows one of these lines:

| Line on the Home screen | What it means | What to do |
| --- | --- | --- |
| Gateway: reachable (green) | The gateway answered `GET /healthz` with status 200. The check sends no token, so it does not prove that the token is right. | Nothing. |
| Gateway: not reachable (red) | No answer within 5 seconds, or another status. | Check that `just run` is running, the address, and that the phone and the Mac are on the same Wi-Fi network. Check "Local Network" for the app in iOS Settings, Privacy and Security. |
| Gateway: not set up (orange) | No token is saved, or the address cannot work. | Open Settings and fill in both fields. |
| Gateway: checking… | The check is running. | Wait. |

The app checks the gateway when the Home screen opens and every time Settings closes.

The first time, iOS asks to allow "Local Network". Allow it, or the app cannot reach the gateway ([ADR 0025](docs/adr/0025-local-network-key-in-milestone-3.md)). The first time you press Talk, iOS asks for the microphone and for speech recognition.

The phone needs a route to the gateway. Fix11 keeps the phone on its normal network. The private Tailscale address should also work over mobile data, pending a hardware check.

## Layout

```text
claude-meta-glass-ios/
├── project.yml              XcodeGen input; the .xcodeproj is generated, not committed
├── ClaudeMetaGlass/         the app target (SwiftUI)
│   ├── ClaudeMetaGlassApp.swift   the entry point, and AppComposition, which builds the real parts
│   ├── Info.plist
│   ├── ClaudeMetaGlass.entitlements
│   ├── Assets.xcassets
│   ├── Intents/             StartListeningIntent (trigger T2) and its Siri phrases
│   └── Views/               HomeView, TalkSection (talk button, transcript, answer, times),
│                            SettingsView (address, token, language, wait, PC voice, glasses, armed mode, news, Health), AudioCheckSection; later DebugView
├── ClaudeMetaGlassWatch/    the watch app: measures the heart rate when the phone asks
├── Packages/CMGKit/         local Swift package, no user interface, unit-tested
│   ├── Package.swift
│   ├── Sources/
│   │   ├── CMGCore/         turn coordinator (state machine), voice session (on demand or armed), sentence chunker,
│   │   │                    news without a question, values of Health, settings, protocols, models
│   │   ├── CMGAudio/        audio session, audio engine, route monitor, cue sounds
│   │   ├── CMGSpeech/       transcriber, speakers (the sound of the gateway, and the system voice), languages
│   │   ├── CMGGateway/      gateway client, SSE parser, Keychain token store
│   │   ├── CMGTriggers/     one type per trigger source: the media button (a tap on the glasses)
│   │   └── CMGGlasses/      the only module that imports Meta's toolkit
│   └── Tests/               CMGCoreTests, CMGAudioTests, CMGGatewayTests, CMGSpeechTests, CMGTriggersTests
├── Config/                  Debug.xcconfig, Release.xcconfig, Secrets.example.xcconfig
├── scripts/                 simulator-id.sh, test-on-linux.sh
├── docs/                    PLAN.md, adr/ (decisions), decisions.md (name mapping),
│                            superpowers/plans/ (implementation plans)
├── Makefile
├── CLAUDE.md
└── README.md
```

## Milestone 2 hardware check

The iOS Simulator has no Bluetooth, so this check needs the iPhone and the glasses. Before you start, pair the glasses with the iPhone in the Meta AI app and update their firmware.

1. Install the app on the iPhone (see "Build and install"). Put the glasses on and open the app.
   - Expected: the Home screen shows "The glasses are not the microphone" and "Input: none". This is correct: the audio session is not active yet.
2. Turn on "Keep the audio session active".
   - Expected: a green check and "Glasses microphone in use". Input and Output show the name of the glasses with "(Bluetooth HFP)". Music that was playing pauses or drops to call quality.
3. With the switch still on, fold the glasses.
   - Expected, within a few seconds: the orange warning comes back. Input changes to the iPhone microphone, Output to the iPhone earpiece. "Last route change: the device in use went away".
4. Unfold the glasses and put them on.
   - Expected: "Last route change: a device was connected". Write down whether the Bluetooth HFP route comes back by itself, or only after you turn the switch off and on.
5. Turn the switch off. Choose `default`. Press "Record 5 seconds and play back". The first time, iOS asks for the microphone: allow it.
   - Expected in the glasses: a rising beep, then "Recording. Speak now." on screen. Speak for 5 seconds. A short high beep. Then you hear your own voice in the glasses. Then a falling beep, and "Done." on screen.
6. Choose `voiceChat` and repeat step 5.
   - Write down which mode sounded clearer: `default` or `voiceChat`. The real recognition test comes in Milestone 3.
7. Start the test again and fold the glasses while it records.
   - Expected: "Stopped: the audio device went away, for example the glasses were folded."

Milestone 2 is done when steps 2, 3 and 5 pass. They passed on 4 December 2026.

## Milestone 3 hardware check

The iOS Simulator has no Bluetooth audio, so this check needs the iPhone and the glasses. Before you start:

- Pair the glasses with the iPhone in the Meta AI app. Put them on.
- Start the gateway on the Mac: run `just run` in the gateway repository. The phone and the Mac must be on the same Wi-Fi network.
- Install the app on the iPhone from Xcode (see "Build and install"). Do not use an unsigned simulator build: it cannot use the Keychain, and saving the token fails with error -34018.
- Connect the app to the gateway (see "Connect the app to the gateway"). The Home screen must show "Gateway: reachable".
- Set Auto-Lock to 5 minutes or Never (Settings, Display & Brightness, Auto-Lock). Do not lock the phone during a turn; locked-phone use is Milestone 4. The app keeps the screen on while a turn runs, and lets it lock again when the turn ends ([ADR 0031](docs/adr/0031-keep-the-screen-awake-during-a-turn.md)).

Write each result in "Hardware results". The cues sound like this: the start sound is two rising notes, the confirm sound is one short high note, and the end sound is two falling notes.

### A. Settings and the Keychain

1. Open Settings with the gear button.
   - Expected: "A token is saved" shows under the token field. Language shows the language of the phone with its region, for example "English (United States) (en-US)", with no warning under it.
2. Tap "Done". Close the app: open the app switcher and swipe the app away.
3. Open the app again.
   - Expected: "Gateway: reachable" shows, and you typed nothing. The app read the token from the Keychain.
4. Open Settings.
   - Expected: "A token is saved".
5. Tap "Delete token".
   - Expected: "No token saved" shows, and the "Delete token" button goes away.
6. Tap "Done".
   - Expected: "Gateway: not set up" (orange).
7. Open Settings. Enter the token, tap "Save token", and tap "Done".
   - Expected: "A token is saved" shows, and after "Done" the Home screen shows "Gateway: reachable".

Keychain items stay on the phone when you delete the app. If you delete the app and install it again, Settings can still show "A token is saved". This is normal. Tap "Delete token" to remove it.

### B. The voice loop

8. Put the glasses on. On the Home screen, press "Talk". The first time, iOS asks for the microphone and then for speech recognition. Allow both.
   - Expected: you hear the start sound in the glasses. The button says "Stop" and the state line says "State: listening".
9. Ask a question in one go, for example "Why is the sky blue?"
   - Expected: your words appear under "You said" while you speak. About two seconds after you stop, you hear the confirm sound, and the state changes to "thinking".
   - Write down if the text under "You said" matches your words. This is the recognition test with the glasses microphone.
   - Write down if the first question after Talk is lost or cut off (the input can move to the glasses a moment after the session starts).
10. Wait for the answer.
    - Expected: you hear the answer in the glasses, one sentence after another. The text fills in under "Answer". The state is "speaking" and the button says "Interrupt".
11. Press nothing. When the answer is finished, wait for the start sound. Then say, within 6 seconds: "Say that again in one short sentence."
    - Expected: the start sound comes by itself, right after the last sentence. The state changes from "speaking" to "listening". The old text under "You said" and "Answer" goes away. The new answer repeats the first one in one sentence, because the gateway keeps the conversation.
    - If the state stays on "speaking" after the last sentence, write it down. It means that the speaker did not report the end of a sentence.
12. When the answer is finished, wait for the start sound. Ask: "Explain how a bicycle works in six sentences." While the voice speaks, press "Interrupt".
    - Expected: the voice stops at once, in the middle of a sentence. You hear the start sound, and the state changes to "listening".
13. Ask a short new question, for example "What is two plus two?"
    - Expected: you hear the answer. Its first sentence plays right after the interruption, and the old answer does not continue.
14. When the answer is finished, wait for the start sound. Say nothing for 6 seconds.
    - Expected: after about 6 seconds you hear the end sound. No sentence is spoken and no red text shows. The state goes back to "idle", and the button says "Talk".
15. Press "Talk", ask a short question, and wait until the answer has been spoken.
16. Look at "Time of the last answer" under the answer.
    - Expected: four rows with seconds, for example `1.84 s`:
      - "Speech": from the press of "Talk" to the moment the app treated your question as final. For a follow-up question it counts from the end of the last answer. It includes the start sound.
      - "End of speech → first text": the wait for the gateway. It includes the confirm sound, which plays before the question is sent. Plan target: under 1.0 s.
      - "First text → first sound": the time until the voice starts. Plan target: under 0.8 s.
      - "End of speech → first sound": target under 1.8 s, the sum of the two rows above. The screen says so under the row.
    - When you stop speaking, the app waits 2.2 s, or the value in Settings, before it treats the question as final. The rows count from after that wait. So the delay that you feel is about 2.2 s longer than the last row, and more after an unfinished sentence ([ADR 0030](docs/adr/0030-times-on-screen.md), [ADR 0051](docs/adr/0051-wait-for-the-rest-of-the-question.md)).
    - The values stay on the screen after the turn ends. The next spoken answer replaces them. An answer that fails, that has no sentence, or that you stop before you hear it, leaves the values of the last spoken answer.
17. Do steps 15 and 16 two more times. Write down the four values of each of the three answers.

### C. Failures

18. Open Settings. Type `wrong` in the token field, tap "Save token", and tap "Done".
    - Expected: "A token is saved" (the new token replaced the old one). "Gateway: reachable" stays, because the health check sends no token.
19. Start music in another app. Press "Talk" and ask a question.
    - Expected: after the confirm sound you hear "The gateway token is wrong. Check it in Settings." The same sentence shows in red on the screen. The state goes back to "idle". The app does not listen again.
    - Check that music returns to normal quality after the error sentence. The music plays on at call quality (thin and muffled) while you ask, and pauses after the confirm sound. If it does not play again by itself after the turn, write that down and start it again.
20. Stop the music. Open Settings. Enter the right token, tap "Save token", and tap "Done".
21. Press "Talk" and ask a question.
    - Expected: you hear the answer again. The new token worked at once, with no restart of the app.
22. When the answer is finished, wait for the start sound. Press "Stop".
    - Expected: no sound. The state goes back to "idle", and the button says "Talk".
23. Stop the gateway: press Control-C in the terminal where `just run` runs. In the app, open Settings and tap "Done".
    - Expected: "Gateway: not reachable" (red).
24. Press "Talk" and ask a question. When the error sentence starts, press the button at once.
    - Expected: after the confirm sound the error sentence "I can't reach the gateway." starts, and the button says "Interrupt". Your press stops the sentence at once ([ADR 0032](docs/adr/0032-trigger-and-error-sentence-while-thinking.md)). The same sentence shows in red on the screen. The state goes back to "idle".
25. Start the gateway again with `just run`. In the app, open Settings and tap "Done".
    - Expected: "Gateway: reachable".
26. Turn off the network of the phone: in the Control Center, turn off Wi-Fi and mobile data. Leave Bluetooth on, so the glasses stay connected. Do not use Airplane mode: it turns Bluetooth off.
    - Expected: the Wi-Fi and mobile data buttons are off. Bluetooth stays on.
27. Press "Talk" and ask a question.
    - Expected: after the confirm sound you hear "I can't reach the gateway." The same sentence shows in red on the screen. The state goes back to "idle".
    - If iOS waits for the network instead of failing at once, the same sentence comes after a wait of up to about 20 seconds: the app gives up when no answer comes for 20 seconds ([ADR 0026](docs/adr/0026-gateway-stream-failure-rules.md)). Write down how long you waited.
    - If you hear "Something went wrong. Please try again." and no confirm sound, speech recognition for your language needs the network. Write it down. Step 24 still tests the gateway error.
28. Turn on Wi-Fi and mobile data again. Wait until the phone is back on the Wi-Fi network. In the app, open Settings and tap "Done".
    - Expected: "Gateway: reachable".

### D. Interruptions and the audio check

29. Press "Talk", ask "Explain how a bicycle works in six sentences.", and fold the glasses while the voice speaks.
    - Expected, within a few seconds: the voice stops. The state goes back to "idle". No sentence is spoken and no red text shows.
30. Unfold the glasses and put them on. Press "Talk" and ask a short question.
    - Expected: the start sound and the answer play in the glasses. If they play on the phone, write it down: the glasses did not come back as the route.
31. When the answer is finished, wait for the start sound. Ask "Explain how a bicycle works in six sentences." Call the iPhone from another phone while the voice speaks.
    - Expected: the voice stops when the call comes in, at the latest when you answer it. The state goes back to "idle". No red text shows. The call works as usual.
32. End the call. Press "Talk" and ask a short question.
    - Expected: the turn works as usual.
33. When the answer is finished, wait for the start sound. Press "Stop".
34. Scroll down to "Audio check". Turn on "Keep the audio session active".
    - Expected: the "Talk" button turns grey. A hint under it says: Turn off "Keep the audio session active" to talk.
35. Turn the switch off.
    - Expected: the "Talk" button is on again, and the hint is gone.
36. Press "Talk". Scroll down to "Audio check" while the app listens.
    - Expected: the controls of the audio check are grey until the turn ends. The audio check and a voice turn cannot share the microphone ([ADR 0028](docs/adr/0028-input-bus-ownership.md)). Press "Stop" to end the turn.

### E. Pauses in a question

The numbers are times after your last word. Look at "You said" after each step ([ADR 0051](docs/adr/0051-wait-for-the-rest-of-the-question.md)).

37. Press "Talk" and ask "What is two plus two?"
    - Expected: the confirm sound comes after about 2 seconds. "You said" shows the question once. Do the same with "Remind me at five thirty", with a
      bare "Twenty five thousand", and with a phone number that you say slowly.
38. Say "Tell me about", stop for 3 seconds, then say "the moon."
    - Expected: one question. "You said" shows all words, each only once.
39. Say "I like long walks in the city and", stop for 3 seconds, then say "I like short books in the evening."
    - Expected: one question with both halves. If the first half is gone, or stands there twice, write down the text.
40. Say "Tell me about the moon", then a long "ummm" of 2 seconds, then "and the sun."
    - Expected: one question. Do the same with a soft "ummm". Write down if the app stops you.
41. Speak for about 90 seconds, for example tell what you did today, with some pauses.
    - Expected: one question with everything you said. Write down which words are missing.
42. In a noisy place, or next to a television, ask a short question.
    - Expected: the confirm sound comes after 5 seconds at the latest, when the app writes no words of other people.
43. If the app still stops you, or feels slow, change "Wait after you stop talking" in Settings. Write down the value that feels right.

Milestone 3 is done when the steps for these points pass, and the time is written down:

- Ask a question and hear the answer in the glasses (steps 8 to 10).
- A follow-up question works without pressing again (step 11).
- "Interrupt" stops the voice at once (step 12).
- With the network off (and with the gateway stopped), you hear a short error sentence: "I can't reach the gateway." (steps 27 and 24), at once or after at most about 20 seconds.
- The time from end of speech to first sound is measured, with a target under 1.8 s (steps 15 to 17). The wait after your last word is not in it.

In the iOS Simulator, the audio engine can stop the app with an audio-service timeout when the audio service of the Mac is stuck. This happened on 4 December 2026, also with the Milestone 2 build, so it is not a bug of the app. Restarting the audio service (`sudo killall coreaudiod` stops it, and macOS starts it again) or restarting the Mac should fix it.

## Milestone 4 hardware check

This check answers three questions that no documentation answers: does the app stay awake on a locked phone, does a tap on the glasses arrive, and does armed mode come back after a call. Before you start:

- Do the same preparation as for the Milestone 3 check: the glasses, the gateway with `just run`, a signed build from Xcode, and "Gateway: reachable".
- Stop all music.
- Put the App Intent where you can reach it on a locked phone. On an iPhone 15 Pro or later: Settings, Action Button, Shortcut, then choose "Talk" of Claude Meta Glass. On an older iPhone, use Siri in the steps below, or make a Shortcut with the action "Talk to Claude" and start it with Back Tap (Settings, Accessibility, Touch, Back Tap). The steps say "the trigger" for what you chose.
- Have a second phone for section E.

Under the talk button, the Home screen shows "Last trigger" and where it came from. Write each result in "Hardware results".

### A. Answer times

1. With armed mode off, do steps 15 to 17 of the Milestone 3 check. Write down the four values of each of the three answers.

### B. The trigger with armed mode off

2. Unlock the phone and go to the iOS Home Screen, so the app is not on the screen. Use the trigger.
   - Expected: the app opens, you hear the start sound, and you can ask a question. "Last trigger" names the App Intent.
3. Ask a question that has a long answer, for example "Explain how a bicycle works in six sentences." While the voice speaks, use the trigger.
   - Expected: the voice stops at once, and you hear the start sound.
4. Ask a short question. When the answer is finished, say nothing until the end sound. Lock the phone with the side button. Use the trigger.
   - Expected: iOS asks you to unlock the phone. After that the app opens and listens. This is a rule of iOS ([ADR 0037](docs/adr/0037-app-intent-background-or-foreground.md)).
5. Press "Talk" and ask "Explain how a bicycle works in six sentences." Lock the phone with the side button while the voice speaks.
   - Expected: the voice goes on to the end, and you hear the start sound of the follow-up question.

### C. Triggers with armed mode on

6. Open Settings in the app and turn on "Armed mode". Tap "Done".
   - Expected: "Armed since" with the time, and the orange microphone dot of iOS. The line "Mic:" names the glasses with "(Bluetooth HFP)".
   - Keep the app on the screen. Fold the glasses and wait 5 seconds. Expected: "Hey Aternis: waiting for glasses", and the orange dot goes away. Unfold them and put them on, and do not touch the phone. Expected: "Mic:" names the glasses again within a few seconds, and "Hey Aternis:" says "listening". Say "Hey Aternis": you hear the start sound ([ADR 0044](docs/adr/0044-listen-only-while-the-glasses-are-connected.md)).
   - Fold the glasses and connect AirPods, or another Bluetooth headset. Expected: "Hey Aternis: waiting for glasses", the text of armed mode names the headset, the orange dot is off, and "Hey Aternis" starts nothing. Press "Talk" and ask a short question. Expected: it works through the headset ([ADR 0050](docs/adr/0050-only-the-meta-glasses-arm-the-app.md)).
   - Keep the AirPods in your ears. Unfold the glasses and put them on. Expected: "Mic:" names the glasses within about 5 seconds, and "Hey Aternis:" says "listening". Then put the AirPods away, wait for "listening", and connect them again. Expected: "Mic:" names the glasses again within about 5 seconds, or armed mode says "stopped". It never says "listening" while "Mic:" names the AirPods. Write down which of the two happened. Put the AirPods away.
   - Open Settings and look at the list "Glasses". Expected: it shows "Automatic (Meta glasses)" and the name of your glasses. Choose your glasses. Expected: "Hey Aternis:" says "listening" again. Fold and unfold them. Expected: "listening" comes back, so the choice still finds them.
   - Wait until "Hey Aternis:" says "listening (on device, name trained)". Say "Hey Aternis" 10 times, and let each turn end first. Write down how often you hear the start sound, and what "Wake heard:" says after each miss. Expected: "Wake heard:" shows "Aternis" most times. If it never does, iOS ignores the trained name ([ADR 0045](docs/adr/0045-teach-the-recogniser-the-name.md)). Then say "Hey attorney", "a turn" and "for eternity" once each, and write down which of them start a turn.
   - With "PC voice" on in Settings, say "Hey Aternis" and ask "What is your name?". Expected: the voice of the PC answers in the glasses, and the name in the answer starts nothing. Say nothing until the end sound. Expected: "Hey Aternis:" says "listening" again, and "Hey Aternis" starts the next question. Then ask for a long answer and press "Talk" in the middle of it. Expected: the voice stops at once and you hear the start sound ([ADR 0046](docs/adr/0046-play-the-voice-of-the-gateway.md), [ADR 0047](docs/adr/0047-replace-an-engine-that-stands-still.md)).
   - Ask "Explain how a bicycle works in six sentences." and say "Hey Aternis" in the middle of the answer. Expected: the voice stops about one second later, no start sound plays ([ADR 0052](docs/adr/0052-talk-over-the-answer.md)), and the app answers your next question. Do it 10 times, and write down how often it worked. Then listen to 5 long answers and say nothing. Expected: none of them stops by itself, and the first sentence has no gap ([ADR 0049](docs/adr/0049-interrupt-the-answer-with-the-wake-phrase.md)).
   - Take the glasses off without folding them and wait 10 seconds. Write down what "Hey Aternis:" says. The expected result is not known: Meta does not say if the microphone stays connected.
7. Lock the phone. Wait 10 minutes. Unlock it and look at the app.
   - Expected: "Armed since" still shows the time of step 6. A later time, or "Armed mode stopped", means that iOS ended the app or took the audio. Write it down and stop here: the fix is in [ADR 0035](docs/adr/0035-armed-mode-keeps-the-engine-running.md).
8. Lock the phone. Use the trigger, and ask a short question.
   - Expected: no request to unlock. You hear the start sound, then the answer, with the phone locked the whole time.
9. Lock the phone. Say "Hey Siri, talk to Claude Meta Glass". Wait for the start sound, then ask a short question.
   - Expected: the start sound comes within about 5 seconds, after Siri has finished. Write down how long it took.
10. Unlock the phone and open the app. Tap once on the touchpad of the glasses.
    - If you hear the start sound and "Last trigger" says "a media button (tap on the glasses)", the tap works.
    - If "Last trigger" names the command "play" or "pause" and says "ignored", the tap arrives, but the app does not use it yet. Glasses can send these two commands also with no tap ([ADR 0041](docs/adr/0041-only-a-sure-press-of-a-media-button-counts.md)). Write down which command it was.
    - If "Last trigger" does not change, the tap does not arrive. This is risk R1 of the plan. The milestone can pass in all three cases.
    - Then take the glasses off without folding them. Look at "Last trigger" after 5 seconds. Put them on again, and look once more after 5 seconds. Write down what it says each time. Expected: no start sound.
11. If the tap worked in step 10: lock the phone and tap once. Then ask for a long answer, and tap once while the voice speaks.
    - Expected: the first tap starts a question. The second tap stops the voice, and the app listens again.

### D. In the background

12. Lock the phone and wait 30 minutes. Use the trigger and ask a short question.
    - Expected: it works as in step 8.
13. With the phone locked, fold the glasses. Wait 10 seconds, unfold them and put them on. Use the trigger and ask a short question.
    - The expected result is not known. Without the glasses the app releases the microphone, and iOS then probably suspends it ([ADR 0044](docs/adr/0044-listen-only-while-the-glasses-are-connected.md)). If the trigger asks to unlock, open the app, wait for "Hey Aternis: listening", and try again. Write down if you had to open the app.

Now without opening the app ([ADR 0061](docs/adr/0061-arm-without-opening-the-app.md), iOS 26 or later). In the Shortcuts app: Automation, New Automation, Bluetooth, choose your glasses, "Is Connected", "Run Immediately". Next, choose the action "Listen for Hey Aternis" of Claude Meta Glass. If the automation has a switch "Allow Running When Locked", turn it on.

13a. Open the app once and close it. Fold the glasses and lock the phone. Wait one minute, unfold the glasses and put them on. Wait 15 seconds and say "Hey Aternis".
    - Expected: the Lock Screen shows "Listening for "Hey Aternis"", and you hear the start sound. If not, write down what the phone shows. Then unlock it, run the action "Listen for Hey Aternis" by hand in the Shortcuts app, and write down if that works.
13b. Fold the glasses.
    - Expected, within a few seconds: "Listening" goes away.
13c. Swipe the app away in the app switcher, lock the phone, and unfold the glasses.
    - Expected: the same as in step 13a. Do the same after a restart of the phone, when you have unlocked it once.
13d. Leave the glasses on for more than 8 hours, or as long as their battery allows.
    - The expected result is not known: iOS ends the Live Activity after 8 hours. Write down if "Hey Aternis" still works.

### E. Calls

14. With the phone locked, use the trigger and ask for a long answer. Call the iPhone from the second phone while the voice speaks. Answer the call, then end it.
    - Expected: the voice stops when the call comes in. The call works as usual. After the call, the old answer does not go on.
15. Do not touch the phone. Wait 10 seconds after the end of the call. Use the trigger and ask a short question.
    - Expected: it works with no request to unlock. If iOS asks to unlock, write it down, open the app, and write down what the line of armed mode says.
16. With armed mode on and no question running, let the second phone call again. Decline the call. Wait 10 seconds and use the trigger.
    - Expected: the same as in step 15.

### F. Music and battery

17. With armed mode on and the phone unlocked, start music in another app. Then open Claude Meta Glass and look at the line of armed mode.
    - Expected: the music goes on, at call quality (thin and muffled), and the line still says "Armed since" with the old time ([ADR 0043](docs/adr/0043-music-pauses-only-for-the-answer.md)).
    - Say "Hey Aternis" and ask a short question. Expected: the music plays on while you ask, and pauses before the answer. When the answer is finished, say nothing until the end sound. Expected: the music plays on, and "Hey Aternis:" says "listening" again.
18. Lock the phone while the music plays, and do the same again. Wait 10 seconds and ask one more question.
    - The expected result is not known, because iOS has stricter rules for a locked phone. Write down three things: does the music pause or does the answer play over it, does the music play on after the turn, and does the second question work. If it does not, open the app and write down what the line of armed mode says.
    - Tap once on the touchpad while the music plays. Write down if it starts a question or controls the music. Then stop the music.
19. Write down the battery level of the phone and of the glasses. Leave armed mode on for one hour with the phone locked and the glasses on. Write down both levels again.
20. Turn on armed mode, if it is not on. Open the Settings app of iOS, then Developer, and tap "Reset Media Services". This restarts the audio of the whole phone. Wait 10 seconds. Open the app and ask a short question with the trigger.
    - Expected: "Armed since" with a new time, then the start sound and the answer. If the Settings app has no such button, skip this step.
21. Turn armed mode off.
    - Expected: "Armed mode: off", and the orange dot goes away.

Milestone 4 is done when:

- at least one trigger starts a question while the phone is locked (step 8, 9 or 11),
- a phone call during a question does not break the app (steps 14 and 15),
- and the table below has a result for every Milestone 4 row.

## Fix11 hardware check

### Owner setup

1. Complete [Meta developer verification](https://wearables.developer.meta.com/docs/develop/verification/) and link the Meta AI account used on the phone as a test account. Confirm both in the Developer Center. Review the [Developer Terms](https://wearables.developer.meta.com/terms) and [Acceptable Use Policy](https://wearables.developer.meta.com/acceptable-use-policy) before using the toolkit.
2. Check iOS in Settings > General > About, the Meta AI app version in its app information, and the paired glasses firmware in Meta AI. Use at least iOS 17.2, Meta AI V302 and firmware V130. Update first if needed.
3. In the Meta AI app, open Settings > App Info and tap the App version number five times. Turn on Developer Mode. Confirm it stays on. Check again after firmware updates. Put the glasses on, leave the recording light unobstructed and point them at a printed label with no people in view.

### Registration and a local picture

1. On a fresh install, launch the app. Expect no Bluetooth prompt for the camera. In Settings, turn off armed mode and finish any audio check or turn. Under Glasses camera, turn on **Use the glasses camera**. Allow Bluetooth if asked. Expect a registration prompt for a new app.
2. Tap **Register in Meta AI**, approve and return. Expect the camera permission step. Tap **Allow camera in Meta AI**, choose Always and return. Expect **Ready**. If already registered or allowed, skip that step. If a step fails, Settings names the missing step and shows the error of Meta's toolkit under it. Record that text. "Meta AI ended the registration and gave no reason." usually means that Developer Mode is off.
3. Tap **Take a test picture**. Expect the camera light to come on briefly and go out. The first picture can take up to half a minute (ADR 0060). When **Update the glasses** appears, tap it, install the update in Meta AI and try again. Some owners of glasses with firmware 130 find no update there; Meta has [no answer yet](https://github.com/meta/meta-wearables-dat-ios/issues/415). The first picture should appear with the recording size in KB and seconds to the first picture and to completion. Record the values and whether you can read the label. Repeat without relaunching. No gateway is involved.
4. Tap again and immediately lock the phone. Wait until the light goes out, then unlock. Expect a new picture and timings. Record the exact error and toolkit text if it fails. With armed mode or the audio check active the test button should be disabled. Starting a voice turn during the test should also be refused.

### Voice with the Fix11 gateway

1. Confirm the gateway is reachable, turn on armed mode and say "Hey Aternis, what's this?" Expect a short spoken notice, a brief recording, then a description after the light turns off. Repeat with the phone locked. Try a label with small text. When the light stays on after the picture, the answer waits for it up to 10 seconds (ADR 0060): write down whether you heard all of it.
2. Say "Hey Aternis, clip this" while moving the label. Expect a notice, about ten seconds of recording, then a spoken result. Start another clip and press **Stop** on the phone during capture. Expect the light to go out, the turn to end and no partial clip to be sent. Ask a voice question to confirm audio recovered. Then tap the glasses once during a clip: expect the recording to go on, or a true sentence within 40 seconds. When a look ends without any sentence, write that down with the time.
3. Play music and repeat the picture and clip requests. Expect music to pause for the response and resume after the turn. Check the next wake phrase works.
4. With Tailscale connected and mobile data available, switch off Wi-Fi and repeat one picture request. Check that the private gateway still answers. Restore Wi-Fi. Record all results below.
5. Turn off **Use the glasses camera** and ask "what's this?" again. Expect the gateway to say that the switch is off (ADR 0059). Turn it on again and expect **Ready** within a few seconds.

## Apple Watch check

[ADR 0064](docs/adr/0064-measure-the-heart-rate-when-asked.md) says what is not certain yet. Stop at the first step that fails and write down its exact words.

### On the Mac

1. In Xcode, Settings, Components, install the watchOS platform. Expect `make build` and `make test` to pass. This is the first time that the watch app and `PhoneWatchLink` are compiled.
2. Connect the iPhone to Xcode, with the watch paired to it, unlocked and near. Open Window, Devices and Simulators (Device Hub in newer versions). Expect the watch under the iPhone. Trust the Mac on the watch when it asks.
3. On the watch: Settings, Privacy & Security, Developer Mode, on. The switch appears only after step 2. The watch restarts; confirm and enter its passcode.
4. In Xcode, look at Signing & Capabilities of `ClaudeMetaGlass`, `ClaudeMetaGlassWidget` and `ClaudeMetaGlassWatch`. Expect your team and no red text. If Xcode refuses HealthKit for a personal team, stop here and install nothing: the app on the phone stays as it is.
5. Install the app on the iPhone. If it does not appear on the watch by itself, open the Watch app on the iPhone, find it under Available Apps and tap Install. If that fails, choose the scheme of the watch app in Xcode and run it on the watch.

### The first reading

1. Wear the watch. Open the app on it once. Health asks on two pages, and everything is off at first: turn on **All Requested Data Below** on both. "Next" and "Done" alone allow nothing, and then the app says "Measuring…" and never shows a value. Expect "Measuring…" and then a value: it measures whenever it is opened.
2. On the iPhone, open the app, Settings, Apple Watch. Tap **Measure now** and allow Health. Expect "Ready" and a value within 30 seconds. Write down how many seconds it took. An error shows its code: write it down.
3. Tap again after two minutes, with the app on the watch closed. Expect a value again.
4. Take the watch off, wait two minutes and tap again. Expect "not_worn" after 30 seconds.

### With the gateway

1. Turn on armed mode, leave the app on the screen and ask "Hey Aternis, what's my heart rate?" Expect a short notice, then the value.
2. Wait two minutes, lock the phone and ask again. iOS does not let the phone start the watch app then ([ADR 0071](docs/adr/0071-measure-with-a-tap-on-the-watch.md)), so expect "Tap Measure on your watch" and a tap on the wrist. Tap **Measure** in the notification on the watch. Expect the watch app to open and measure, and the value in the glasses. Write down the seconds from the tap to the value.
   - Wait two minutes, ask again and do not tap. Expect a sentence that says what to do, and the notification gone.
   - Wait two minutes and open the app on the watch by hand. Expect "Measuring…" and a value. Ask within a minute and expect the answer at once.
3. Ask again within a minute. Expect a faster answer, because the phone still gets readings.
4. Ask, and press **Stop** on the phone during the wait. Expect the turn to end. Then ask something else.
5. Start an outdoor walk in Apple's Workout app and ask after a minute. Expect a value, and expect the walk to go on.
6. Look at the rings and at the list of workouts in Fitness before and after ten measurements. Expect no new workout. Write down what the rings did.

## Check the questions about Health

This needs a gateway that knows the kind `health` of `measure` ([ADR 0072](docs/adr/0072-read-health-while-it-is-open.md)). Stop at the first step that fails and write down what you saw.

1. Open Settings in the app, "Health", and tap **Read Health now**. Expect the sheet of Health. Tap **Turn On All**, then Allow.
   - Expected: "Found: steps, distance, ..." within a few seconds. "Not found" lists what Health does not have, or what you did not allow.
2. Compare: turn on armed mode, leave the app on the screen and ask "How many steps today?", "How did I sleep?" and "Did I close my rings?".
   - Expected: the same values as in the Health app and in Fitness, without "as of".
3. Lock the phone and ask for your steps after one minute, and again after 15 minutes of not touching it.
   - Expected: an answer both times. Write down which of them began with "As of ... minutes ago".
4. Unlock the phone, open another app, wait ten seconds, lock it and ask again.
   - Expected: a value of that moment. If it is still the old one, the app did not notice the unlock: write that down.
5. With the phone locked, ask "What's my phone's battery?". Expect the number that the phone shows.
6. In the Health app, tap your picture, Apps, this app, and turn off Steps. Open the app, wait five seconds and ask for your steps.
   - Expected: "I see no steps ..." with a hint about the permission, and not zero. Turn it on again.
7. Ask "How many steps today and what's my phone battery?" Expect both answers and no second request to read Health.
8. After midnight, ask for today and then yesterday. If the last reading was before midnight, expect no steps for today yet and a time for yesterday's reading.

## Check that the app knows uncommon words

This needs a gateway that sends `words` ([ADR 0069](docs/adr/0069-learn-uncommon-words-for-questions.md)). Turn on armed mode, with "Let Aternis speak first" on in Settings, and wait half a minute.

1. Ask "What does hamartia mean?", "What is a zeugma?" and "What is Kubernetes?", one right after the other.
   - Expected: the Home screen shows the words as written here, and the answer is about them.
2. Ask a question with the name of one of your projects, and one with "Aternis" in the middle.
   - Expected: both names are written right.
3. Ask five ordinary questions.
   - Expected: they are written as well as before, and the start sound comes as fast as before. Write down any uncommon word that you did not say.

## Check the question "Was that you?"

This needs a gateway that knows `confirm` ([ADR 0068](docs/adr/0068-ask-on-the-watch-if-it-is-the-owner.md)). Stop at the first step that fails and write down what you saw.

1. Open Settings in the app, "Is that you?", and tap **Try it**. Allow notifications. Leave the phone unlocked and expect a banner with "Was that you?" five seconds later. Hold it, tap **Yes, that's me** and expect "You said yes after ... seconds".
2. Wear and unlock the watch, tap **Try it** and lock the phone within five seconds. Expect a tap on the wrist. Tap Yes on the watch, unlock the phone and read the seconds. Do the same with No.
3. Tap **Try it** and do nothing. Expect "No answer in 20 seconds" 25 seconds later, and expect the notification to be gone on both.
4. With the gateway, phone locked: put the glasses on and ask very shortly and softly for something personal, for example "any new texts?". When Aternis is not sure, expect "Is that you, sir?" and the tap on the wrist. Tap Yes and expect the answer. Ask again and expect no question.
5. Fold the glasses, unfold them and do the same with No. Expect to be greeted as a guest. Say the code word and expect to be the owner again.
6. Turn on a Focus and repeat step 2. Write down if the notification still comes.
7. Leave the app open, tap **Try it** and wait until the banner has gone. Open Notification Center, tap Yes there and expect "You said yes after ... seconds".
8. With "Use the glasses camera" on, repeat step 4, but take the glasses off without folding them, wait 5 seconds and only then tap Yes. Expect the question for the code word, not the answer.

## Check that Aternis speaks first

This needs a gateway with `GET /v1/events` ([ADR 0066](docs/adr/0066-let-aternis-speak-first.md)) and a way to give it news at any time. Turn on armed mode and check that "Let Aternis speak first" is on in Settings. Stop at the first step that fails and write down what you heard and what the Home screen shows.

1. Leave the app on the screen, with the glasses on. Do not talk. Give the gateway a piece of news.
   - Expected: after about 4 seconds without a voice you hear the same low note twice, softly, and then the news. After it you hear the start sound and can answer without "Hey Aternis".
2. Say nothing until the end sound. Then keep talking to somebody, or read aloud, and give it a second piece of news.
   - Expected: nothing while you talk. The news comes about 4 seconds after your last word.
3. Lock the phone and wait 10 minutes. Give it another piece of news.
   - Expected: the same as in step 1. This is the real question of this check.
4. Give it news and say "Hey Aternis" just when the low notes start. Do it three times.
   - Expected: you hear the start sound and your question is answered. The news comes later. Write down if the voice of the news went on.
5. While the news is spoken, say "stop", and another time tap the glasses or press **Stop** on the phone.
   - Expected: the voice stops at once.
6. Fold the glasses and give the gateway news. Wait one minute, unfold them and put them on.
   - Expected: nothing while they are folded. The news comes after armed mode is back and nobody has talked for 4 seconds.
7. Play music and give it news.
   - Expected: the music pauses before the low notes and plays on after the turn. If nothing comes, the glasses microphone takes the music for a voice: write that down.
8. Leave the house, so that the phone changes from Wi-Fi to mobile data. Give it news.
   - Expected: the news comes within about two minutes.
9. Stop the gateway for two minutes and start it again.
   - Expected: no sound and no error on the Home screen. News comes again at most a minute after the start.
10. Turn off "Let Aternis speak first" and give it news.
    - Expected: nothing. Turn it on again: the news comes, when it is not too old.
11. Write down the battery level of the phone, wait one hour in armed mode with the phone locked, and write it down again. Do the same with the switch off.

## Hardware results

The plan marks some behaviour as **VERIFY**: it could not be confirmed from documentation. Each item is tested on the real iPhone and glasses. The result goes into this table.

Test hardware, as reported by the owner: Ray-Ban Meta Wayfarer, model RW4012, Gen 2, firmware 130.2.

The owner reported the Milestone 3 check as one result, "good", on 2026-12-19, and confirmed step 27 (network off) separately. The other Milestone 3 rows below say "Yes" from that one report. A value that was not reported is marked as missing.

| Item | Milestone | Result |
| --- | --- | --- |
| The glasses microphone appears as a Bluetooth HFP route when the session is active | 2 | Yes (2026-12-04). |
| Folding and unfolding the glasses changes the route on the Home screen | 2 | Yes (2026-12-04): the audio moves between the glasses and the iPhone. |
| The recording plays back in the glasses | 2 | Yes (2026-12-04), in `.default` mode. |
| Audio mode: which gives better recognition with the glasses microphone, `.default` or `.voiceChat` | 2 | `.default` (2026-12-04). Playback test, three runs each: `.default` played back fully 3 of 3 times. `.voiceChat` played back fully once, once with the first half cut off, and once with no sound. `.voiceChat` ran without voice processing in the audio engine, so it was not a full test. Re-test after the engine fix ([ADR 0017](docs/adr/0017-rebuild-engine-and-retry-once.md)), same day: `.default` 3 of 3, `.voiceChat` 2 of 3. Recognition quality itself is compared in Milestone 3. See [ADR 0016](docs/adr/0016-default-audio-mode.md). |
| Time from the end of speech to the first sound of the answer (target under 1.8 s, without the wait after your last word). Write the four time values of three answers here. | 3 | Not measured yet. |
| A follow-up question works without pressing Talk again (start sound, then speak within 6 s) | 3 | Yes (reported 2026-12-19). |
| "Interrupt" during the answer stops the voice at once, and the app listens again | 3 | Yes (reported 2026-12-19). |
| With the network off (Wi-Fi and mobile data off), the app says "I can't reach the gateway.", at once or after at most about 20 seconds. Write down how long the wait was. | 3 | Yes (2026-12-19): the app said the sentence at once, with no wait. |
| With the gateway stopped, the app says "I can't reach the gateway." | 3 | Yes (reported 2026-12-19). |
| A wrong token gives "The gateway token is wrong. Check it in Settings." | 3 | Yes (reported 2026-12-19). |
| The token stays in the Keychain after the app restarts, and "Delete token" removes it | 3 | Yes (reported 2026-12-19). |
| Folding the glasses during an answer stops the turn, with no sentence and no error text | 3 | Yes (reported 2026-12-19). |
| A phone call during a turn stops the turn, with no sentence and no error text | 3 | Yes (reported 2026-12-19). |
| The callbacks of the speech synthesiser name the same `AVSpeechUtterance` (the object of one sentence) that the app gave it. So every sentence is spoken, and the app listens again after the answer, with no hang | 3 | Yes (reported 2026-12-19). |
| A sentence plays right after an interruption (after the voice was stopped at once, the next sentence is spoken) | 3 | Yes (reported 2026-12-19). |
| Speech recognition works with the glasses microphone (Bluetooth HFP, 8 or 16 kHz), in `.default` mode ([ADR 0016](docs/adr/0016-default-audio-mode.md)) | 3 | Yes (reported 2026-12-19). |
| Saying nothing for 6 s ends the turn with the end sound and no error sentence | 3 | Yes (reported 2026-12-19). |
| After a pause of 2 to 3 seconds in a question, are the words from before and after it both there, and only once? | 3 | Not tested yet |
| Does "ummm" hold the question open, a loud one and a soft one? | 3 | Not tested yet |
| A question of 90 seconds: are all words there? | 3 | Not tested yet |
| Which value of "Wait after you stop talking" feels right? | 3 | Not tested yet |
| Trigger T2 (App Intent: Action Button or Shortcut), phone unlocked | 4 | Not tested yet |
| Trigger T2 (App Intent: Action Button or Shortcut), phone locked | 4 | Not tested yet |
| Trigger T3 (tap on the glasses as a media button), phone unlocked | 4 | Not tested yet |
| Trigger T3 (tap on the glasses as a media button), phone locked | 4 | Not tested yet |
| Which media command arrives for a tap, for taking the glasses off, and for putting them on? | 4 | Not tested yet |
| Siri phrase "Talk to Claude Meta Glass", phone locked, armed mode on. Write down how long the start sound took. | 4 | Not tested yet |
| The app stays armed on a locked phone, for 10 minutes and for 30 minutes | 4 | Not tested yet |
| An answer goes on when the phone is locked in the middle of it, armed mode off | 4 | Not tested yet |
| Armed mode comes back after a phone call without opening the app | 4 | Not tested yet |
| A trigger works after the glasses were folded and unfolded, phone locked | 4 | Not tested yet |
| "Listen for Hey Aternis" in a Bluetooth automation arms the app: phone unlocked, phone locked, after the app was swiped away, after a restart | 4 | Not tested yet |
| "Listen for Hey Aternis" from the Action Button, phone locked | 4 | Not tested yet |
| Armed mode goes on after iOS ended the Live Activity (8 hours) | 4 | Not tested yet |
| With the app on the screen, folded glasses show "waiting for glasses" and unfolded ones "listening" with no tap, and "Hey Aternis" is heard through them | 4 | Not tested yet |
| With only AirPods connected, armed mode waits for the glasses and names the AirPods, and "Talk" works through them | 4 | Not tested yet |
| With the AirPods and the glasses connected, does iOS give the microphone to the glasses? Also when the AirPods connect last? | 4 | Not tested yet |
| The name of the glasses in "Mic:", and does a choice in Settings still find them after folding? | 4 | Not tested yet |
| How many of 10 "Hey Aternis" start a turn, and does "Wake heard:" show "Aternis"? Do "Hey attorney", "a turn" or "for eternity" start one? | 4 | Not tested yet |
| With the voice of the PC: does an answer that says "Aternis" start nothing, does "Hey Aternis" work again after it, and does "Talk" stop it at once? | 4 | Not tested yet |
| How many of 10 "Hey Aternis" in the middle of an answer stop it? Does an answer ever stop by itself, or does its first sentence have a gap? | 4 | Not tested yet |
| What does "Hey Aternis:" say 10 seconds after the glasses were taken off and not folded? | 4 | Not tested yet |
| Music with armed mode on, phone unlocked: does it play on while you ask, pause for the answer, and play on after the turn? Does "Hey Aternis" work again after that? | 4 | Not tested yet |
| The same with the phone locked. Does the music pause, or does the answer play over it? Does a second question work? | 4 | Not tested yet |
| Battery of the phone and of the glasses after one hour of armed mode | 4 | Not tested yet |
| Armed mode and the voice work again after "Reset Media Services" in the Settings app | 4 | Not tested yet |
| Fix11 registration, permission, test picture size and times, audio exclusion | 5 | Not tested yet |
| Does the private Tailscale gateway work over mobile data? | 5 | Not tested yet |
| Fix11 clip, cancellation, music and next wake phrase | 5 | Not tested yet |
| Does photo capture work with a locked phone? | 5 | Not tested yet |
| Is small text readable in a photo from the stream? | 5 | Not tested yet |
| Does photo capture work while the glasses microphone is active? | 5 | Not tested yet |
| Does a second photo work after the camera was stopped? | 5 | Not tested yet |
| Does the gateway get a new `wearing` after the glasses were taken off and not folded, also with the phone locked? (steps in ADR 0065) | 5 | Not tested yet |
| Apple Watch: does Xcode sign HealthKit for the phone app and the watch app with a free account? | 5 | Not tested yet |
| Apple Watch: seconds to the first reading, with the watch app closed | 5 | Not tested yet |
| Apple Watch: does a measurement start with the phone app in the background, and with the phone locked? | 5 | No (error 550, simulators, 2026-12-29). A tap on the watch does it (ADR 0071); not tested on devices yet |
| Apple Watch: does a walk in the Workout app go on after a question? | 5 | Not tested yet |
| Apple Watch: what do the rings and Fitness show after ten measurements? | 5 | Not tested yet |
| Health: are steps and sleep the same as in the Health app, and how long after locking are they still new? (ADR 0072) | 5 | Not tested yet |
| Health: does the app notice an unlock while it listens in the background? | 5 | Not tested yet |
| News: does it come with the phone locked, after 10 minutes and after an hour? | 5 | Not tested yet |
| News: is the soft tone audible in the glasses, and does it startle? | 5 | Not tested yet |
| News: are 4 seconds without a voice right at home, in the street and with music? | 5 | Not tested yet |
| News: how many of 5 "Hey Aternis" in the moment of the tone start a question? | 5 | Not tested yet |
| News: does it come after a change from Wi-Fi to mobile data, and after a restart of the gateway? | 5 | Not tested yet |
| Battery of the phone after one hour of armed mode, with "Let Aternis speak first" on and off | 5 | Not tested yet |
| "Was that you?": seconds to the tap on the wrist, phone locked, and does the Yes reach the app? | 5 | Not tested yet |
| "Was that you?": does its sound disturb the voice in the glasses, and does it come in a Focus? | 5 | Not tested yet |
