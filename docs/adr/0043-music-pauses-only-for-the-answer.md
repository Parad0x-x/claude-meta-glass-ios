# 0043. Music plays on while the app listens, and pauses only for the answer

- Date: 2026-12-23
- Status: Accepted
- Supersedes [0040](0040-interruptions-resets-and-other-audio.md)

## Context

The audio session of the app did not mix with other audio. So music and armed mode excluded each other
([ADR 0035](0035-armed-mode-keeps-the-engine-running.md)): music that started paused armed mode, and "Hey Aternis" stopped listening. The
owner wants the opposite. The app listens while music plays, the music may pause when the question is finished or while the answer is spoken,
and a call still wins.

iOS decides this with one option of the session, `mixWithOthers`:

- With it, music plays on, and music that starts does not interrupt our session.
- Without it, iOS pauses the music. The music app is told to go on only when our session is deactivated with `notifyOthersOnDeactivation`.

Apple's header sets two limits for an app in the background. An app may start a session that does not mix only when it is the "Now Playing" app
(`cannotInterruptOthers`). And a session that mixes may be refused when it starts to record (`cannotStartRecording`).

## Decision

The session has two kinds of sharing: `mixed` (with `mixWithOthers`) and `exclusive` (without it). Both use the glasses microphone.

1. Armed mode is mixed. It uses the glasses microphone, as [ADR 0042](0042-the-engine-follows-the-glasses-microphone.md) says.
2. Every turn starts mixed. Music plays on while the user asks.
3. When the question is sent, the session becomes exclusive, and the music pauses. The request to the gateway starts first, so the switch costs
   no time. Nothing of the answer is spoken before the switch has ended.
4. The session stays exclusive for the follow-up questions. At the end of the turn the app deactivates it, so the music goes on. Armed mode then
   takes the session again, mixed.
5. Steps 3 and 4 happen only when another app really plays. Without music the session does not change during a turn, and armed mode never lets it go.
6. When iOS refuses the exclusive session, the app goes back to mixed. The answer plays over the music, and the turn goes on.
7. When iOS stops the engine in the middle of a turn, the app starts it again at once. While the gateway thinks nothing plays, and iOS
   suspends an app in the background without a running engine.
8. The audio check stays exclusive.

These rules of ADR 0040 stay:

9. An interruption that begins, and a route change with the reason `oldDeviceUnavailable`, stop a running turn. The voice stops first.
   Nothing is spoken after the stop, and the stop sets no failure of its own. A stopped turn never resumes.
10. After an interruption nobody calls `deactivate()`, because iOS has done it. The state stays busy until the cleanup has ended.
11. The app starts the observer when it creates its parts. The coordinator reads the events, stops its turn, and then gives every event to
    `VoiceSession`.
12. When an interruption begins, armed mode pauses and stops the engine. When it ends, armed mode takes the session again, with and without
    `shouldResume`, and with the attempts of ADR 0035.
13. A trigger during a pause starts a turn that waits for the audio ([ADR 0039](0039-every-turn-waits-for-the-audio.md)).
14. A restart of the media services stops a running turn in the same way as an interruption. The app then builds the voice and the engine again,
    and armed mode takes the session again at once.
15. When the engine does not start, the next attempt activates the session again first.

This rule replaces rule 9 of ADR 0040:

16. When no end event comes, armed mode stays paused until the app is opened. It then takes the session again, also while music plays, because
    that does not stop the music any more. During a call iOS refuses, and the end of the call arms again.

## Consequences

- While armed mode is on, music plays in the glasses at phone call quality. The glasses microphone needs Bluetooth HFP, and HFP has no better
  sound. The owner accepts this. The Settings screen says so. With armed mode off, music keeps its normal quality between turns.
- "Music and armed mode exclude each other" in ADR 0035 is not true any more. The decision of ADR 0035 stays.
- A call wins also over a mixed session: Apple's header says that a call interrupts it, and that an activation during a call is refused.
- **VERIFY with the phone locked, this is the biggest risk:**
  - Rule 3 may be refused. Then the answer plays over the music (rule 6).
  - Rule 4 may be refused at the return to mixed, and so may the return after a call (rule 12). Then armed mode stops after its 10 attempts, and
    the user opens the app. If this happens, the first thing to try is an exclusive session for the return, and mixed right after it.
- **VERIFY** that `secondaryAudioShouldBeSilencedHint` is true while music plays next to our session, also in the background. If it is false,
  the music does not pause.
- **VERIFY** that the music app goes on by itself. iOS tells it to, but the app decides. After a call that stopped an answer it may stay
  paused: iOS has then released our session itself, so the app cannot tell the music app to go on.
- A tap on the glasses goes to the "Now Playing" app. A session that mixes is usually not that app, so while music plays, the tap probably
  controls the music and does not start a question ([ADR 0041](0041-only-a-sure-press-of-a-media-button-counts.md)). **VERIFY** it.
- The tests cover the steps with fakes. The simulator has no Bluetooth, no calls and no real music app, so they do not prove what iOS does.
- We did not choose these alternatives:
  - The phone microphone for armed mode, with music at full quality in the glasses. The owner wants to be heard through the glasses.
  - Make the music quieter (`duckOthers`) and not pause it. The owner asked for a pause, and the music gets loud again only after
    the session is deactivated too.
  - Always become exclusive and release at the end, also without music. Every turn on a locked phone would then risk armed mode.
  - Stay exclusive only while the voice speaks. The music would start and stop between the follow-up questions.
