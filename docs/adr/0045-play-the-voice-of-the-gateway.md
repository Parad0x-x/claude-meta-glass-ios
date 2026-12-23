# 0045. Play the answer with the voice of the gateway, through the app's own audio engine

- Date: 2026-12-23
- Status: Accepted
- Adds to [0024](0024-shared-engine-no-speech-symbol-sentences-speaker-bookkeeping.md): the system voice is now the second choice

## Context

The system voice (`AVSpeechSynthesizer`) speaks each sentence as its own utterance. The owner finds its rhythm uncanny. The PC that runs the
Aternis gateway has a better voice (Kokoro, a British woman), and the gateway can now send its sound in the answer stream.

The contract:

- The body of `POST /v1/turns` gets the field `"audio": "pcm_s16le_24000"`. Without it the gateway sends what it sent before.
- A new event `audio` has `seq`, `text`, `format`, `sample_rate` and `data`: a sentence, or a part of a long one, as mono samples of 16 bits at
  24 kHz in base64. A short pause is already at its end. The events come in order, between the `delta` events, and each one after the text of
  its sentence.
- `data` is empty when the gateway could not make the sound.

The new voice must not make the answer slower, and the glasses, the music, calls and armed mode must work as before.

## Decision

We will ask for the sound in every turn, and play it through a third player node of the one audio engine that the app has already.

1. The setting "PC voice" is on until the user turns it off. Off means that the request has no `audio` field, and everything works as before.
2. In a turn that asked for sound, the text of the answer is only shown. Each `audio` event goes to the speaker when it arrives, and the first one
   starts to play at once. The engine runs already during a turn, so nothing has to start first.
3. `AnswerSpeaker` keeps the `Speaker` contract and holds one queue for both voices. Sound that follows sound goes to the player at once, so
   there is no gap. A sentence without sound is spoken by the system voice, at its place in the queue.
4. Sound that the app cannot read (another format, another sample rate, bad base64) counts as no sound. The turn does not fail.
5. When `done` comes and there was no `audio` event at all, the gateway is an older one. The system voice then speaks the whole answer.
6. A sentence has ended when iOS says that it was played back (`dataPlayedBack`). That counts the delay of the output device too, so the app does
   not listen for the follow-up question before the user has heard the end.
7. When the engine goes away during the answer, for example because the glasses connect, the app plays the sentence again from its start, on
   the new engine. It waits 250 ms first, so that the route can settle, and tries 8 times in about 2 seconds. Then the system voice speaks the rest, because it needs no engine of the app.
8. A sound that has not ended 3 seconds after it should have is stuck, and the system voice speaks the rest. An engine can stand still and say that
   it runs: the simulator did it when the audio device of the Mac changed. The turn would never end, and "Hey Aternis" would not work.
9. The sentences for failures ("The gateway token is wrong") stay with the system voice.
10. One message of the gateway may have 8 MB, not 1 MB. One second of speech is about 64 KB of base64, so a sentence of 16 seconds was too
   large, and the turn would have failed.

## Consequences

- With an older gateway and the setting on, the voice starts only at the end of the answer. Until then the state is "thinking", so a press does not
  stop the answer ([ADR 0032](0032-trigger-and-error-sentence-while-thinking.md)), and an answer that breaks off is not spoken at all. Turn the
  setting off for such a gateway.
- The state stays "thinking" until the first sound arrives, not until the first sentence is complete. The gateway decides how long that is.
- The sound needs at least 0.5 Mbit/s while the answer comes. On a slow network there can be pauses between the sentences.
- The sound and the microphone tap share one engine, as the cue sounds do. Playing changes nothing about the tap.
- **VERIFY** on the glasses: the voice comes out of them, "Interrupt" stops it at once, and the start sound of the follow-up question comes after
  the last word. The simulator has no Bluetooth.
- **VERIFY** on the glasses: with music, the first sentence is not cut or said twice. iOS may stop the engine a moment after the music
  pauses, and rule 7 then starts the sentence again.
- We did not choose these alternatives:
  - A second audio engine only for the answer. It has to start before the first sound, it must stop before the session is released, and starting
    it can make iOS stop the engine of the microphone.
  - `AVAudioPlayer`, one per sentence. Each one starts on its own, so there are gaps between the sentences.
  - Turn the text of a sentence without sound into samples too (`AVSpeechSynthesizer.write`), so that everything plays in one node. It is more code for
    a case that should be rare.
  - Wait for all of the sound and play it as one piece. The first word would come much later.
