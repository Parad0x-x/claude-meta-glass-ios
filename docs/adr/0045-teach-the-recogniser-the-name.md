# 0045. Teach Apple's recogniser the name "Aternis"

- Date: 2026-12-23
- Status: Accepted

## Context

The app hears "Hey Aternis" in the text of Apple's speech recogniser. "Aternis" is not a word that Apple knows. The recogniser writes "attorney",
"add this" or "Turner", or it leaves the name out. No rule for the text can find a name that is not in the text.

We measured this on a Mac with Apple's on-device recogniser at real speed. Synthetic voices spoke 4,300 short clips: the phrase, words that sound
like it, and English sentences from Tatoeba. The real `WakePhrase` rules judged every text. These facts matter:

- Before this decision the app heard "Hey", "Okay" or "Hi Aternis" from the six most natural voices in 156 of 897 clips (17 %).
- Apple can learn a word: `SFCustomLanguageModelData` takes the sounds of a word and phrases with a count.
- With the name taught, Apple often writes it for a moment and then corrects it: "united for Aternis" becomes "united for eternity". In 2,032
  sentences without the phrase the name was in the text 51 times, and 0.7 seconds later still 10 times.
- Apple ignores a model without any error in three cases: when this process did not prepare it, when the vocabulary file is gone, and when its
  speech service may not read the vocabulary file. The last case happened in `Caches`, the folder that Apple's own sample uses. The log of the Mac
  says "deny file-read-data" for it. The temporary folder works.
- Apple's code crashes on a damaged training file.
- The listener started a new recognition every 50 seconds, also in the middle of the phrase.

## Decision

We will teach Apple's on-device recogniser the name, and start a turn only when the phrase stays in the text.

1. `WakePhraseModel` gives Apple 19 ways to say "Aternis", the phrases with the name, and 20 phrases that sound like it. The name counts far more
   than the others. The weight is 0.9; with 1.0 the recogniser garbled other sentences.
2. The app builds the model in the temporary folder at every launch. That takes about 1.5 seconds on a Mac. The listener works without the model
   until it is ready. It never uses the files of an earlier launch, because of the crash and the silent failure above.
3. The phrase must stay in the text for 0.7 seconds. A final text starts the turn at once.
4. A new recognition starts in a pause of one second after the 50 seconds, and after 58 seconds at the latest.
5. When three recognitions in a row fail at once with the model, the app listens without it until the next launch.
6. The rules in `WakePhrase` do not change.

## Consequences

- The app hears the phrase from the six natural voices in 550 of 897 clips (61 %) instead of 156. Without "Hey", "Okay" or "Hi" it is 99 of 202
  instead of 10. Strong accents and robotic voices stay weak: 176 of 615 instead of 20.
- False starts, before and after: 0 and 1 in 1,394 ordinary sentences, 0 and 9 in 638 sentences chosen because they sound like the name ("one of
  Boston's best attorneys"), 34 and 65 in 554 short phrases made to be mixed up with it ("Hey attorney").
- The start sound comes 0.7 seconds later.
- The name still gets lost in about four of ten tries, mostly when Apple leaves it out: "Hey, what time is it". A looser rule cannot fix that. A
  rule for "Hey Dennis" and "Hey Jonas" was measured too: 33 more hits and 25 more false starts, so we did not add it.
- With the trained name, the misheard words in `WakePhrase` ("Hey attorney", "Hey Turner") give about half of the false starts in the mixed-up
  phrases and only 12 of the 550 hits. Without the trained name they give most of the hits. So they stay until the iPhone check below shows that
  iOS uses the trained name. Then they can go.
- Other languages than American English, and phones without on-device recognition, listen as before. The sounds are those of American English.
- iOS 17 and 18 cannot set the weight. How well the model works there is not known.
- **VERIFY** on the iPhone. The simulator cannot build the model, and the Mac test used `DictationTranscriber`, which has the same models as
  `SFSpeechRecognizer` according to Apple. The line "Wake heard:" on the Home screen must show "Aternis". When it shows "attorney" or "this"
  every time, although the status says "name trained", iOS does not let Apple's service read the folder. Then try `Caches`.
- **VERIFY** with the voice of the owner through the glasses. The clips are synthetic, and half of them have the narrow sound of a phone call.
- We did not choose these alternatives:
  - More misheard words in `WakePhrase`. They add false starts, and the name is often not in the text at all.
  - Another recogniser that is trained for one phrase, such as Porcupine. It needs a new dependency and an account.
  - Another name. The owner chose "Aternis".
  - Keep the model between launches. It saves about one second and brings back the silent failure and the crash.
