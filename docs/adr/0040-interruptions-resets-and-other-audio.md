# 0040. Interruptions, resets and music: when the turn stops and when armed mode comes back

- Date: 2026-12-19
- Status: Superseded by [0043](0043-music-pauses-only-for-the-answer.md)
- Supersedes [0036](0036-interruptions-and-lost-routes-in-milestone-4.md)

## Context

The review of pull request 3 found two gaps in [ADR 0036](0036-interruptions-and-lost-routes-in-milestone-4.md):

- Point 9 says that opening the app ends a pause. So music that the user started stops when they only look at the app. Closing the Control
  Center over the app has the same effect, because iOS then makes the app active again. Settings says the opposite: "music that you start
  pauses armed mode".
- iOS can take the session away with no interruption event. It does this when it restarts its media services (the part of iOS that runs all
  audio). Apple's header says that the app must then set up its audio objects again. `VoiceSession` believed that it still had
  the session, so armed mode could say "Armed since …" while it was dead.

## Decision

These rules of ADR 0036 stay:

1. An interruption that begins, and a route change with the reason `oldDeviceUnavailable`, stop a running turn.
2. The stop cancels the turn task. The voice stops first. Nothing is spoken after the stop, and the stop sets no failure of its own.
3. After an interruption nobody calls `deactivate()`, because iOS has done it.
4. The state stays busy until the cleanup has ended. In idle, an event changes nothing for the turn.
5. The app starts the observer when it creates its parts. The coordinator reads the events, stops its turn, and then gives
   every event to `VoiceSession`.
6. When an interruption begins, armed mode pauses and stops the engine. When it ends, armed mode takes the session again and starts
   the engine, with the attempts of [ADR 0035](0035-armed-mode-keeps-the-engine-running.md). It does this with and without `shouldResume`.
7. A stopped turn never resumes. The user starts a new one.
8. A trigger during a pause starts a turn that waits for the audio ([ADR 0039](0039-every-turn-waits-for-the-audio.md)).

These rules are new:

9. When no end event comes, armed mode stays paused until the app is opened and no other app plays audio. While another app plays, opening
   the app changes nothing. A trigger takes the audio, because the user asks for it.
10. A restart of the media services (`mediaServicesWereResetNotification`) stops a running turn in the same way as an interruption. The app
    then builds the voice and the engine again, and armed mode takes the session again at once.
11. When the engine does not start, the next attempt activates the session again first.

## Consequences

- The app asks iOS with `secondaryAudioShouldBeSilencedHint`. Apple recommends it over `isOtherAudioPlaying`, because it leaves out audio that
  can play next to ours. **VERIFY** on the phone that it is true while music plays and false after the music was paused.
- The user has a way back while music plays: "Talk", or the switch in Settings. The Home screen says so.
- When armed mode has stopped (not paused), opening the app tries again at once, also while music plays. The Home screen tells the user
  to open the app for that.
- The app still takes the audio back when an interruption ends, as in ADR 0036.
- Rule 11 adds a call of `setActive(true)` while the session may be active already. iOS accepts that.
- A restart of the media services is rare. It can be started by hand on the iPhone: Settings, Developer, Reset Media Services.
- We did not choose these alternatives:
  - Come back from a pause only after a press. After a call with no end event, the user would open the app, see "paused", and have
    to press for something that they have asked for already.
  - Activate the session at the start of every armed turn. On a locked phone iOS can refuse it, and the turn would start later.
  - Watch `mediaServicesWereLostNotification` too. It comes before the restart, when nothing can be built yet.
