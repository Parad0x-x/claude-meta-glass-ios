# 0051. Wait for the rest of the question

- Date: 2026-12-23
- Status: Accepted
- Changes [0020](0020-timers-in-the-coordinator.md), rules 2 to 4, and the values in [0023](0023-start-cue-for-follow-up.md) and
  [0030](0030-times-on-screen.md): the silence wait is 2.2 s and not 1.2 s, and the longest question is 120 s and not 30 s
- Changes [0042](0042-the-engine-follows-the-glasses-microphone.md): words from before a change of the microphone are kept

## Context

The owner reported: "It's cutting in anytime there's a little bit of downtime. I want a natural speaking cadence." These texts arrived as
complete questions: "Yeah, the bill I'm talking about is", "I want", and a sentence that ended in "so that we get less drop when I'm".

"Speech to text" in `docs/PLAN.md` ends a question 1.2 s after the last change of the text, and after 30 s at the latest. Apple's recogniser
usually writes nothing for "um" and "uh", so a filler counted as silence. The owner also dictates long notes.

A longer wait means more pauses inside one question. So it matters what `SFSpeechRecognizer` does in a pause.

Apple documents this:

- The framework stops a recognition that lasts longer than one minute (`SFSpeechRecognizer`). WWDC 2019, session 256, says that the limits of the
  server do not apply on the phone.
- A recognition of audio buffers does not finish before the app calls `finish()` (`SFSpeechRecognitionTask.finish()`).
- `speechRecognitionMetadata` holds "the metadata results". No page says when it comes.

Developers report this. Apple does not document it:

- On the phone, from iOS 18 on, `formattedString` starts again from nothing after a pause of 1 to 2 seconds, with no final result for the words before
  it (Apple forum threads 762952, 764809, 765609 and 770278). Reports about a repair in a later iOS contradict each other.
- One developer measured it on macOS 27.3
  ([pull request](https://github.com/rudrankriyam/Foundation-Models-Framework-Lab/pull/246)). On the device, about 2 seconds after the words, the same
  text comes once more with `speechRecognitionMetadata`, and the next text starts from nothing. No final result and no error came by itself. Without
  the demand for on-device recognition, one request kept its whole text for 76 seconds, also over a pause of 40 seconds.
- On an iPhone with iOS 27.3 the text also started again after 1.2 seconds with no metadata before it
  ([pull request](https://github.com/Spshulem/openAGI/pull/364)).
- Nobody writes how the recogniser ends at the limit of one minute: with a final result or with an error.

## Decision

We will wait longer after the last words, longer still when the user is not done, and join the parts that the recogniser hears.

1. The question ends 2.2 s after the last new words. Punctuation and capitals are not new words: the recogniser adds them while the user is silent.
2. When the text stops in the middle of a sentence, the wait is 1.8 s longer, so 4 s. `SpokenText.soundsUnfinished` looks at the last words: an
   article, a preposition, a conjunction, "I'm", "is", "I want", a filler or a comma. It ignores the full stop that Apple writes. A short answer such as
   "yes it is" and a question such as "what's the weather like" are complete. It knows only English. Other languages always wait 2.2 s.
3. A voice without words, such as "ummm", starts the wait again, until 5 s after the last new words. Then the question ends, so a television cannot
   hold it.
4. `VoiceActivity` finds that voice in the buffers of the input tap that the recogniser gets. It learns how loud the silence and the voice are, and
   sound above the middle of the two for 0.2 s is a voice. No loudness is fixed. The audio thread only notes the time. The coordinator asks for it when
   its timer ends.
5. `TranscriptJoiner` keeps the words from before a pause. A result is a new part when the last one had metadata, or when nothing new came for
   1 s, and the result does not go on with the old words. It is also a new part when it has less than half of the words. Every other result corrects
   the running part and replaces it. When it is not clear, a word too many is better than a lost sentence. A
   result with metadata that only writes the numbers in digits ("two plus two" as "2 + 2"), or corrects a number in a sentence ("Pay 15" as "Pay 50"),
   is no new part. A number alone, without metadata, goes on when the next text starts with the same digits ("555", "555-1234"). When a result has fewer words than the last
   one, the 1 s count from the last added word, so a late correction does not hide the pause.
6. When the recogniser ends by itself after the first words, with a final text or an error, a new recognition goes on with the same question. This
   covers the limit of one minute too. Only the timers of the coordinator end the question. When the recogniser ends before any words, the rules of
   [ADR 0024](0024-shared-engine-no-speech-symbol-sentences-speaker-bookkeeping.md) stay.
7. The longest question is 120 s. The limit of 6 s without any word stays, also when there is a sound.
8. "Wait after you stop talking" in Settings sets the wait of rule 1, from 1.0 to 4.0 s. The right value can only be found on the glasses, and every
   build needs a USB cable. The wait of rule 2 stays 1.8 s longer than the chosen one.

## Consequences

- Every answer starts at least 1 second later than before. The total of 3 s in the plan ("Delay targets") cannot be met any more: 2.2 s for the wait and
  1.8 s for the rest make 4.0 s.
- The row "End of speech → first sound" still has the target of 1.8 s. It never counted the wait. It is the sum of the two other targets of the plan.
- In a noisy place, or next to a television, a question can end 5 s after the last words instead of 2.2 s.
- A question that sounds unfinished and is not, such as "who are you talking to", waits 4 s.
- When the recogniser starts a new part, "I want" can become "I want. The bill". The gateway reads that well.
- A late correction of a word starts the wait again, so the answer can come up to 2.2 s later. Ending sooner could cut the user off.
- Joining can go wrong in rare cases. Numbers that Apple writes in digits after a pause of 1 s, without metadata, are there twice, and so is a
  name that changes with the metadata. A new part that is as long as the old one and starts less than 1 s after a late correction replaces it. One word that is replaced by one other word after a pause of 1 s counts as new, so a late correction can leave a
  word too many. A number alone is lost when the next part starts with the same digits ("3", "30 minutes timer"). A user who starts the sentence again after a pause can lose the first start of it.
- Words can be lost for a moment when the recogniser stops at its limit in the middle of a sentence. The recognition on the phone has no limit.
- `SystemTranscriber` sends no final text any more. `TranscriptUpdate.final` stays in the protocol, and the coordinator still ends at once for it.
- The tests cover the rules on the PC. `SystemTranscriber` needs Xcode and the phone.
- **VERIFY** on the glasses, with the steps in `README.md`:
  - that the words before and after a pause of 3 seconds are both there, and only once,
  - that "ummm" holds the question. The level was tested with sounds made in code and with two synthetic voices, not with the microphone of the glasses.
    When the glasses remove the sound between words themselves, a soft "ummm" can be missing,
  - which wait feels right.
- `docs/PLAN.md` still has the old values. It is the plan of 2 December 2026, and a change to it must go into both repositories
  ([ADR 0004](0004-plan-copy-in-each-repository.md)).
- We did not choose these alternatives:
  - Only a longer wait. 4 seconds after every "yes" is too slow.
  - Ask the model on the PC if the sentence is complete. It needs the network in every pause.
  - `SpeechAnalyzer` of iOS 26 instead of `SFSpeechRecognizer`. It keeps finished parts itself, but it replaces the whole transcriber, and the app supports
    iOS 17.
  - A new recognition in every pause, as others do. The recogniser needs a moment to start, and that moment can hold the first word.
  - A fixed loudness for the voice. Every microphone and every place needs another one.
  - A new recognition after 50 seconds, before the limit of Apple's server. It cuts a word in every long question. Do it when a language without
    on-device recognition loses words.
