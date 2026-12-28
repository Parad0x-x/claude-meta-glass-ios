# 0065. Notice glasses that are taken off and not folded

- Date: 2026-12-27
- Status: Accepted

## Context

`wearing` tells the gateway when somebody else may have put on the glasses ([ADR 0063](0063-send-the-voice-of-a-question.md)). It changed only when the glasses came or went. Glasses that one person gives to another without folding them stay connected, so they kept their value.

Meta's toolkit 1.2.0 knows if the glasses are worn: `Device.donState` is `unknown`, `doffed` or `donned`, and `addDeviceStateListener` calls at once and after every change. [Meta's guide](https://wearables.developer.meta.com/docs/develop/dat/device-state/) says that a connected device is enough, with no started session and no permission, that the app must be registered with Meta AI, and that the updates stop when the device disconnects. It does not say which glasses report the state, how fast, or if it comes while the phone is locked.

## Decision

We will give `wearing` a new value also when the glasses say that they were taken off. This changes point 4 of ADR 0063.

1. Only a change to `doffed` counts, compared with the last thing that the glasses knew. `unknown` changes nothing, and neither does putting them on. A first report of `doffed` counts, because the app can have missed that they were put on.
2. A question keeps the value from its first words, also when they came over an answer. Until now it took the value at its end. That was the same, because folded glasses stop the question. Glasses that are taken off do not stop it.
3. Nothing waits for a report, and a report changes nothing else: no question stops, and armed mode goes on. Without one everything works as before, with no message.
4. `MetaGlassesCamera` asks for the reports, for the device that it follows already, and hands them on through `GlassesCamera.onWorn`. `VoiceSession` decides. So it works only while "Use the glasses camera" is on and the app is registered. The permission for the camera is not needed.

## Consequences

- The gateway listens again after a handover without folding. It does so too when the owner only took the glasses off for a moment.
- With the camera switch off, such a handover is still not noticed. The listener itself does not need the camera. But the toolkit starts only with that switch ([ADR 0054](0054-opt-in-bluetooth-camera.md)): starting it for everybody can make iOS ask for Bluetooth at the first launch, and it would still need the registration with Meta.
- A report can come after the next person has begun to speak. Then that one question has the old value, and the one after it the new one. The same holds while iOS suspends the app.
- The first words are in the text about a second after they were said. When the report comes within that second, the question of the person who took the glasses off has the new value already.
- When the toolkit loses the glasses while their sound stays connected, what happens in that time is not noticed.
- **VERIFY** on the glasses, with the camera switch on, by the `wearing` that the gateway gets:
  - Ask a question, take the glasses off without folding them, wait 5 seconds, put them on and ask again. Expected: a new value.
  - The same with the phone locked and armed mode on.
  - Ask two questions with the glasses on all the time, and push them up the nose in between. Expected: the same value.
  - Say a long question and take the glasses off in the middle. Expected: the question arrives, with the old value.
- We did not choose these alternatives:
  - To start the toolkit without the camera switch, for the reason above.
  - To stop the question or armed mode when the glasses come off. The state can be late or wrong, and the owner may only clean them.
  - `Device.hingeState`. Folded glasses disconnect, and ADR 0063 sees that already.
