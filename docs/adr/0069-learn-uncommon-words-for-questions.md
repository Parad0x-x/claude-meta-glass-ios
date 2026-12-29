# 0069. Learn uncommon words for questions from the gateway

- Date: 2026-12-28
- Status: Accepted

## Context

A question goes through Apple's recogniser without any help. It writes another word for one that it does not know: the name "Aternis", the
names of the owner's projects, and words such as "hamartia". The gateway then gets a wrong question and cannot repair it, because nothing in the text says that a
word is wrong. Only the wake phrase had a trained model (ADR 0045).

Apple offers two ways. `contextualStrings` takes at most 100 phrases. A custom language model takes words with their sounds and phrases with a
count, and Apple ignores a word that it knows already. Both work on the phone, and nothing of them leaves it.

We measured on a Mac with Apple's on-device recogniser and synthetic voices. Of 312 uncommon words, 211 were wrong in at least two of three
clips: "Ardia" for hamartia, "Cuban needs" for Kubernetes, "flukes" for a project. These 211 words, each in "Can you tell me more about X?" with two
voices, and 190 ordinary questions, 40 of them made to sound like the words ("Tell us about the weather", "I need closure"), gave:

| Set-up | Words right, clean | Words right, 8 kHz | Ordinary clips worse, of 380 |
| --- | --- | --- | --- |
| Nothing | 11 % | 8 % | 0 |
| `contextualStrings`, first 100 words | 29 % | 22 % | 0 |
| Trained model, weight 0.1, count 10 | 50 % | 41 % | 2 |
| Trained model, weight 0.9, count 10 | 54 % | 48 % | 6 |
| Trained model, weight 0.9, count 50 | 55 % | 49 % | 4 |
| Both, weight 0.9, count 10 | 58 % | 50 % | 6 |

- The first partial text comes as soon with the model as without it. With `contextualStrings`, a whole recognition took 1.2 seconds instead of 0.3.
- A word that nobody said came only once: "LoRA" for "Laura". The gateway does not send that word any more.
- This model and the one for the wake phrase work in turn in one process, 10 of 10 clips each. Built at the same moment, both fail, in 10 of 10
  rounds: `SFCustomLanguageModelData.export(to:)` writes every model to one shared folder first.
- When `SpeechAnalyzer` is told to keep Apple's model loaded (`modelRetention`), only the first recognition uses the trained model fully. The
  later ones ignore it without any error.

## Decision

1. The gateway has the list, not the app, and sends it as the first event of `GET /v1/events` (ADR 0066): `words` with
   `{"words": [{"text": "hamartia", "sounds": ["h @ m \"A r t i @"]}]}`. The sounds are Apple's phonemes for American English. So a new word needs no new
   app, and the names of projects do not stand in this repository.
2. `QuestionModel` builds a second model from the list and the name "Aternis", with a weight of 0.9 and a count of 50 for each phrase. `SystemTranscriber` takes it for each question
   once it is ready. A question never waits for it. The same list again builds nothing.
3. When a recognition with the model fails without a word, the question goes on without the model, and so do the ones after it until the next launch.
4. `WakePhraseModel` keeps its own data and its own files. Both are built by `TrainedLanguageModel`, with the rules of ADR 0045 and
   one after the other, in the order in which they were asked for.

## Consequences

- The words come only while armed mode is on and "Let Aternis speak first" is on, because they use that connection. Without it, questions work as
  before.
- A gateway that sends no words changes nothing: then not even the name "Aternis" is trained for questions.
- Only American English, and only phones with on-device recognition, as in ADR 0045.
- **VERIFY** on the iPhone: ask "What does hamartia mean?" about half a minute after the app is armed. The simulator cannot build the model.
- **VERIFY** on the iPhone: ask three such questions in a row, and say "Hey Aternis" after them. The measurement used `DictationTranscriber`. If only the
  first question knows the words, iOS keeps its own model loaded, as in the last point of the context.
- **VERIFY** with the voice of the owner through the glasses. The clips are synthetic.
- About half of the uncommon words still come out wrong. Some of them only because the synthetic voice says them wrong.
- We did not choose these alternatives:
  - `contextualStrings`, alone or together with the model. They help only the first 100 words and make every recognition slower.
  - A list in the app. Each new word would need a new installation, and private names would stand in a public repository.
  - Ask the local model of the gateway to guess the word that was meant. It was tried and does not guess such words.
  - Send the sound to the gateway and let Whisper write the question. It is slower, and it did not know the words either.
