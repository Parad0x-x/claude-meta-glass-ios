# Architecture decision records

An ADR (architecture decision record) is a short file that says what was decided and why.
Every decision in this repository gets one; [0001](0001-record-decisions-as-adrs.md) explains the rules.
To write a new ADR, copy [template.md](template.md) and use the next number.

The mapping from the plan's working name "Lookout" to the names in the code is in [../decisions.md](../decisions.md).

| ADR | Title | Status |
| --- | --- | --- |
| [0001](0001-record-decisions-as-adrs.md) | Record every decision as an ADR | Accepted |
| [0002](0002-project-name-claude-meta-glass.md) | Name the project Claude Meta Glass | Accepted |
| [0003](0003-short-cmg-module-prefix.md) | Use the short prefix CMG for Swift modules | Accepted |
| [0004](0004-plan-copy-in-each-repository.md) | Keep a copy of the plan in each repository | Accepted |
| [0005](0005-personal-values-in-secrets-xcconfig.md) | Read the team ID and bundle ID from Secrets.xcconfig | Accepted |
| [0006](0006-makefile-and-simulator-script.md) | Add a Makefile and a simulator script | Accepted |
| [0007](0007-register-meta-plugin-in-project-settings.md) | Register Meta's plugin in the project settings | Accepted |
| [0008](0008-turn-state-in-milestone-0.md) | Add the TurnState type in Milestone 0 | Accepted |
| [0009](0009-allow-bluetooth-hfp-option-name.md) | Use the option name allowBluetoothHFP | Accepted |
| [0010](0010-cue-sounds-made-in-code.md) | Make the cue sounds in code | Accepted |
| [0011](0011-cues-around-the-loopback-test.md) | Play the three cues around the record-and-play-back test | Accepted |
| [0012](0012-mode-and-session-switches-on-home.md) | Add a mode switch and a session switch to the Home screen | Accepted |
| [0013](0013-audio-test-stops-on-route-loss-or-interruption.md) | Stop the audio test when the device goes away or a call starts | Accepted |
| [0014](0014-stop-engine-before-deactivating-session.md) | Stop the audio engine before the session is deactivated | Accepted |
| [0015](0015-prefer-first-hfp-input.md) | Prefer the first Bluetooth HFP input | Accepted |
| [0016](0016-default-audio-mode.md) | Use the default audio mode | Accepted |
| [0017](0017-rebuild-engine-and-retry-once.md) | Rebuild the audio engine and run the step once more after iOS stops it | Accepted |
| [0018](0018-sentence-boundary-rules.md) | Sentence boundary rules of the chunker, and the chunker lives in CMGCore | Accepted |
| [0019](0019-gateway-configuration-read-per-request.md) | The gateway client reads its configuration on every request | Accepted |
| [0020](0020-timers-in-the-coordinator.md) | The coordinator runs the listening timers | Accepted |
| [0021](0021-session-id-per-launch.md) | One session ID per app launch | Accepted |
| [0022](0022-trigger-while-thinking.md) | The trigger does nothing while thinking | Superseded by [0032](0032-trigger-and-error-sentence-while-thinking.md) |
| [0023](0023-start-cue-for-follow-up.md) | Play the start cue before a follow-up question | Accepted |
| [0024](0024-shared-engine-no-speech-symbol-sentences-speaker-bookkeeping.md) | The transcriber uses the shared audio engine, hearing no speech is not an error, sentences of only symbols are skipped, and the speaker bookkeeping is tested | Accepted |
| [0025](0025-local-network-key-in-milestone-3.md) | Add the local network key in Milestone 3 | Accepted |
| [0026](0026-gateway-stream-failure-rules.md) | Rules for how the gateway stream fails | Accepted |
| [0027](0027-interruptions-and-lost-routes-in-milestone-3.md) | Interruptions and lost routes stop the turn in Milestone 3 | Superseded by [0036](0036-interruptions-and-lost-routes-in-milestone-4.md) |
| [0028](0028-input-bus-ownership.md) | One owner at a time for the microphone input of the audio engine | Accepted |
| [0029](0029-default-speech-language.md) | The default speech language is the device language with its region | Accepted |
| [0030](0030-times-on-screen.md) | The times on the Home screen | Accepted |
| [0031](0031-keep-the-screen-awake-during-a-turn.md) | Keep the screen awake during a turn | Accepted |
| [0032](0032-trigger-and-error-sentence-while-thinking.md) | The trigger does nothing while thinking, but it stops an error sentence | Accepted |
| [0033](0033-audio-ownership-guard.md) | One owner of the audio, also for triggers that skip the button | Accepted |
| [0034](0034-voice-session-owns-the-session-lifetime.md) | VoiceSession owns the lifetime of the audio session for voice | Accepted |
| [0035](0035-armed-mode-keeps-the-engine-running.md) | Armed mode keeps the audio engine running between turns | Accepted |
| [0036](0036-interruptions-and-lost-routes-in-milestone-4.md) | Interruptions and lost routes: the turn stops, and armed mode comes back | Superseded by [0040](0040-interruptions-resets-and-other-audio.md) |
| [0037](0037-app-intent-background-or-foreground.md) | The App Intent works in the background when it can, and opens the app when it must | Accepted |
| [0038](0038-media-button-trigger-only-while-armed.md) | The media button is a trigger only while armed mode is on | Superseded by [0041](0041-only-a-sure-press-of-a-media-button-counts.md) |
| [0039](0039-every-turn-waits-for-the-audio.md) | Every turn waits up to 5 seconds for the audio, also on demand | Accepted |
| [0040](0040-interruptions-resets-and-other-audio.md) | Interruptions, resets and music: when the turn stops and when armed mode comes back | Superseded by [0043](0043-music-pauses-only-for-the-answer.md) |
| [0041](0041-only-a-sure-press-of-a-media-button-counts.md) | Only a media command that is always a press starts a question | Accepted |
| [0042](0042-the-engine-follows-the-glasses-microphone.md) | Look for the glasses microphone after every route change, and build the engine again for it | Accepted |
| [0043](0043-music-pauses-only-for-the-answer.md) | Music plays on while the app listens, and pauses only for the answer | Accepted |
| [0044](0044-listen-only-while-the-glasses-are-connected.md) | Listen for the wake phrase only while the glasses are connected | Accepted |
| [0045](0045-teach-the-recogniser-the-name.md) | Teach Apple's recogniser the name "Aternis" | Accepted |
| [0046](0046-play-the-voice-of-the-gateway.md) | Play the answer with the voice of the gateway, through the app's own audio engine | Accepted |
| [0047](0047-replace-an-engine-that-stands-still.md) | Replace an engine that stands still, so that "Hey Aternis" works after the answer | Accepted |
| [0048](0048-test-the-portable-code-on-the-pc.md) | Test the portable code on the PC, and use the Mac only for a final version | Accepted |
| [0049](0049-interrupt-the-answer-with-the-wake-phrase.md) | "Hey Aternis" interrupts the answer | Accepted |
| [0050](0050-only-the-meta-glasses-arm-the-app.md) | Only the Meta glasses arm the app, and not another headset | Accepted |
| [0051](0051-wait-for-the-rest-of-the-question.md) | Wait for the rest of the question | Accepted |
| [0052](0052-talk-over-the-answer.md) | Words over the answer are the next question, and "sleep" ends the conversation | Accepted |
| [0053](0053-the-gateway-decides-when-to-look.md) | The gateway decides when the app looks through the glasses camera | Accepted |
| [0054](0054-opt-in-bluetooth-camera.md) | Opt in to the glasses camera over Bluetooth Classic | Accepted |
| [0055](0055-allow-time-for-a-recording-to-upload.md) | Allow time for a recording to upload | Accepted |
| [0056](0056-stop-a-look-before-ending-the-turn.md) | Stop a look before ending the turn | Accepted |
| [0057](0057-a-press-stops-sending-a-recording.md) | A press stops sending a recording | Accepted |
| [0058](0058-keep-stopping-a-camera-that-does-not-confirm.md) | Keep stopping a camera that does not confirm | Accepted |
| [0059](0059-say-which-camera-step-is-missing.md) | Say which camera step is missing, on the phone and to the gateway | Accepted |
| [0060](0060-give-the-camera-time-and-keep-its-picture.md) | Give the camera time, and keep its picture | Accepted |
| [0061](0061-arm-without-opening-the-app.md) | Arm without opening the app | Accepted |
| [0062](0062-send-the-position-with-a-question.md) | Send the phone's position with a question, and never wait for it in the background | Accepted |
| [0063](0063-send-the-voice-of-a-question.md) | Send the voice of a question, and a name for each wearing of the glasses | Accepted |
| [0064](0064-measure-the-heart-rate-when-asked.md) | Measure the heart rate on the watch when the gateway asks, and stop soon after | Accepted |
| [0065](0065-notice-glasses-that-are-taken-off.md) | Notice glasses that are taken off and not folded | Accepted |
| [0066](0066-let-aternis-speak-first.md) | Let Aternis speak first, over one quiet connection and in a good moment | Accepted |
| [0067](0067-send-the-time-zone.md) | Send the phone's time zone with each request | Accepted |
| [0068](0068-ask-on-the-watch-if-it-is-the-owner.md) | Ask on the watch or the phone if it is the owner who speaks | Accepted |
| [0069](0069-learn-uncommon-words-for-questions.md) | Learn uncommon words for questions from the gateway | Accepted |
| [0070](0070-give-time-to-lock-the-phone.md) | Give the owner time to lock the phone before "Try it" asks | Accepted |
| [0071](0071-measure-with-a-tap-on-the-watch.md) | Measure with a tap on the watch when iOS may not start the watch app | Accepted |
| [0072](0072-read-health-while-it-is-open.md) | Read Health while it is open, and keep the last values for a locked phone | Accepted |
| [0073](0073-a-night-keeps-its-own-clock.md) | A night keeps the clock of the place where it was slept | Accepted |
