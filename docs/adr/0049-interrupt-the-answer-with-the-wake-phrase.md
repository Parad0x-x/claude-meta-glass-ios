# 0049. "Hey Aternis" interrupts the answer

- Date: 2026-12-23
- Status: Accepted
- Changes [0047](0047-replace-an-engine-that-stands-still.md), rule 2: the wake phrase listener also runs while an answer is spoken

## Context

In armed mode the owner wants to say "Hey Aternis" in the middle of an answer. The answer must stop, and the app must listen to the new question.
Until now the listener was off until the turn had ended, so only the talk button, the App Intent and a tap on the glasses could interrupt
("Turn state machine" in `docs/PLAN.md`, the row "speaking, trigger").

These facts matter:

- The listener and the transcriber of a question use the same microphone tap ([ADR 0028](0028-input-bus-ownership.md)). When the listener stops too
  late, it removes the tap of the transcriber, and the app hears nothing.
- The app does not cancel echo: it uses the `.default` audio mode ([ADR 0016](0016-default-audio-mode.md)). The microphone sits next to the speakers
  of the glasses, so the listener may hear the answer.
- The listener stops itself when it reports the phrase.

## Decision

We will let the wake phrase listener run in armed mode while the state is speaking, and treat the phrase then as a press of the talk button.

1. The listener stops before every question, not only before the first one of a turn. The coordinator calls `willStartQuestion` for that, in the same
   step that changes the state.
2. The phrase stops the voice, cancels the request to the gateway, and the app listens, as for every other trigger.
3. When the text of the answer has the wake phrase in it, the phrase does nothing for that whole answer. The app may have heard itself. The rules of
   `WakePhrase` judge the text, the same as for what the listener hears.
4. While the app listens, the phrase does nothing. The owner said it just as the answer ended. A press would end the turn, and the owner wants to ask.
5. An ignored phrase has the result `ignoredCommand`, and the listener starts again.

Speech without the phrase does not interrupt. Without echo cancellation the app would stop at its own voice.

## Consequences

- The voice stops about one second after the phrase, not at once: the phrase must stay in the text for 0.7 seconds
  ([ADR 0045](0045-teach-the-recogniser-the-name.md)).
- "Hey Aternis, what about Paris" in one breath loses its first words, as it does when no turn runs. Wait for the start sound.
- An answer that says "Aternis" can only be interrupted with the talk button, the App Intent or a tap.
- While the app thinks, the phrase still does nothing ([ADR 0032](0032-trigger-and-error-sentence-while-thinking.md)). With the voice of the gateway,
  thinking lasts until the first sound.
- An error sentence plays in the speaking state too. The phrase stops it, and the turn ends, as for a press.
- During a call armed mode is paused, so the listener is off. Music stays paused after an interruption and plays on at the end of the turn, as in
  [ADR 0043](0043-music-pauses-only-for-the-answer.md).
- Without on-device recognition, Apple's server also gets the sound of the answer that the microphone hears.
- When a stuck engine is thrown away in the middle of an answer ([ADR 0047](0047-replace-an-engine-that-stands-still.md)), the listener loses its tap and
  starts again 0.3 seconds later, as after a route change.
- The tests use fakes. Only the real glasses can show the rest:
  - **VERIFY** how often the phrase is heard over the answer.
  - **VERIFY** that the app does not stop at its own voice. The recogniser can write the name for other words, such as "for eternity", and rule 3
    does not catch that.
  - **VERIFY** that the first sentence has no gap or click. The listener now puts its tap on the engine when that sentence starts.
- We did not choose these alternatives:
  - Interrupt at any speech. It needs echo cancellation, so voice processing in the audio engine. ADR 0016 did not test that, and `.voiceChat`
    without it failed two of three playback runs on these glasses.
  - Compare the phrase with the sentence that plays now, not with the whole answer. The recogniser reports the phrase later than it was said, so the
    app must also know when each sentence ended. Do it when the owner often misses the interruption in answers with the name.
  - A setting. Nobody asked for one.
