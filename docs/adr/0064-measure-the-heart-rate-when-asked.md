# 0064. Measure the heart rate on the watch when the gateway asks, and stop soon after

- Date: 2026-12-27
- Status: Accepted

## Context

The owner wants to ask "what's my heart rate" through the glasses and hear a value measured now, with the phone locked and without opening an app on the watch. A watch app does not exist yet. The team is a free Apple account.

What Apple's documents say, read on 2026-12-27:

- The watch measures every few seconds only during a workout session. In the background a watch app may start one only when the phone woke it with [`startWatchApp(toHandle:)`](https://developer.apple.com/documentation/healthkit/hkhealthstore/startwatchapp(with:completion:)), which calls [`handle(_:)`](https://developer.apple.com/documentation/watchkit/wkapplicationdelegate/handle(_:)-1pfoc) there. A message of WatchConnectivity does not wake a watch app.
- They do not say if `startWatchApp` works while the phone app is in the background or the phone is locked. One [developer](https://developer.apple.com/forums/thread/49419) got a refusal in 2016, from a Siri extension. [Another](https://developer.apple.com/forums/thread/688922) never got an answer while the watch was off.
- A watch runs one workout session. When ours starts, the run that another app records ends.
- The Health store of the phone is closed while the phone is locked.
- An app cannot find out if it may read the heart rate. A refusal looks like "no data".
- There is no public way to know at every moment that the watch is worn ([Apple](https://developer.apple.com/forums/thread/811405)). `deviceOwnerAuthenticationWithWristDetection` comes close: it says no when the watch was taken off or is locked, but also when its wrist detection is off.

## Decision

We will copy the camera look (ADRs 0053 and 0056). A question carries `watch`: ready or the missing step, and a reading of the last 60 seconds when the phone holds one. The gateway may answer with the event `measure` (`kind`, `seconds` from 1 to 60) and the stop reason `measure`. The app then measures and sends the same text once more with the reading or the error. That second request offers no watch and no camera, so there is never a third.

1. **The phone starts the watch app** with `startWatchApp`, as soon as `measure` arrives and while the notice is still spoken. The phone reads nothing from Health.
2. **The watch first looks for a reading of the last 15 seconds in its own store.** During a run in another app there is one, and then our app starts no session and does not end that run.
3. **Else it runs a workout session** ("mind and body", indoors), sends every reading, and stops 60 seconds after the last request. `discardWorkout()` ends it, so no workout is saved.
4. **Readings come back over WatchConnectivity.** The phone takes one that is at most 30 seconds old. It keeps the last one in memory only.
5. **"Not worn" is only a hint.** A real reading always wins. Without a reading in time, the hint explains why. A fresh reading is the only proof that the watch is worn.
6. A press, a call or folded glasses end the wait, as they end a recording. The watch then stops by itself.

Both apps get the entitlement `com.apple.developer.healthkit` and nothing else.

## Consequences

- A second question within a minute can be answered at once, because the readings still arrive.
- The app saves no workout and no reading. watchOS itself keeps the heart rate samples of the session in Health, as it always does.
- **The rings.** Fitness shows no workout. Apple's support [says](https://developer.apple.com/forums/thread/780220) that a session that is not saved should not change the rings; developers in the same place saw that it did. Expect up to about a minute of exercise and a few calories for each measurement until the check below shows more. While it measures, watchOS shows its small workout sign, and the app may come to the front.
- When another app starts a workout during our minute, ours ends and the answer is an error. The run is not disturbed.
- A missing permission on the watch does not make the next question "not ready": only a new measurement can show that it was given since then.
- The button on the phone now says "Stop" during a recording too, because the same state covers both.
- `xcodebuild` must not get `-sdk iphoneos` any more: it would build the watch app for the phone too. Building needs the watchOS platform of Xcode.

**The free account is not settled.** Apple's tables tick HealthKit for the free "Apple Developer" column, for [iOS](https://developer.apple.com/help/account/reference/supported-capabilities-ios) and [watchOS](https://developer.apple.com/help/account/reference/supported-capabilities-watchos). People report both: signed and running, and refused by Xcode for a personal team. If Xcode refuses, the whole phone app cannot be signed, not only the watch part. So this branch must not replace the installed app before signing has worked once. The watch app is a third App ID; a free account gets 10 in 7 days.

**VERIFY** on the phone and the watch (steps in `README.md`):

- Xcode signs both apps with the free team.
- `startWatchApp` works with the phone app in the background, and with the phone locked.
- The first message arrives right after the start, and how many seconds the first reading takes.
- A run in Apple's Workout app goes on, and is answered from the store.
- What the rings show after ten measurements.

The rules above are tested in `CMGCore`. The parts that need HealthKit or WatchConnectivity have no tests.

Not chosen:

- **Mirroring the workout session to the phone.** Apple [confirmed](https://developer.apple.com/forums/thread/804276) that it breaks on iOS 26 for sessions that the phone starts, and WatchConnectivity is needed anyway to know if the watch app is installed.
- **Reading Health on the phone.** It is closed while the phone is locked, and its values can be many minutes old.
- **A session that always runs.** It costs the battery and ends every other workout.
- **A push to the watch.** It needs a paid account.
