# 0050. Only the Meta glasses arm the app, and not another headset

- Date: 2026-12-23
- Status: Accepted
- Changes [0044](0044-listen-only-while-the-glasses-are-connected.md) and [0015](0015-prefer-first-hfp-input.md): another HFP headset does not
  count as the glasses any more

## Context

Armed mode started on any Bluetooth HFP microphone ([ADR 0044](0044-listen-only-while-the-glasses-are-connected.md)). So it also listened for
"Hey Aternis" through the AirPods of the owner. The owner wants it only while the glasses are connected.

- iOS gives an app three facts about a Bluetooth microphone: its type, its name (`portName`) and its ID (`uid`). None of them names the maker.
- ADR 0015 did not match on names, because Meta does not document the Bluetooth name of the glasses. The owner can also change that name.
- iOS decides which headset has the route. An app can only ask for a microphone (`setPreferredInput`). Apple's documentation says that iOS keeps
  the request while that microphone is available, and that a request may not take effect. It does not say what happens when a second headset
  connects. A developer reports on Apple's forums that a request changed nothing with two Bluetooth devices connected.

## Decision

`GlassesRule` in `CMGCore` tells which microphone is the glasses.

1. A microphone is the glasses when it is a Bluetooth HFP port, and
   - its ID is the one of the headset that the user chose in Settings, or
   - nothing is chosen, and its name has "rayban" in it (only the letters count, so "Ray-Ban" too) or the word "Meta". Upper and lower case do not matter.
2. A choice replaces the names. When a headset is chosen, no other one counts, whatever its name is.
3. Settings has a list "Glasses": "Automatic (Meta glasses)", the headsets that iOS offers now, and the chosen one also when it is away. The app
   keeps the ID and the name. A choice works at once.
4. Armed mode needs the glasses as the microphone that iOS **uses**. It is not enough that iOS lists them. When another headset takes the
   route, the state leaves `.armed` at once, so the wake phrase listener stops, and the engine stops. When the glasses get the route back during
   a turn, the state is `.armed` again, so the phrase can interrupt that answer and the next ones.
5. When the glasses are not there, the microphone is released and armed mode waits, as in ADR 0044. When another headset is there, the Home screen
   names it.
6. The app asks iOS for the glasses also when another headset has the route. When iOS does not follow, it asks again at every third of the 10
   attempts of [ADR 0035](0035-armed-mode-keeps-the-engine-running.md), through a new activation. After the last attempt armed mode stops and
   releases the microphone.
7. A route change during the attempts does not add new attempts. The attempts change the route themselves, so they could go on without end.
8. A question by hand still works with every microphone. Without the glasses the app prefers another headset to the phone, as before.

## Consequences

- With only AirPods connected, the orange dot is off and "Hey Aternis" does nothing. The talk button and the App Intent work through them.
- Glasses with another name do not arm the app until the user chooses them once. The text on the Home screen says so. A headset of another
  maker with "Meta" as a word in its name counts as the glasses until the user makes a choice.
- **With the glasses and AirPods both connected, armed mode takes the sound to the glasses**, also the music: iOS moves the input and the output of
  an HFP headset together. When the user moves the sound back to the AirPods, the app asks for the glasses again. To keep it on the AirPods,
  turn armed mode off or fold the glasses.
- **The biggest risk: iOS can keep the route on the AirPods.** Then armed mode says "stopped" after about 5 seconds, and the app does not listen. It
  does not come back when the AirPods go away, because only a device that connects starts new attempts (rule 5 of ADR 0044). The user opens the
  app again. **VERIFY** with step 6 of the Milestone 4 check.
- **VERIFY** the name of the glasses in the line "Mic:" on the Home screen. If it does not match, the list in Settings is the way out, with no new build.
- **VERIFY** that the ID stays the same after the glasses were folded, and after a restart of the phone. If it changes, the choice is lost.
- When AirPods take the route in the middle of a question, the question goes on through them. Armed mode looks for the glasses at its end.
- The tests cover the rules with fakes. The simulator has no Bluetooth, so they do not prove what iOS does.
- We did not choose these alternatives:
  - Only the names. The user could not repair a renamed pair of glasses without a new build.
  - Only a choice. Everybody would have to open Settings before armed mode works.
  - A list of headsets to refuse, such as AirPods. It never ends.
  - Meta's toolkit, which knows its own glasses. The app does not use it yet (Milestone 5).
