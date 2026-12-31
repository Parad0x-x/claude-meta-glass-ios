# CLAUDE.md: claude-meta-glass-ios

This is the iPhone app of Claude Meta Glass. It is written in Swift with SwiftUI. You talk to Claude through Ray-Ban Meta glasses. The app listens through the glasses microphone and turns speech into text on the phone. It sends the text, up to 4 seconds of the voice (ADR 0063), and later photos, to the gateway. It speaks the answer in the glasses speakers. In armed mode it also tells news of the gateway without a question (ADR 0066).

## Read first

- `docs/PLAN.md`: the full project plan. The plan uses the working name "Lookout". `docs/decisions.md` maps every plan name to the name in this repository.
- `docs/adr/`: one ADR (architecture decision record) per decision. Read the list in `docs/adr/README.md`.
- `docs/decisions.md`: the mapping from the plan's names to the names in this repository.
- The API contract is `api/openapi.yaml` in the gateway repository, `EmadMokhtar/claude-meta-glass-gateway`. The gateway changes first. This client follows.

## Status

Milestones 0 and 2 are done. Milestone 2 (audio path proof) added the audio session, the audio engine, the cue sounds, the route line and the record-and-play-back test on the Home screen; its hardware check passed on 2026-12-04, and the app uses the `.default` audio mode (ADR 0016).

Milestone 3 (voice loop): the code is done. It added the turn coordinator, the sentence chunker, the gateway client with its SSE parser, the system transcriber and speaker, the Keychain token store, the talk button and the Settings screen. The owner reported its hardware check as good on 2026-12-19. The answer times are not measured yet (steps 15 to 17 of the check): see "Hardware results" in `README.md`.

Milestone 4 (hands-free trigger and background): the code is done. It added armed mode (`VoiceSession`, ADRs 0034, 0035, 0039 and 0040; only the Meta glasses arm it, ADRs 0044 and 0050), the App Intent (ADR 0037), the media button trigger (ADR 0041) and one owner of the audio (ADR 0033). Its hardware check is open: see "Milestone 4 hardware check" in `README.md`. Next, after the check: Milestone 5 (glasses toolkit and first photo).

## Layout

- `project.yml`: XcodeGen input. The `.xcodeproj` is generated, and Git ignores it. Edit `project.yml`, never the `.xcodeproj`.
- `ClaudeMetaGlass/`: the app target. `ClaudeMetaGlassApp.swift` (it also builds the real parts), `Info.plist`, `ClaudeMetaGlass.entitlements`, `Views/` (`HomeView`, `TalkSection`, `SettingsView`, `AudioCheckSection`), and `Intents/` (`StartListeningIntent`, `StartArmedIntent` with its Live Activity, and the Siri phrases).
- `ClaudeMetaGlassWidget/`: draws the Live Activity "Listening" (ADR 0061).
- `ClaudeMetaGlassWatch/`: the watch app. It measures the heart rate when the phone asks (ADR 0064). `ClaudeMetaGlass/PhoneWatchLink.swift` is the other end, on the phone. `ClaudeMetaGlass/OwnerNotification.swift` asks "Was that you?" on the watch or the phone (ADR 0068). `ClaudeMetaGlass/PhoneHealthSource.swift` reads the Health app and the battery of the phone (ADR 0072).
- `Packages/CMGKit/`: a local Swift package with no user interface. It has unit tests.
  - `CMGCore`: `TurnCoordinator` (the state machine), `VoiceSession` (the lifetime of the audio session, on demand or armed, and `wearing`, the name of one wearing of the glasses, ADRs 0063 and 0065), `AudioOwnership`, `GlassesRule` (tells the glasses from another headset), `SentenceChunker`, the parts that decide when a question is complete (`SpokenText`, `VoiceActivity`, `TranscriptJoiner`, ADR 0051), `OverheardSpeech` (tells the words of the user from the voice of the app, ADR 0052), `VoiceRecording` (the voice of a question for the gateway, ADR 0063), `CameraSetup` (the step that keeps the glasses camera from being ready, ADR 0059), `WatchHeart` and `HeartMeter` (a heart rate for a question, on the phone and on the watch, ADR 0064), `PhoneHealth` with `HealthSummary` (steps, sleep, rings and the like for a question, kept for a locked phone, ADR 0072), `NewsListener` with `News` and `QuietTime` (Aternis speaks first: the connection for news and the good moment to tell it, ADR 0066; it also brings the uncommon words for the recogniser, `UncommonWord`, ADR 0069), the settings (`SettingsStore`, `TokenStore`, `GatewayConfiguration`), protocols and models. It imports no Apple audio or speech framework.
  - `CMGAudio`: audio session manager, route monitor, the audio engine (one engine for the cues, the recording and the input of speech recognition), cue sounds.
  - `CMGSpeech`: `SystemTranscriber`, `SystemSpeaker`, the trained models of the recogniser (`WakePhraseModel` for the name, `QuestionModel` for uncommon words in questions, ADR 0069), and the list of languages.
  - `CMGGateway`: `HTTPGatewayClient`, the SSE (server-sent events) parser, and `KeychainTokenStore`.
  - `CMGTriggers`: one type per trigger source. `RemoteCommandTrigger` is the media button (a tap on the glasses).
  - `CMGGlasses`: the only module that imports Meta's toolkit. It has the camera, and tells when the glasses are taken off (ADR 0065).
- `Config/`: `Debug.xcconfig` and `Release.xcconfig`. `Secrets.xcconfig` holds the team ID and bundle ID. It is local, and Git ignores it.
- `scripts/simulator-id.sh`: finds an iPhone simulator for `make test`. `scripts/test-on-linux.sh`: runs the portable tests without Xcode.

## Commands

These need macOS, Xcode 26.4 or later, and XcodeGen.

- `make generate`: create the Xcode project from `project.yml`.
- `make build`: build the app for the simulator, without signing.
- `make test`: run the unit tests through the app scheme.
- `make test-kit`: run the `CMGKit` tests from the package alone.
- `make open`: generate the project and open it in Xcode.

On the PC (Linux under WSL), `scripts/test-on-linux.sh` runs the tests of `CMGCore` and the SSE parser, 667 of 848, in seconds. Run it after every change (ADR 0048):

```
wsl -d Ubuntu-24.04 -- bash scripts/test-on-linux.sh
```

Work on the PC. Use the Mac only when a version is ready for the iPhone: run `make build` and `make test` there once, on one simulator, then build the IPA. Before that, say clearly which changed modules were not built or tested.

## How to work

- Work on one milestone at a time. Stop at the end of each milestone and wait for the human check.
- Read the milestone and the design section it refers to before you write code.
- Keep the decisions D1 to D11 from the plan. If one looks wrong, stop and explain. Do not change the design silently.
- Treat every **VERIFY** item as unknown. Build the smallest possible test. Give the human exact steps and the expected result for each step. Write the result into the "Hardware results" section of `README.md`.
- Small commits, one topic each.
- Add tests with every module.
- Say clearly what you could not test, because it needs the phone or the glasses.
- Record every decision in an ADR in `docs/adr/`, in the same commit as the change. A decision is every difference
  from the plan, and every choice of design, library, tool or behaviour that someone could later question.
  Copy `docs/adr/template.md`, use the next number, and add the ADR to the list in `docs/adr/README.md`.
  Never change the decision of an accepted ADR: write a new ADR that supersedes it. Rules: `docs/adr/0001-record-decisions-as-adrs.md`.

## Swift rules

- Swift 6 language mode, with strict concurrency checks.
- Use `async`/`await` and `AsyncStream`. User interface code runs on `@MainActor`.
- No force unwrap (`!`) outside tests.
- Only `CMGGlasses` imports Meta's toolkit. Only `CMGAudio` and `CMGSpeech` import `AVFoundation`, `AVFAudio` or `Speech`. Only `CMGTriggers` imports `MediaPlayer`. Only the app target imports `AppIntents`, only it imports `Network`, and only it and the widget import `ActivityKit`. Only the app target and the watch app import `HealthKit` and `WatchConnectivity`.
- Every external part sits behind a protocol in `CMGCore`, so tests can replace it with a fake.
- The app keeps no conversation history. It keeps only a session ID, and the last values of Health (ADR 0072).
- The Claude API key never goes into this app. The app stores only the gateway token, in the Keychain.
- New tests use Swift Testing: `import Testing`, `@Test`, `#expect`.

## Meta's toolkit

- Meta's toolkit is the Wearables Device Access Toolkit, called DAT in the plan.
- Do not write toolkit calls from memory. Search Meta's documentation with the `mwdat-ios` plugin first. Its API changes between versions.
- `.claude/settings.json` registers the plugin's marketplace. Install the plugin once with `claude plugin install mwdat-ios@mwdat-ios-marketplace --scope project`.
- Pin an exact toolkit version in `Packages/CMGKit/Package.swift`.
- Copy the `Info.plist` keys and the entitlements from the `CameraAccess` sample of the pinned version, not from the table in the plan.

## Hardware

- The iOS Simulator has no Bluetooth audio. Every audio route, trigger and camera check needs the real iPhone and the glasses.
- The simulator can run the logic tests, and later the mock device tests (`MWDATMockDevice`).
