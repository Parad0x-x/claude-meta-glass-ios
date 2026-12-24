# 0054. Opt in to the glasses camera over Bluetooth Classic

- Date: 2026-12-24
- Status: Accepted

## Context

The owner signs with a free Apple account and reaches the PC over a private network. The Wi-Fi path in D11 needs paid capabilities and can take the phone off its network. [Meta's Bluetooth Classic guidance](https://github.com/meta/meta-wearables-dat-ios/issues/376) gives us a development path. The gateway asks for a short stream (ADR 0053). A separate photo call can fail with the microphone active.

## Decision

We will pin [Meta Wearables DAT for iOS 1.2.0](https://github.com/meta/meta-wearables-dat-ios/tree/1.2.0) in CMGGlasses. Use the CameraAccess callback and Bluetooth settings with `external-accessory` and `com.meta.ar.wearable`. Omit Wi-Fi capabilities. This replaces D11. The hosted test bundle alone adds MWDATMockDevice so the SDK sees the app's Info.plist.

Leave the camera off by default. Configure once on opt-in, with analytics and crash reporting disabled. Use Developer Mode with ID 0 and no credentials. [Meta Wearables Developer Terms](https://wearables.developer.meta.com/terms) and the [Acceptable Use Policy](https://wearables.developer.meta.com/acceptable-use-policy) apply when using the toolkit. Since 9 December 2026, [verification](https://wearables.developer.meta.com/docs/develop/verification/) and a linked test account are required.

Use medium H.265 at 15 fps for both pictures and clips, including while locked. This replaces D7 and the plan's warm stream. Stop the camera and session after every look because the glasses silence app audio while streaming. The Settings check takes exclusive audio ownership and decodes only its first picture with VideoToolbox. It sends and saves nothing.

## Consequences

The caller sets the recording deadline. Even after cancellation the app waits up to two seconds for both stop acknowledgements. If one never arrives it repeats the stop request, discards the recording and surfaces a warning in Settings. A missing acknowledgement leaves the hardware state uncertain.

Bluetooth has less bandwidth. Test the second start, audio recovery, a locked phone and readability on real glasses. Tailscale should suffice for the gateway, including on mobile data, which still needs a test. Switching off prevents new use and stops a capture. The SDK has no unconfigure call, so the next launch skips setup entirely.
