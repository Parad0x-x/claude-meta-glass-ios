# 0058. Keep stopping a camera that does not confirm

- Date: 2026-12-24
- Status: Accepted

## Context

After a look the app waits until the glasses confirm that the camera is off ([ADR 0054](0054-opt-in-bluetooth-camera.md)). It waited two seconds, asked once more and then forgot the session. A slower stop lost a good recording and hid the real reason, such as hot glasses. The camera could also stay on, with nothing in the app asking it to stop.

## Decision

We will wait five seconds, the time [Meta's CameraAccess sample](https://github.com/meta/meta-wearables-dat-ios/blob/main/samples/CameraAccess/CameraAccess/ViewModels/CameraViewModel.swift) waits. A recording that failed keeps its own reason. A good recording without a confirmation becomes `timeout`, because the glasses would not play the answer. The app then repeats the stop every five seconds until it is confirmed, and starts no other recording before that. A session that never started has nothing to confirm.

A status check that fails during a recording does not change whether the camera is allowed. The Settings check decodes in software, because iOS takes the hardware decoder away while the phone is locked, and it ends when the Settings sheet closes.

## Consequences

This replaces the two seconds in ADR 0054. Pressing stop can take up to five seconds when the glasses are slow. If they never confirm, the camera stays unavailable until the app starts again, and Settings asks the user to look at the camera light. Test on real glasses how long a stop takes.
