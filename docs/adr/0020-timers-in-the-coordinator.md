# 0020. The coordinator runs the listening timers

- Date: 2026-12-04
- Status: Accepted
- Changed by [0051](0051-wait-for-the-rest-of-the-question.md): the silence wait is 2.2 s, or longer, and not 1.2 s, and the longest question is 120 s and not 30 s

## Context

"Speech to text" in `docs/PLAN.md` says when a question is complete: each partial text restarts a timer, the text is
final when it has not changed for 1.2 s, and the longest sentence is 30 s. The "Turn state machine" table adds
a third limit: no speech for 6 s ends the turn. The Milestone 3 list in the plan names "the end-of-speech timer"
together with the `Transcriber`, so the timers could live in the transcriber, in `CMGSpeech`.

`CMGSpeech` wraps `SFSpeechRecognizer`. It has no unit tests, because the real recogniser needs a microphone and
speech. Timers there could only be checked by hand, in real time. The `TurnCoordinator` in `CMGCore` already talks only
to protocols, and the voice interfaces have a `TurnClock` protocol so that tests can replace the clock.

The table also leaves some endings of the listening phase open: the recogniser stops without a final text,
the recogniser fails, or only white space is recognised.

## Decision

We will run the three timers in `TurnCoordinator`, on the injected `TurnClock`. The transcriber only reports partial
and final texts. The limits are a `ListeningLimits` value, with the plan's values as `ListeningLimits.plan`.

1. The no-speech timer (6 s) runs from the start of listening until the first partial text that is not blank.
2. The longest-sentence timer (30 s) starts at that first partial text that is not blank.
3. The silence timer (1.2 s) starts again with every partial text that differs from the last one and is not blank.
   A partial text that has not changed does not restart it. A blank partial text is not speech, so it starts no timer.
4. A final text from the recogniser ends listening at once.

The transcript updates and the fired timers arrive in one stream, which the listening loop reads one at a time.
Each start of a timer has its own number, so a timer that fired just before it was restarted is ignored.
The whole turn runs in one task that the coordinator owns, so cancelling that task stops everything.

Listening ends in one of these ways:

- Silence, the longest sentence or a final text: the text, without white space at the start and the end, is the question.
  The app plays the confirm cue, moves to thinking and sends the question to the gateway.
- The recogniser's stream ends without a final text: the text so far is the question.
- No speech, or a question that is empty after trimming: no request is sent, because the gateway rejects an empty text.
  The app plays the end cue and goes back to idle.
- The recogniser's stream throws: the app speaks the sentence of `TurnFailure.transcriber`, which is
  "Something went wrong. Please try again.", and goes back to idle.
- The trigger: the turn is cancelled. No cue plays and no request is sent.

In every case the transcriber is cancelled and every timer stops. A cue that fails does not stop the turn: a cue is only a
hint, and a broken audio engine also makes the transcriber fail, which the app speaks. When the audio session cannot be
activated, nothing can be spoken, so the turn ends at once with `TurnFailure.audio`, or the denied permission, on the screen.
When iOS refuses to deactivate the session, the session stays active until the next turn releases it.

## Consequences

- Tests move a test clock forward instead of waiting, so the 6 s and 30 s rules are checked in milliseconds.
- The system transcriber in `CMGSpeech` stays small: it sends the recogniser's results and nothing else.
- The plan says the silence and longest-sentence values are settings. `ListeningLimits` is a parameter of the
  coordinator, so a later Settings screen can pass other values. Milestone 3 uses the plan's values.
- The end-of-speech time on the Home screen is the moment the text becomes final. After silence, that is the end of the
  1.2 s wait. So "end of speech to first sound" does not count that wait: the user waits about 1.2 s longer than the row
  shows. The screen compares the row with 1.8 s, the plan's 3 s total minus the 1.2 s wait
  ([ADR 0030](0030-times-on-screen.md)).
- The timers and the transcriber run on the main actor, together with the coordinator. A partial text arrives on the
  main actor after a short hop, which adds no delay that matters next to 1.2 s.
- We did not choose these alternatives:
  - Timers in the transcriber, as the plan's Milestone 3 list suggests. They would need real time to test, and
    the no-speech rule, which ends the turn, belongs to the state machine anyway.
  - The recogniser's own end detection. `SFSpeechRecognizer` has no setting for how long a pause ends the speech,
    so the 1.2 s rule could not be kept.
  - `Task.sleep` without a clock protocol. Each timer test would wait for real time.
