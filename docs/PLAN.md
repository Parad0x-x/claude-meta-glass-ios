> **Note (4 December 2026).** This is a copy of the original plan. The plan uses the working name **Lookout**. The project is now called **Claude Meta Glass**. The name mapping is in [`decisions.md`](decisions.md). Every difference from this plan is an ADR in [`adr/`](adr/README.md); this replaces the rule in "Rules for all work" to record deviations in `docs/decisions.md`.

> **Fix11 correction (24 December 2026).** [ADR 0054](adr/0054-opt-in-bluetooth-camera.md) replaces the original Wi-Fi and account assumptions below. The camera uses Bluetooth Classic. A private gateway over Tailscale should work, with mobile data still untested. Since 9 December 2026, [Developer Mode requires a verified developer account and a linked test account](https://wearables.developer.meta.com/docs/develop/verification/).

# Claude on Ray-Ban Meta Glasses: Project Plan

Dec 2, 2026 · Emad Mokhtar

## Summary

Build a personal iPhone app that lets you talk to Claude through your Ray-Ban Meta glasses. In a second step, Claude can also see through the glasses camera. The working name in this plan is **Lookout**. You can rename it.

The system has two programs:

- **Lookout iOS app** (Swift). It listens through the glasses microphone, turns speech into text, plays the answer in the glasses speakers, and takes photos with the glasses camera.
- **Lookout gateway** (Go). A small server that holds the Claude API (application programming interface) key, keeps the conversation history, and calls Claude.

Build order, as we agreed:

1. **Voice first.** Trigger, speak, hear the answer. This part does not need Meta's toolkit. For audio, the glasses work as a normal Bluetooth headset.
2. **Camera second.** Take a photo with the glasses and send it to Claude with your question. This part needs Meta's Wearables Device Access Toolkit, called DAT in this plan. It is an SDK (software development kit, a set of libraries).

What this plan does not include:

- **A true "Hey Claude" wake phrase on the glasses.** The hardware does not support custom wake words. The plan gives three replacements: a trigger on the phone, a tap on the glasses, and later a software wake phrase or "Hey Meta, open the Lookout app".
- **App Store release.** This is a personal build installed from Xcode. Several toolkit features we use are marked experimental and cannot be published.
- **Android, and the Meta Ray-Ban Display model.** Only iPhone and camera glasses.

Items marked **VERIFY** are things I could not confirm from documentation. They must be tested on your real hardware early, because the design depends on them.

## Decisions to review

I made the choices below so that the plan is complete. Change any of them before you approve.

| # | Topic | My choice | Reason | Alternative |
| --- | --- | --- | --- | --- |
| D1 | Code split | Two repos: `lookout-ios` (Swift) and `lookout-gateway` (Go) | Different languages, tools and release steps. The API key stays off the phone. You can change the model or the prompt without reinstalling the app. | One repo, and the app calls Claude directly with the key in the Keychain. Faster to start, but every change needs a new app build. |
| D2 | Project name | Lookout | "Claude" is Anthropic's product name, so your own app should have its own name. A distinct name also helps later if you use "Hey Meta, open the ... app". | Any name you like. It is used in repo names, the bundle ID and the URL scheme. |
| D3 | Speech to text | Apple's Speech framework (`SFSpeechRecognizer`) on the phone | Free, low delay, no extra service, many languages. | The toolkit's own Speech module (experimental). A cloud service. Apple's newer `SpeechAnalyzer` API. |
| D4 | Text to speech | Apple's `AVSpeechSynthesizer` | Free, no network delay, plays through the current audio route. | A cloud voice with better sound, added later behind the same interface. |
| D5 | First trigger | A button in the app, plus an App Intent (an action that iOS can start from the Action Button, Shortcuts or Siri) | These work without any unknown behaviour. | Tap on the glasses. It is tested in Milestone 4 because I could not confirm it works. |
| D6 | Claude model | `claude-sonnet-5-5`, set in the gateway configuration | Good quality with vision. | `claude-haiku-5-5` for a faster first word. You switch with one environment variable. |
| D7 | Photo method | Take the photo from a short camera stream (`stream.capturePhoto`) | This is the non-experimental photo API in the toolkit. | `camera.photo`: standalone, higher quality, experimental. Kept as a second implementation. |
| D8 | Who decides to take a photo | First a simple rule in the app (Milestone 5). Then Claude decides, with a tool named `capture_photo` (Milestone 6). | The rule proves the hardware path fast. The tool gives the natural behaviour: you ask, Claude looks when it needs to. | Only the rule. Or a separate "photo" trigger. |
| D9 | Conversation memory | In the gateway memory. It is dropped after 15 minutes without use. | Simple. No database for a weekend project. | Redis or a file, if you want history to survive restarts. |
| D10 | Xcode project file | Generated from a text file with XcodeGen | Claude Code edits text reliably. A hand-edited `.xcodeproj` breaks easily. | Create the project by hand in Xcode once, and let Claude Code only add Swift files. |
| D11 | Camera connection | Wi-Fi, which needs the paid Apple Developer Program | It is Meta's default path and has more bandwidth. The audio already uses Bluetooth, so a camera on Wi-Fi disturbs it less. | Bluetooth Classic. It works with a free Apple account, and the phone stays on its normal network. It is slower and for development only. Good for a first test. |

### Questions for you

- [ ] **Which language will you speak to it?** The recognizer uses one language per request. English only is simplest. English and Arabic needs a language switch in the settings.
- [ ] **Do you have a paid Apple Developer Program membership?** Voice works with a free Apple account. The recommended camera path over Wi-Fi needs it. A slower path over Bluetooth Classic works with a free account. See decision D11.
- [ ] **Which iPhone and iOS version?** The toolkit needs iOS 17.2 or later. The Action Button exists on iPhone 15 Pro and later.
- [ ] **Which glasses model?** Ray-Ban Meta Gen 1 or Gen 2. Both are camera glasses. I ask because firmware behaviour can differ.
- [ ] **Where will the gateway run?** For the Wi-Fi camera path it must be reachable from the internet over HTTPS. See Architecture, "Why the gateway must be public".
- [ ] **Does your Mac have Xcode 26.4 or later?** The toolkit's current documentation requires it.

## Architecture

```text
+-----------+   audio: Bluetooth HFP    +-------------------+   HTTPS + SSE   +-------------------+
|  Glasses  | <-----------------------> |  Lookout iOS app  | <-------------> |  Lookout gateway  |
|           |   control: Bluetooth LE   |                   |                 |  holds key,       |
| mic       | <-----------------------> | listens and       |                 |  history          |
| speakers  |   camera: Wi-Fi           | transcribes,      |                 +-------------------+
| camera    | ------------------------> | speaks the answer,|                           ^
| touchpad  |                           | runs each turn,   |                           | Messages API
+-----------+                           | captures photos   |                           v
                                        +-------------------+                 +-------------------+
                                                  ^                           |    Claude API     |
                                                  | registration,             +-------------------+
                                                  | permissions
                                                  v
                                        +-------------------+
                                        |    Meta AI app    |
                                        +-------------------+
```

The iPhone app is the centre of the system. The glasses only provide a microphone, speakers, a camera and a touchpad. No code of ours runs on the glasses.

### Components

| Component | Runs on | Job |
| --- | --- | --- |
| Lookout iOS app | Your iPhone | Trigger, audio, speech to text, text to speech, photo capture, talking to the gateway |
| Lookout gateway | A server you control | Holds the Claude API key, keeps conversation history, calls Claude, streams the answer back |
| Claude API | Anthropic | The model. Text and images in, text out. |
| Meta AI app | Your iPhone | Meta's own app. It approves our app once (registration) and grants camera permission. |
| Glasses | Your face | Microphone, speakers, camera, touchpad |

### Connections

| Link | Technology | Used for | First needed |
| --- | --- | --- | --- |
| Glasses and app, audio | Bluetooth HFP (Hands-Free Profile, the Bluetooth mode made for phone calls). iOS handles it through `AVAudioSession`. | Microphone in, speech out | Milestone 2 |
| Glasses and app, control | Bluetooth LE (Low Energy), through DAT | Session start, device state | Milestone 5 |
| Glasses to app, camera | A Wi-Fi network that the glasses create and the phone joins, through DAT | Video frames and photos | Milestone 5 |
| App and Meta AI app | A URL scheme callback (`lookout://`). iOS opens our app again with this address. | Registration, camera permission | Milestone 5 |
| App and gateway | HTTPS request. The answer comes as SSE (server-sent events: the server sends small pieces over one open connection). | One conversation turn | Milestone 3 |
| Gateway and Claude | HTTPS, Messages API with `"stream": true` | The model call | Milestone 1 |

### Voice turn, step by step

1. A trigger fires (button, Action Button, or tap).
2. The app activates the audio session and plays a short "listening" sound in the glasses.
3. The app records from the glasses microphone. The recognizer returns partial text while you speak.
4. About 1.2 seconds of silence ends your sentence.
5. The app sends the text to the gateway: `POST /v1/turns`.
6. The gateway adds the text to the session history and calls Claude with streaming on.
7. The gateway forwards each piece of text to the app as an SSE `delta` event.
8. The app cuts the text into sentences and speaks each sentence as soon as it is complete.
9. After the last sentence, the app listens again for 6 seconds for a follow-up question. If you say nothing, it goes back to idle.

### Photo turn, step by step

This is the Milestone 6 design, where Claude decides when to look.

1. Steps 1 to 6 are the same. The gateway also tells Claude that a tool named `capture_photo` exists.
2. Claude decides that it must see. It answers with a tool call, not with text.
3. The gateway sends a `tool_request` event to the app and closes this stream.
4. The app says "Looking". It starts the glasses camera, takes one photo, and stops the camera.
5. The app makes the photo smaller and sends it: `POST /v1/turns/{turn_id}/tool-results`.
6. The gateway gives the photo to Claude as the result of the tool call. Claude answers. The gateway streams the answer.
7. The app speaks the answer.

### Why the gateway must be public

The toolkit documentation says that the phone joins a Wi-Fi network hosted by the glasses for camera streaming. That network has no internet. So I expect iOS to send internet traffic over mobile data during a photo. **VERIFY** this on your hardware in Milestone 5.

Two consequences follow:

- A gateway on your home network (an address like `192.168.x.x`) is not reachable at that moment. The gateway needs a public HTTPS address.
- The photo upload uses mobile data. The app must shrink the photo first.

This section applies to the Wi-Fi camera path. With the Bluetooth Classic path from decision D11, the phone stays on its normal network. A gateway on your home network then keeps working.

### Design rules

- **Every external part sits behind a Swift protocol** (an interface): trigger, transcriber, speaker, photo capturer, gateway client. Each one can be replaced or faked in tests.
- **The app keeps no conversation history.** It keeps only a session ID. The gateway keeps the history.
- **The Claude API key exists only on the gateway.** The app stores only a gateway token, in the Keychain (the encrypted storage of iOS for secrets).

## Repositories

The code lives in two Git repositories inside one working folder. The folder itself is not a repository. It only holds the plan.

```text
lookout/                     working folder, open Claude Code here
├── PLAN.md                  this document, exported as Markdown
├── lookout-gateway/         repository 1, Go
└── lookout-ios/             repository 2, Swift
```

The API contract between the two is one file: `lookout-gateway/api/openapi.yaml`. The gateway repository owns it. When the contract changes, the gateway changes first, and the iOS client follows.

### Repository 1: lookout-gateway (Go)

```text
lookout-gateway/
├── cmd/gateway/main.go      start-up: read config, build dependencies, start HTTP server
├── internal/
│   ├── config/              environment variables, validation, defaults
│   ├── httpapi/             router, handlers, middleware (auth, request ID, logging, body limit)
│   ├── turn/                one conversation turn: history + Claude call + tool loop
│   ├── session/             in-memory session store with expiry
│   ├── claude/              small interface over the Anthropic Go SDK, plus a fake for tests
│   └── sse/                 helper that writes SSE events and flushes
├── api/openapi.yaml         the contract with the app
├── prompts/system.md        the system prompt, loaded at start-up
├── Dockerfile
├── Makefile                 run, test, lint, docker
├── .env.example
├── CLAUDE.md                rules for Claude Code in this repository
└── README.md
```

### Repository 2: lookout-ios (Swift)

```text
lookout-ios/
├── project.yml              XcodeGen input; the .xcodeproj is generated, not committed
├── Lookout/                 the app target (SwiftUI, the user interface framework of Apple)
│   ├── LookoutApp.swift     entry point, SDK configuration, URL callback
│   ├── Info.plist           app settings and permission texts
│   ├── Lookout.entitlements capabilities that need signing
│   ├── Views/               HomeView, SettingsView, DebugView
│   └── Intents/             StartListeningIntent (App Intents)
├── Packages/LookoutKit/     local Swift package, no user interface, unit-tested
│   ├── Package.swift
│   ├── Sources/
│   │   ├── LookoutCore/     TurnCoordinator (state machine), protocols, models
│   │   ├── LookoutAudio/    AudioSessionManager, route monitor, cue sounds
│   │   ├── LookoutSpeech/   Transcriber, Speaker, SentenceChunker
│   │   ├── LookoutGateway/  GatewayClient, SSEParser
│   │   ├── LookoutTriggers/ one type per trigger source
│   │   └── LookoutGlasses/  the only module that imports Meta's toolkit
│   └── Tests/
├── Config/                  Debug.xcconfig, Release.xcconfig, Secrets.example.xcconfig
├── CLAUDE.md
└── README.md
```

Two points about this layout:

- **Only `LookoutGlasses` imports the toolkit.** The voice milestones build and run without it. If Meta changes the SDK, one module changes.
- **`LookoutCore` imports nothing from Apple's audio or speech frameworks.** It depends only on protocols. So the state machine is tested with fakes on the Mac, with no phone and no glasses.

## Prerequisites

The voice part needs only a Mac, an iPhone, a free Apple account and a Claude API key. The camera part adds Meta's Developer Mode and, for the recommended Wi-Fi path, a paid Apple membership.

| Item | Needed for | Details |
| --- | --- | --- |
| Mac with Xcode 26.4 or later (Swift 6.3 or later) | All iOS work | These are the versions in the toolkit's current documentation. They match Meta's sample apps. |
| iPhone with iOS 17.2 or later | All iOS work | The toolkit's minimum version. |
| Apple account, free | Voice (Milestones 2 to 4) | Xcode can install the app on your own phone. The app stops working after 7 days and must be installed again. |
| Apple Developer Program, paid (99 USD per year) | Camera (Milestone 5 and later) | Camera streaming needs two capabilities: Hotspot Configuration and Access Wi-Fi Information. Meta's support confirms that a free account cannot sign them. A slower Bluetooth Classic path works with a free account. See decision D11. |
| Glasses paired in the Meta AI app | Everything | Update the glasses firmware and the Meta AI app first. |
| Developer Mode in the Meta AI app | Camera | It lets an unregistered app connect. The toolkit documentation gives the path Settings, then your glasses, then Developer Mode. Other guides say Settings, App Info, then tap the version number five times. The path depends on the app version. Developer Mode turns off after a firmware update. |
| Meta Wearables Developer Center account | Camera | Developer Mode requires verification and a linked test account. See ADR 0054. |
| Claude API key | Gateway | Create it in the Claude Console at platform.claude.com. Billing must be active. |
| Go, current stable release | Gateway |  |
| XcodeGen | iOS project file | `brew install xcodegen` |
| Docker | Gateway deployment, optional |  |
| A host with a public HTTPS address | Gateway, for the Wi-Fi camera path | For the voice part, the Mac on the same Wi-Fi is enough. |
| Mobile data on the phone | Camera | See "Why the gateway must be public". |

### Toolkit facts this plan depends on

- **Version.** The Swift package is at version 1.1.0 on 2 December 2026. Pin an exact version in `Package.swift`.
- **Package address.** `https://github.com/meta/meta-wearables-dat-ios`, added with Swift Package Manager (the dependency tool of Swift).
- **Modules we use.** `MWDATCore` (registration, devices, sessions), `MWDATCamera` (stream and photo), `MWDATMockDevice` (simulated glasses for tests).
- **Experimental modules we may use later.** Speech, Inputs, Voice Invocations, standalone photo capture. Meta marks them experimental. They work for development but cannot be published.
- **Status.** The toolkit is in developer preview. A third-party guide says that Meta does not yet support App Store publishing of toolkit apps. This does not block a personal build.

### Set up Claude Code for the toolkit

Meta ships a Claude Code plugin with the toolkit. Install it once, before the first iOS session:

```bash
claude plugin marketplace add meta/meta-wearables-dat-ios
claude plugin install mwdat-ios@mwdat-ios-marketplace
```

The plugin gives Claude Code three things:

- **Skills.** Short guides for setup, camera streaming, sessions, permissions, mock devices and debugging.
- **A documentation search server.** It uses MCP (Model Context Protocol, a standard way to connect tools to an AI assistant). Claude Code can search Meta's current documentation instead of guessing API names.
- **A mock device server.** It drives simulated glasses inside the running app. It needs Python 3.8 or later. With it, Claude Code can test camera code without your real glasses.

## iOS app design

The app is one state machine, the `TurnCoordinator`, with five replaceable parts around it: trigger, transcriber, speaker, photo capturer and gateway client.

### Interfaces

These are shapes to show the idea. They are not final code.

```swift
public protocol TriggerSource {
    var events: AsyncStream<TriggerEvent> { get }
    func start() async
    func stop()
}

public protocol Transcriber {
    // Emits partial text while the user speaks, then one final text.
    func transcribe(locale: Locale) -> AsyncThrowingStream<TranscriptUpdate, Error>
    func cancel()
}

public protocol Speaker {
    func enqueue(_ sentence: String)
    func waitUntilFinished() async
    func stopNow()
}

public protocol PhotoCapturer {
    // Returns JPEG bytes, already resized for upload.
    func capturePhoto() async throws -> Data
}

public protocol GatewayClient {
    func startTurn(_ request: TurnRequest) -> AsyncThrowingStream<TurnEvent, Error>
    func sendToolResult(_ result: ToolResult) -> AsyncThrowingStream<TurnEvent, Error>
    func resetSession(id: String) async throws
}

public enum TurnEvent {
    case turnStarted(id: String)
    case delta(String)
    case toolRequest(toolUseID: String, name: String)
    case done(TurnSummary)
    case failed(GatewayError)
}
```

### Turn state machine

Only one turn runs at a time. The states are `idle`, `listening`, `thinking`, `capturing` and `speaking`.

| State | Event | Next state | Action |
| --- | --- | --- | --- |
| idle | Trigger | listening | Activate the audio session. Play the start sound. Start the transcriber. |
| listening | Final text (1.2 s of silence) | thinking | Play a short confirm sound. Send the turn to the gateway. |
| listening | No speech for 6 s | idle | Play the end sound. |
| listening | Trigger | idle | Cancel. |
| thinking | First complete sentence arrives | speaking | Start the speaker. |
| thinking | `tool_request` for `capture_photo` | capturing | Say "Looking". Start the photo capture. |
| capturing | Photo ready | thinking | Send the photo as the tool result. |
| capturing | Capture failed | thinking | Send an error text as the tool result. Claude then answers without the photo and says why. |
| speaking | Last sentence spoken and stream finished | listening | Listen for a follow-up question, with the 6 s limit. |
| speaking | Trigger | listening | Stop the voice at once and cancel the stream. This is "barge-in" (you interrupt the answer). In armed mode your own words do it too, and they start the question (ADR 0052). |
| thinking or speaking | Error | idle | Speak one short error sentence. |
| Any | Audio interruption or route change | idle | Cancel everything. A phone call always wins. |

The coordinator records four times for every turn: trigger, end of speech, first text from the gateway, first sound. The Home screen shows them. Without these numbers you cannot improve the delay.

### Audio session

- **Configuration.** Category `.playAndRecord` with the option that allows Bluetooth HFP. In current SDKs the option is named `.allowBluetoothHFP`. In older SDKs it is `.allowBluetooth`. Check Apple's current documentation.
- **Mode.** Start with `.default`. Then test `.voiceChat`, which adds echo cancelling. **VERIFY** which one gives better recognition with the glasses microphone.
- **Check the route.** After activation, `currentRoute.inputs` must contain a port of type `.bluetoothHFP`. If not, the glasses are not the microphone. Show this on the Home screen. Use `setPreferredInput` when several inputs exist.
- **Sample rate.** HFP delivers 8 or 16 kHz. Do not write a fixed rate in the code. Read the format from the input node.
- **Recording.** `AVAudioEngine` with a tap on the input node. The buffers go to the recognizer.
- **Sounds.** The start, confirm and end sounds play through the same engine, so they use the same route.
- **Interruptions.** Observe `AVAudioSession.interruptionNotification` and `routeChangeNotification`. Folding the glasses changes the route.

**Order with the camera.** Meta documents the same audio recipe on its "Microphones and speakers" page. It also says that the glasses microphone must be fully configured before a camera stream starts. So the app activates the audio session first and starts the camera second. Meta's `CameraAccess` sample has a reference implementation in `AudioInputHandler.swift`.

The session has two lifetime modes, chosen in Settings:

- **On demand (default).** The session is active only during a turn. Music keeps its normal quality between turns. Battery use is low. The trigger cannot depend on the microphone.
- **Armed.** The session stays active while the app is in the background. This needs the `audio` background mode. It is required for a wake phrase, and probably for a trigger that arrives while the phone is locked. Music quality drops, because HFP is a low-quality audio mode. Battery use is higher.

**VERIFY:** iOS does not normally let an app start recording from the background. So a trigger with a locked phone probably needs armed mode. Test this in Milestone 4.

### Speech to text

- **API.** `SFSpeechRecognizer` with `SFSpeechAudioBufferRecognitionRequest`. Set `shouldReportPartialResults = true` and `addsPunctuation = true`.
- **On device.** When `supportsOnDeviceRecognition` is true, set `requiresOnDeviceRecognition = true`. Your speech then stays on the phone and needs no network.
- **End of speech.** Each partial result restarts a timer. When the text does not change for 1.2 s, the app treats it as final. The longest allowed sentence is 30 s. Both values are settings.
- **Language.** One recognizer has one language. The setting chooses it.
- **Permissions.** Microphone and speech recognition. Ask for both on first use, with a clear text.

### Text to speech

- **API.** `AVSpeechSynthesizer`. It plays through the active audio session, so the voice comes out of the glasses.
- **Sentence chunker.** It collects the text pieces. It emits a sentence at `.`, `?`, `!`, the Arabic question mark, or a line break, when at least 12 characters are collected. It emits the rest when the stream ends.
- **Cleaning.** Remove `*`, `#` and backticks before speaking. The system prompt forbids Markdown, but the app should not trust that.
- **Barge-in.** `stopSpeaking(at: .immediate)`.
- **Settings.** Voice and speaking rate, per language.

### Triggers

| # | Trigger | How it works | Certainty | Milestone |
| --- | --- | --- | --- | --- |
| T1 | Button in the app | A SwiftUI button on the Home screen | Certain | 3 |
| T2 | App Intent `StartListeningIntent` | iOS can start it from the Action Button, Shortcuts, Back Tap or a Siri phrase | Works when the app is open. Locked-phone behaviour: **VERIFY** | 4 |
| T3 | Tap on the glasses, as a media button | `MPRemoteCommandCenter` (the iOS API for headset and lock-screen media buttons), `togglePlayPauseCommand` | **VERIFY.** iOS sends media buttons only to the app that is "Now Playing". In call mode, a headset may send call buttons, not media buttons. | 4 |
| T4 | Toolkit Inputs module | Touchpad and button events from the glasses, through DAT | Experimental. The documentation says it needs approval in the Developer Center. **VERIFY** whether Developer Mode is enough. | After 5 |
| T5 | "Hey Meta, open the Lookout app" | Toolkit Voice Invocations. Meta AI hears the phrase and tells our app. | Experimental. Needs a registered app with approval. Developer Mode alone is not enough. Developers currently report failures. | Stretch |
| T6 | Software wake phrase "Hey Claude" | Armed mode, continuous on-device recognition, search for the phrase in the partial text | Possible, but it costs battery and can trigger by mistake | Stretch |

One known conflict: the toolkit documentation says a single touchpad tap pauses an active camera stream, and a second tap resumes it. So do not use a tap as trigger while the camera is streaming.

### Glasses camera

All calls below are in `LookoutGlasses`. The names come from the toolkit's current documentation. Claude Code must confirm them with the plugin's documentation search before writing code.

1. **At app start.** Call `Wearables.configure()` once.
2. **URL callback.** In `.onOpenURL`, forward the URL to `Wearables.shared.handleUrl(_:)` only when it has the query item `metaWearablesAction`.
3. **Registration, once.** `startRegistration()` opens the Meta AI app. You approve. Meta AI opens our app again. Observe `registrationStateStream()`.
4. **Camera permission, once.** `checkPermissionStatus(.camera)` asks silently. `requestPermission(.camera)` opens Meta AI, where you choose "allow once" or "allow always".
5. **Audio first.** The audio session with the glasses microphone must be active before the camera stream starts.
6. **Device session.** `createSession(deviceSelector:)` with an `AutoDeviceSelector`. Subscribe to `stateStream()` first, then call `start()`, then wait for `.started`.
7. **Camera.** `addCamera(config:)` with a `StreamConfiguration`. Use the `.raw` codec, `.high` resolution and the lowest frame rate, 2 frames per second. We need one picture, not video.
8. **Listen.** Subscribe to `photoDataPublisher`, `statePublisher` and `errorPublisher`. Keep the listener tokens alive. Do not keep video frames. Meta's support says that holding frames can stop the stream.
9. **Capture.** `stream.start()`, wait for `.streaming`, then `stream.capturePhoto(format: .jpeg)`. A result of `false` means the request was not sent. Retry once. A result of `true` means only that the request was sent. Do not send a second request while you wait.
10. **Keep the stream.** Leave the camera and the stream running while the conversation is active. Stop both after 60 seconds with no photo turn. Meta's support said that in SDK 1.0.0 a stream can fail to start again after a stop. **VERIFY** this in the pinned version.
11. **Time limit.** 10 seconds for one photo. After that, throw a timeout error. The SDK has its own limit of 30 seconds, and then reports `.photoCaptureFailed`.

More rules for this module:

- **Errors to speak.** The stream reports typed errors such as permission denied, device not connected, hinges closed, device too hot, battery low and capture failed. Each one maps to one short spoken sentence.
- **Photo size.** One developer reports JPEG photos of 1440 x 1080 pixels, about 265 KB, in 1.1 to 1.6 seconds from this call on SDK 1.0.0. That size needs no change. Rule: when the longest side is above 1568 pixels, resize to 1568. Claude counts image cost in blocks of 28 x 28 pixels, so a 1440 x 1080 photo costs about 2,000 input tokens.
- **VERIFY capture with an active microphone.** On SDK 0.8.0, photo capture failed while the glasses microphone was active. On SDK 1.0.0, one developer reports that it works. Test this first in Milestone 5. The fallback: release the glasses microphone before the capture, and take it again for the answer.
- **About `camera.photo`.** Meta's support says this experimental call is for photo-only use. It is refused while a stream runs on the same camera. Use it only when stream photos are not good enough, and then without a stream.
- **VERIFY background capture.** Meta's sample ends the camera session when the app goes to the background. A photo with a locked phone may fail. Test it in Milestone 5.

### Info.plist and capabilities

| Phase | Key or capability | Value or purpose |
| --- | --- | --- |
| Voice | `NSMicrophoneUsageDescription` | Text shown when iOS asks for the microphone |
| Voice | `NSSpeechRecognitionUsageDescription` | Text shown when iOS asks for speech recognition |
| Voice | `UIBackgroundModes` | `audio` |
| Voice, development only | `NSAppTransportSecurity` with `NSAllowsLocalNetworking` | Lets the app call a plain `http://` gateway on your local network |
| Camera | `CFBundleURLTypes` | URL scheme `lookout` |
| Camera | `MWDAT` dictionary | `AppLinkURLScheme` = `lookout://`. `MetaAppID` = `0` in Developer Mode. |
| Camera | `UIBackgroundModes` | Add `processing`, `bluetooth-central`, `bluetooth-peripheral` |
| Camera | `NSBluetoothAlwaysUsageDescription` | Text for the Bluetooth permission |
| Camera | `NSLocalNetworkUsageDescription` and `NSBonjourServices` with `_bonjour._tcp` | Needed for the camera stream over Wi-Fi |
| Camera | Capability Hotspot Configuration | Lets the phone join the glasses' Wi-Fi network |
| Camera | Capability Access Wi-Fi Information | Meta's sample enables it |
| Camera, optional | `MWDAT` then `Analytics` then `OptOut` = true | Turns off Meta's analytics and crash reporting in the SDK |
| Camera over Bluetooth Classic, free account | `UIBackgroundModes` with `external-accessory`, and `UISupportedExternalAccessoryProtocols` with `com.meta.ar.wearable` | Turns on the Bluetooth Classic camera path. When these keys exist, the SDK prefers Bluetooth Classic. Remove them to use Wi-Fi. Development only. |

Meta changed these keys between SDK versions. The rule for Claude Code: copy the keys from the `CameraAccess` sample of the pinned SDK version, not from this table.

### Screens

- **Home.** Three status lines (audio route, gateway, glasses). One large talk button. The live transcript and the answer as text. The four time values of the last turn.
- **Settings.** Gateway address, gateway token, language, voice, speaking rate, silence time, follow-up time, armed mode, and "use the phone microphone when the glasses are not connected".
- **Debug (Debug builds only).** Log view, registration and permission buttons, mock device controls, "take test photo" with a preview.

## Go gateway design

The gateway is one small HTTP service with four endpoints. It turns one request from the app into one streaming call to Claude.

### Endpoints

| Method and path | Purpose | Response |
| --- | --- | --- |
| `GET /healthz` | Liveness check, no authentication | `200` with a small JSON body |
| `POST /v1/turns` | Start a turn with the user's text, and optionally a photo | SSE stream |
| `POST /v1/turns/{turn_id}/tool-results` | Continue a paused turn with the photo that Claude asked for | SSE stream |
| `DELETE /v1/sessions/{session_id}` | Forget the conversation | `204` |

Every `/v1` request carries `Authorization: Bearer <GATEWAY_TOKEN>`.

### Request bodies

`POST /v1/turns`:

```json
{
  "session_id": "0b6f7c1e-2a4d-4c59-9d0e-5a1f0e3b7c11",
  "text": "What does this label say?",
  "locale": "en-US",
  "capabilities": ["capture_photo"],
  "image": { "media_type": "image/jpeg", "data": "<base64>" }
}
```

- `image` is optional. The app sends it only when the app itself decided to take a photo (Milestone 5).
- `capabilities` lists the tools that this app version can run. The gateway offers a tool to Claude only when the app lists it (Milestone 6).

`POST /v1/turns/{turn_id}/tool-results`:

```json
{
  "tool_use_id": "toolu_01A...",
  "image": { "media_type": "image/jpeg", "data": "<base64>" },
  "error": null
}
```

When the capture failed, `image` is null and `error` holds a short text, for example "The glasses are folded."

### SSE events from the gateway

| Event | Data | Meaning |
| --- | --- | --- |
| `turn` | `{"turn_id": "..."}` | First event of every stream |
| `delta` | `{"text": "..."}` | A piece of the answer |
| `tool_request` | `{"tool_use_id": "...", "name": "capture_photo"}` | Claude wants a photo. The stream ends after the next event. |
| `paused` | `{}` | The turn waits for a tool result |
| `done` | `{"stop_reason": "end_turn", "usage": {...}, "timing_ms": {...}}` | The turn is complete |
| `error` | `{"code": "...", "message": "..."}` | The turn failed. The app maps `code` to a spoken sentence. |

The gateway also sends an SSE comment line every 15 seconds. This keeps proxies from closing a quiet connection.

Error codes: `unauthorized`, `bad_request`, `payload_too_large`, `session_busy`, `upstream_overloaded`, `upstream_error`, `timeout`.

### The call to Claude

Use the official Anthropic Go SDK, `github.com/anthropics/anthropic-sdk-go`. Claude Code must read the SDK's README for the current streaming calls. Do not write them from memory. The raw request looks like this:

```json
{
  "model": "claude-sonnet-5-5",
  "max_tokens": 400,
  "stream": true,
  "system": "<contents of prompts/system.md>",
  "tools": [
    {
      "name": "capture_photo",
      "description": "Take a photo with the camera in the user's glasses. The photo shows what the user is looking at right now. Use it when the question depends on something the user can see.",
      "input_schema": { "type": "object", "properties": {}, "required": [] }
    }
  ],
  "messages": [
    { "role": "user", "content": [ { "type": "text", "text": "What does this label say?" } ] }
  ]
}
```

The HTTP headers are `x-api-key`, `anthropic-version: 2023-06-01` and `content-type: application/json`. The SDK sets them.

How the gateway reads Claude's stream:

- A `content_block_delta` with a `text_delta` becomes one `delta` event for the app.
- A `content_block_start` of type `tool_use` gives the tool call ID and name.
- A `message_delta` with `stop_reason` equal to `tool_use` means Claude waits for the tool. The gateway stores the assistant message, sends `tool_request` and `paused`, and closes the stream.
- A `message_delta` with `stop_reason` equal to `end_turn` leads to `done`.
- An `error` event in the stream, for example `overloaded_error`, becomes an `error` event for the app.
- Unknown event types are ignored. The API documentation says new types may be added.

The photo goes back to Claude as a tool result:

```json
{
  "role": "user",
  "content": [
    {
      "type": "tool_result",
      "tool_use_id": "toolu_01A...",
      "content": [
        { "type": "image", "source": { "type": "base64", "media_type": "image/jpeg", "data": "<base64>" } }
      ]
    }
  ]
}
```

In Milestone 5, where the app sends the photo with the question, the image block and the text block go together in one normal `user` message. The image block comes first.

Do not turn on extended thinking. The first spoken word should come fast. Claude Code should check the model documentation for other parameters that change the delay.

### System prompt

First version of `prompts/system.md`:

```text
You are a voice assistant inside the user's smart glasses.
The user hears your answer. They do not read it.

- Answer in one to three short sentences, unless the user asks for more detail.
- Use plain spoken language. No Markdown, no lists, no emoji, no web addresses.
- Write numbers and units the way a person says them.
- The user's words come from speech recognition. If a word looks wrong, use the most likely meaning. If the request is unclear, ask one short question.
- Answer in the language the user speaks.
- You can call capture_photo to see what the user is looking at. Call it when the question is about something in front of them. Do not ask for permission first. Do not write any text before the call.
- When you read text from a photo, read it exactly. Explain it only if the user asks.
- If the photo is blurred or the object is not visible, say so and ask the user to look at it again.
```

### Session history

- **Storage.** A map from session ID to a list of messages, protected by a mutex (a lock that lets one goroutine in at a time). Each session has a `last_used` time.
- **Expiry.** A background goroutine removes sessions that were not used for `SESSION_TTL`. TTL means time to live: how long a value stays valid before it is discarded.
- **Size limit.** At most `MAX_HISTORY_MESSAGES`. Remove the oldest complete turns first. Never separate a tool call from its tool result. The API rejects such a history.
- **Images.** Keep only the newest photo. Replace each older image block with the text "An earlier photo was removed." Images cost many tokens.
- **One turn at a time.** A second turn for the same session, while one is running, gets `409` with code `session_busy`.
- **Failed turn.** Remove the messages of that turn, so the history stays valid.
- **Interrupted turn.** When the app closes the connection (barge-in), cancel the call to Claude through the request context. Save the text that was already sent as the assistant message. Claude then knows what the user heard.

### Configuration

| Variable | Default | Meaning |
| --- | --- | --- |
| `ANTHROPIC_API_KEY` | required | The Claude API key |
| `GATEWAY_TOKEN` | required | Long random string that the app must send |
| `CLAUDE_MODEL` | `claude-sonnet-5-5` | Model name |
| `MAX_TOKENS` | `400` | Upper limit for one answer |
| `SYSTEM_PROMPT_FILE` | `prompts/system.md` | Path of the system prompt |
| `LISTEN_ADDR` | `:8080` | Address and port |
| `SESSION_TTL` | `15m` | Idle time before a session is removed |
| `MAX_HISTORY_MESSAGES` | `40` | History size limit |
| `MAX_BODY_BYTES` | `8388608` | Largest request body, 8 MB |
| `UPSTREAM_TIMEOUT` | `60s` | Limit for one call to Claude |
| `LOG_CONTENT` | `false` | When true, logs contain the user's text. Images are never logged. |

### Security

- Compare the token in constant time (`crypto/subtle`), so that response time does not reveal the token.
- Read the API key only from the environment. Never write it to logs or to the repository.
- Enforce `MAX_BODY_BYTES` with `http.MaxBytesReader`.
- Add a simple rate limit per token, for example 30 turns per minute. It limits the cost if the token leaks.
- Terminate TLS (the encryption layer of HTTPS) in a reverse proxy or in the hosting platform. The gateway itself speaks plain HTTP.

### Logging and timing

- Use `log/slog` with JSON output.
- One log line per turn: request ID, session ID, model, input tokens, output tokens, time to first token, total time, stop reason.
- Send the same timing values to the app in the `done` event.
- Metrics and tracing with Prometheus or OpenTelemetry are easy to add later. They are not part of the first version.

### Running it

- **Local.** `make run`. The phone on the same Wi-Fi calls `http://<address of the Mac>:8080`.
- **Public.** A Docker image on any host. A reverse proxy such as Caddy gets the HTTPS certificate automatically.
- **Temporary public address.** A tunnel service gives your Mac a public HTTPS address without a server. Examples are Cloudflare Tunnel and Tailscale Funnel. This is enough to test the camera milestones.
- **SSE and proxies.** The response needs `Content-Type: text/event-stream` and `Cache-Control: no-cache`. The gateway flushes after every event. The proxy must not buffer the response.

Test without the app:

```bash
curl -N http://localhost:8080/v1/turns \
  -H "Authorization: Bearer $GATEWAY_TOKEN" \
  -H "Content-Type: application/json" \
  -d '{"session_id":"test-1","text":"Say hello in five words.","locale":"en-US"}'
```

## Milestones

There are eight milestones. Milestones 0 to 4 are the voice part. Milestones 5 and 6 are the camera part. Each milestone ends with a check that you do yourself on real hardware.

Order and dependencies:

- Milestone 1 (gateway) and Milestone 2 (audio proof) do not depend on each other. Two Claude Code sessions can work on them at the same time.
- Milestone 3 needs 1 and 2. Milestone 4 needs 3.
- Milestone 5 needs 3 and Developer Mode. With the Wi-Fi camera path, it also needs the paid Apple membership and a public gateway address.
- Milestone 6 needs 5.

My estimate for one weekend is Milestones 0 to 4, and a start on 5. This is a guess. The **VERIFY** items decide the real speed.

### Milestone 0: Setup

Goal: two empty projects that build and test.

- [ ] Create the working folder and the two Git repositories. Add `README.md`, `CLAUDE.md` and `.gitignore` to each.
- [ ] Gateway: Go module, `Makefile`, linter, a server with only `/healthz`, `Dockerfile`, `.env.example`.
- [ ] iOS: `project.yml` for XcodeGen, the app target, the `LookoutKit` package with empty modules, one passing unit test.
- [ ] iOS: build and test from the command line with `xcodebuild`, so Claude Code can check its own work.
- [ ] Install Meta's plugin in Claude Code.

Done when: `make test` passes in the gateway. `xcodebuild test` passes for `LookoutKit`. The empty app starts on your iPhone.

### Milestone 1: Gateway, text only

Goal: a text question in, a streamed answer out, with memory.

- [ ] Configuration loading with validation.
- [ ] Middleware: token check, request ID, logging, body limit.
- [ ] SSE writer with flush and the 15-second keep-alive line.
- [ ] `claude` package: one interface, the real client with the Anthropic Go SDK, and a fake.
- [ ] Session store with expiry and the size limit.
- [ ] `POST /v1/turns` for text. `DELETE /v1/sessions/{session_id}`.
- [ ] `api/openapi.yaml`.
- [ ] Unit tests with the fake. One integration test with the real API, skipped when no key is set.

Done when: the `curl` command from the gateway section prints text piece by piece. A second request with the same session ID remembers the first. A wrong token gets `401`.

### Milestone 2: Audio path proof

Goal: prove that the glasses microphone and speakers work with our app.

- [ ] `AudioSessionManager` with the configuration from the design.
- [ ] Home screen line that shows the current input and output route.
- [ ] A test button: record 5 seconds, then play it back.
- [ ] The three cue sounds.
- [ ] Microphone permission text.

Done when: with the glasses on, the Home screen shows a Bluetooth HFP route. You hear your own recorded voice in the glasses. When you fold the glasses, the status changes.

Write down: which audio mode sounded better, `.default` or `.voiceChat`.

### Milestone 3: Voice loop

Goal: ask with your voice, hear Claude in the glasses.

- [ ] `Transcriber` with `SFSpeechRecognizer` and the end-of-speech timer.
- [ ] `GatewayClient` and `SSEParser`, using `URLSession` byte streams.
- [ ] `SentenceChunker` and `Speaker`.
- [ ] `TurnCoordinator` with all states except `capturing`.
- [ ] Home screen: talk button, live transcript, answer text, the four time values.
- [ ] Settings screen: gateway address, token (stored in the Keychain), language.
- [ ] Unit tests for the chunker, the SSE parser and the state machine, all with fakes.

Done when:

- You press the button, ask a question, and hear the answer in the glasses.
- A follow-up question works without pressing again.
- Pressing the button during the answer stops the voice at once.
- With the network off, you hear a short error sentence.
- You have measured the time from end of speech to first sound. The target is under 3 seconds.

### Milestone 4: Hands-free trigger and background

Goal: use it with the phone in your pocket.

- [ ] `StartListeningIntent` (trigger T2). Assign it to the Action Button or a Shortcut.
- [ ] Armed mode with the `audio` background mode.
- [ ] `RemoteCommandTrigger` (trigger T3) and a test with a tap on the glasses.
- [ ] Handling of interruptions and route changes.
- [ ] A results table in the iOS `README.md`: each trigger, phone unlocked and locked, works or not.

Done when: at least one trigger starts a turn while the phone is locked. A phone call during a turn does not break the app. The results table is filled.

### Milestone 5: Glasses SDK and first photo

Goal: a photo from the glasses reaches Claude.

- [ ] Add the toolkit as a package dependency with an exact version.
- [ ] Copy the `Info.plist` keys and the entitlements from the `CameraAccess` sample of that version.
- [ ] `Wearables.configure()`, the URL callback, registration and camera permission, with buttons on the Debug screen.
- [ ] `PhotoCapturer` with the stream method, the 10-second limit and the error mapping.
- [ ] Tests with `MWDATMockDevice`: success, permission denied, device not connected, timeout.
- [ ] Debug screen: "take test photo" with a preview and the capture time.
- [ ] Photo resize and JPEG encoding.
- [ ] Gateway: accept the optional `image` field in `POST /v1/turns`.
- [ ] App: a simple phrase rule. When the text contains a phrase such as "look at", "read this" or "what is this", the app takes a photo first and sends it with the question.

Done when: a test photo from the real glasses appears on the Debug screen. You look at a product label, say "Read this", and hear the text.

Write down the five **VERIFY** results: Does the upload go over mobile data? Does capture work with a locked phone? Is small text readable in the photo? Does capture work while the glasses microphone is active? Does a second photo work after the camera was stopped?

### Milestone 6: Claude decides when to look

Goal: you ask normally, and Claude takes a photo only when it needs one.

- [ ] Gateway: the `capture_photo` tool, offered only when the app lists the capability.
- [ ] Gateway: pause on a tool call, `POST /v1/turns/{turn_id}/tool-results`, resume.
- [ ] Gateway: the history rules for tool calls and images.
- [ ] App: send `capabilities`, add the `capturing` state, send the tool result or the error.
- [ ] App: move the phrase rule behind a setting, off by default.

Done when:

- "What is the capital of France?" gives an answer with no photo.
- "What is this in front of me?" takes a photo and gives an answer.
- With the glasses folded, Claude says that it cannot see, and why.
- After a photo, "And what colour is it?" is answered with no new photo.

### Milestone 7: Improvements

These are independent. Pick what you miss most after using it for a few days.

- [ ] Compare `claude-haiku-5-5` and `claude-sonnet-5-5` for delay and answer quality.
- [ ] Trigger T4: the toolkit Inputs module.
- [ ] Trigger T6: the software wake phrase "Hey Claude".
- [ ] Trigger T5: register the app in the Wearables Developer Center and test "Hey Meta, open the Lookout app".
- [ ] A better voice through a cloud text-to-speech service.
- [ ] The experimental `camera.photo` capture for higher quality.
- [ ] A spoken command "new conversation" that resets the session.

## Install and run guide

These are the steps you will follow when the code exists. Claude Code should copy them into each `README.md` and keep them correct.

### 1. Start the gateway on the Mac

```bash
cd lookout-gateway
cp .env.example .env
openssl rand -hex 32          # prints a random value for GATEWAY_TOKEN
# edit .env: set ANTHROPIC_API_KEY and GATEWAY_TOKEN
make run
curl http://localhost:8080/healthz
```

### 2. Build and install the app

```bash
cd lookout-ios
brew install xcodegen
cp Config/Secrets.example.xcconfig Config/Secrets.xcconfig
# edit Secrets.xcconfig: set DEVELOPMENT_TEAM and the bundle ID
xcodegen generate
open Lookout.xcodeproj
```

Then, in Xcode:

1. Connect the iPhone with a cable. Choose it as the run destination.
2. Under Signing and Capabilities, choose your team.
3. Press Run.

The first time, the iPhone needs two settings:

- **Developer Mode of iOS.** Settings, Privacy and Security, Developer Mode. iOS asks for a restart. This is a different switch from Meta's Developer Mode.
- **Trust the developer.** With a free account: Settings, General, VPN and Device Management, then trust your Apple account.

### 3. Connect the app to the gateway

1. On the Mac, run `ipconfig getifaddr en0`. It prints the Mac's address on the Wi-Fi network.
2. In the app, open Settings. Enter `http://<that address>:8080` and the gateway token.
3. The Home screen shows "gateway: reachable".

### 4. Use the glasses for voice

1. Pair the glasses with the iPhone in the normal way, if not done already.
2. Put the glasses on. Folded glasses disconnect.
3. Open the app. The Home screen shows the audio route. It must name the glasses.
4. Press the talk button and speak.

### 5. Add the camera part

These steps are for the Wi-Fi camera path. For the Bluetooth Classic path, skip steps 1, 2 and 4, and add the two keys from the last row of the Info.plist table.

1. Join the Apple Developer Program. Choose the paid team in Xcode.
2. Check that the two capabilities are present: Hotspot Configuration and Access Wi-Fi Information. Build and install again.
3. In the Meta AI app, update the glasses firmware. Then turn on Developer Mode.
4. Give the gateway a public HTTPS address. Enter the new address in the app's Settings.
5. In the app, open Debug and press Register. The Meta AI app opens. Approve. iOS returns to our app.
6. Press "Request camera permission". In the Meta AI app, choose "allow always".
7. Press "Take test photo". The first time, iOS asks for Local Network access and asks to join the glasses' Wi-Fi network. Allow both.

### 6. After updates

- After a glasses firmware update, turn on Meta's Developer Mode again.
- With a free Apple account, install the app again every 7 days.
- When you update the toolkit version, compare the `Info.plist` keys with the new `CameraAccess` sample.

### Problems and fixes

| What you see | Likely cause | Fix |
| --- | --- | --- |
| The route shows the iPhone microphone | The glasses are folded or not connected | Open and wear the glasses. Check Bluetooth in iOS Settings. |
| The app cannot reach the gateway | Wrong address, or the phone is on another network | Check the address. For local use, phone and Mac must be on the same Wi-Fi. |
| The gateway answers `401` | The tokens do not match | Copy the token again. |
| The answer arrives all at once | A proxy buffers the stream | Turn off response buffering in the proxy. |
| Registration never finishes | The URL scheme in `CFBundleURLTypes` differs from `MWDAT`, `AppLinkURLScheme`. Or no internet. | Make both values the same. Registration needs internet. |
| The stream stays in `waitingForDevice` | Meta's Developer Mode is off, or the Wi-Fi capabilities are missing | Turn on Developer Mode. Check the two capabilities and the paid team. |
| The camera stream is paused | A tap on the touchpad pauses a stream | Tap once more to resume. |
| A photo turn fails only away from home | The gateway is not public, or mobile data is off | Use the public address. Turn on mobile data. |

## Testing

Testing has three levels. Most logic is tested on the Mac with no devices. Only the last level needs the glasses.

| Level | What it covers | Where it runs | Tools |
| --- | --- | --- | --- |
| Unit | Sentence chunker, SSE parser, state machine, session store, history rules, configuration | Mac | `go test -race`, `xcodebuild test` |
| Simulated glasses | Registration, permission, photo capture, capture errors | iPhone or simulator, no glasses | `MWDATMockDevice`, and the mock device server from Meta's plugin |
| Real hardware | Audio route, triggers, delay, photo quality, battery | iPhone and glasses | The manual checklist below |

The iOS Simulator has no Bluetooth audio. Every audio route test needs the real phone.

### Gateway tests

- A fake Claude client that replays a recorded list of stream events. Three recordings: text only, a tool call, an error in the middle of the stream.
- Table-driven tests (one test function, many input rows) for the history rules. A tool call is never separated from its result. Only the newest image stays.
- HTTP tests with `httptest`: token check, body limit, SSE format, `session_busy`, and "client disconnect cancels the call to Claude".

### iOS tests

- **State machine.** Each row of the transition table is one test.
- **Sentence chunker.** Abbreviations such as "e.g.", decimal numbers such as "3.5", text with no end mark, the Arabic question mark, one very long sentence.
- **SSE parser.** An event split over two network chunks, data on several lines, comment lines, unknown event names.
- **Photo capturer.** With the mock device: success, permission denied, device not connected, time limit reached.

### Delay targets

These are targets, not measurements. The app shows the real values after every turn.

| Step | Target |
| --- | --- |
| Detecting the end of speech | 1.2 s, the silence timer |
| From request to first text from the gateway | Under 1.0 s |
| From first text to first sound | Under 0.8 s |
| Total, from end of speech to first sound | Under 3 s |
| Photo, from camera start to photo ready | Unknown. Measure in Milestone 5. |

### Manual checklist on real hardware

- [ ] A turn in a quiet room.
- [ ] A turn outside, with wind or traffic noise.
- [ ] A turn while music plays in the glasses.
- [ ] An incoming phone call while the app listens, and while it speaks.
- [ ] Folding the glasses in the middle of a turn.
- [ ] A turn with the phone locked in a pocket.
- [ ] A turn after 30 minutes without use.
- [ ] A turn with no network, and with a weak network.
- [ ] A photo of printed text at arm's length.
- [ ] A photo of small text, of a screen, and in low light.
- [ ] Battery used by the phone and by the glasses in one hour of armed mode.

## Risks and unknowns

The largest risks are the hands-free trigger and the photo delay. Both are tested early, and each has a fallback.

| # | Risk | Effect | Tested in | Fallback |
| --- | --- | --- | --- | --- |
| R1 | A tap on the glasses does not reach the app as a media button | No tap trigger | Milestone 4 | Action Button (T2). Then the Inputs module (T4) or the wake phrase (T6). |
| R2 | iOS refuses to start recording while the phone is locked | No turn with a locked phone in on-demand mode | Milestone 4 | Armed mode, where the audio session is already active |
| R3 | The glasses microphone in call mode is too weak for good recognition, for example in wind | Wrong text, wrong answers | Milestones 2 and 3 | The `.voiceChat` mode. The toolkit's Speech module. A cloud speech service. |
| R4 | The photo takes several seconds, because the phone must join the glasses' Wi-Fi | A long silence before the answer | Milestone 5 | Keep the device session open between photos. Say "Looking". Use a lower resolution. |
| R5 | A photo from the stream is too small to read small text | Reading tasks fail | Milestone 5 | The experimental `camera.photo` capture |
| R6 | Photo capture fails when the app is in the background | Photo turns need an unlocked phone | Milestone 5 | Study how Meta's sample keeps recording in the background. If it cannot work, say "Please unlock your phone". |
| R7 | The phone has no internet while it is on the glasses' Wi-Fi, and mobile data is off | The photo cannot be sent | Milestone 5 | Stop the camera first, wait for the normal network, then send. This adds delay. |
| R8 | The toolkit is a developer preview. Names and required keys change. | The build breaks after an update | Always | Pin the version. Keep the toolkit in one module. Read the changelog before an update. |
| R9 | The gateway token leaks | Another person spends your API budget | Always | Rate limit. Change the token. Set a spending limit in the Claude Console. |
| R10 | Armed mode uses much battery on the phone and the glasses | Shorter use per day | Milestone 4 | On-demand mode as default |
| R11 | Your Mac cannot run Xcode 26.4 | No iOS build with the toolkit | Before Milestone 0 | Voice milestones may build with an older Xcode. The camera part needs the current one. |
| R12 | The camera and the glasses microphone disturb each other, because both use the Bluetooth link | Photo capture fails or is slow while the app listens | Milestone 5 | Release the glasses microphone before the capture. Or use the phone microphone for photo turns. Prefer the Wi-Fi camera path. |
| R13 | The camera stream does not start again after a stop, as reported for SDK 1.0.0 | The second photo of a conversation fails | Milestone 5 | Keep the stream running during a conversation. Create a new device session when a restart fails. |

### Rules outside the code

- **Meta's terms.** By using the toolkit you accept the Meta Wearables Developer Terms and the Acceptable Use Policy. Read both before Milestone 5.
- **Other people in photos.** The camera also captures people near you. The gateway never logs images. The app does not save photos, except the last one on the Debug screen in Debug builds.
- **Cost.** Every turn costs API tokens. A turn with a photo costs more. Small photos and the history rules keep the cost low.

One limit of the model: Claude does not name people from their face in a photo. It can describe what it sees.

## Instructions for Claude Code

This section is written for Claude Code. It says how to work with this plan.

### How to use the plan

1. Save this document as `PLAN.md` in the working folder `lookout/`.
2. Start Claude Code in `lookout/`, so that it sees both repositories.
3. Work on one milestone at a time. Stop at the end of each milestone and wait for the human check.

### Rules for all work

- **Read first.** Read the milestone and the design section it refers to before writing code.
- **Do not write SDK calls from memory.** For Meta's toolkit, search the documentation through the `mwdat-ios` plugin. For the Anthropic Go SDK, read its README. The toolkit's API changed between versions, and this plan may already be old.
- **Keep the decisions D1 to D11.** If a decision looks wrong during the work, stop and explain. Do not change the design silently.
- **Treat every VERIFY item as unknown.** Build the smallest possible test. Ask the human to run it on the hardware. Write the result into the repository's `README.md`.
- **No secrets in Git.** `.env` and `Config/Secrets.xcconfig` are in `.gitignore` from the first commit.
- **Small commits.** One topic per commit.
- **Tests with every module.** Run them before you say that a task is done. Say clearly what you could not test, because it needs hardware.
- **Hardware steps.** When the human must test, give exact steps and the expected result for each step.
- **Record deviations.** Every difference from this plan goes into `docs/decisions.md` with one sentence of reason.

### Rules for the Go repository

- Standard library first: `net/http`, `log/slog`, `context`, `encoding/json`.
- The only required dependency is the Anthropic Go SDK.
- Pass `context.Context` through every call. A closed client connection must cancel the call to Claude.
- Wrap errors with `%w`. No global variables for state.
- Run `go vet`, the linter and `go test -race` before each commit.

### Rules for the iOS repository

- Swift 6 language mode with strict concurrency checks.
- `async`/`await` and `AsyncStream`. User interface code on `@MainActor`.
- No force unwrap (`!`) outside tests.
- Only `LookoutGlasses` imports Meta's toolkit. Only `LookoutAudio` and `LookoutSpeech` import Apple's audio and speech frameworks.
- The Xcode project file is generated by XcodeGen. Edit `project.yml`, never the `.xcodeproj`.
- Build and test from the command line with `xcodebuild`, so that you can check your own work.

### First prompts

Prompt for Milestone 0:

```text
Read PLAN.md completely. Then do Milestone 0 only.
Create the two repositories as described in "Repositories".
Follow "Instructions for Claude Code".
Before you write files, show me the list of files you will create and any question you have.
Stop when the "Done when" check of Milestone 0 passes.
Then tell me which parts I must check on my iPhone.
```

Prompt for Milestone 1:

```text
Do Milestone 1 from PLAN.md in lookout-gateway.
Read the README of the Anthropic Go SDK first and use its current streaming calls.
Write the tests with the fake Claude client before the handlers.
At the end, give me the exact curl commands for the "Done when" check.
```

Prompt for Milestone 2. It can run at the same time as Milestone 1, in a second session:

```text
Do Milestone 2 from PLAN.md in lookout-ios.
Check Apple's current documentation for the AVAudioSession option names.
I will test on a real iPhone with the glasses.
Tell me step by step what to do and what I should see.
```

Prompt for Milestone 5:

```text
Do Milestone 5 from PLAN.md.
First use the mwdat-ios plugin. Search Meta's documentation for the current calls for
registration, permission, device session and photo capture.
Compare them with the names in PLAN.md and report the differences before you write code.
Copy the Info.plist keys and the entitlements from the CameraAccess sample of the pinned version.
Build and test with the mock device first. Then give me the hardware test steps.
```

For the other milestones, use the same pattern: name the milestone, name what to read first, and ask for the check steps.

### What only you can do

- [ ] Create the Claude API key and set a spending limit.
- [ ] Choose the Apple team in Xcode. Join the paid program before Milestone 5 if you choose the Wi-Fi camera path.
- [ ] Turn on Developer Mode on the iPhone and in the Meta AI app.
- [ ] Approve the registration and the camera permission in the Meta AI app.
- [ ] Run every hardware check and report the result to Claude Code.
- [ ] Choose and set up the public address for the gateway.

## Glossary

| Term | Meaning |
| --- | --- |
| API | Application programming interface. The way one program sends requests to another. |
| App Intent | An action that an iOS app offers to the system. The Action Button, Shortcuts and Siri can start it. |
| Armed mode | Our name for the setting where the audio session stays active in the background. |
| Barge-in | You interrupt the spoken answer, and the assistant stops and listens. |
| Bluetooth Classic | The older, higher-bandwidth kind of Bluetooth. Calls and music use it. |
| Bluetooth HFP | Hands-Free Profile. The Bluetooth mode for phone calls: microphone and speaker, low audio quality. |
| Bluetooth LE | Low Energy. A low-power kind of Bluetooth for small control messages. |
| Capability, entitlement | A permission that Apple signs into the app, for example joining a Wi-Fi network from code. |
| DAT | Meta's Wearables Device Access Toolkit. The SDK that gives an app access to the glasses. |
| Developer Mode | Two different switches. iOS has one for running Xcode builds. The Meta AI app has one for unregistered toolkit apps. |
| End of speech | The moment the app decides that you finished your sentence. Here: 1.2 seconds of silence. |
| Gateway | Our small server between the app and Claude. |
| Info.plist | The file where an iOS app declares its settings and permission texts. |
| Keychain | The encrypted storage of iOS for secrets. |
| MCP | Model Context Protocol. A standard way to connect tools and data to an AI assistant. |
| Mutex | A lock that lets only one goroutine use a value at a time. |
| SDK | Software development kit. A set of libraries for one platform or service. |
| SSE | Server-sent events. The server sends small pieces of data over one open HTTP connection. |
| STT and TTS | Speech to text, and text to speech. |
| Swift Package Manager | The dependency tool of Swift. |
| TLS | The encryption layer of HTTPS. |
| Tool use | Claude answers with a request to run a named tool. Our program runs it and sends back the result. |
| TTL | Time to live. How long a value stays valid before it is discarded. |
| Turn | One question from you and one answer from Claude. |
| URL scheme | A custom address prefix such as `lookout://`. iOS opens our app when another app calls it. |
| Wake phrase | Spoken words that start the assistant, such as "Hey Meta". |
| XcodeGen | A tool that creates the Xcode project file from a text file. |

## Sources

All pages were read on 2 December 2026.

- [Meta Wearables Device Access Toolkit for iOS, README](https://github.com/meta/meta-wearables-dat-ios). Version, package address, Claude Code plugin, list of features and which are experimental.
- [Toolkit AGENTS.md](https://github.com/meta/meta-wearables-dat-ios/blob/main/AGENTS.md). Required versions, `Info.plist` keys, registration, permissions, sessions, camera, photo capture, mock device, known issues.
- [Toolkit issue 276](https://github.com/meta/meta-wearables-dat-ios/issues/276). Meta's support on the paid Apple account for Wi-Fi streaming, the Bluetooth Classic path, and frame handling.
- [Toolkit issue 260](https://github.com/meta/meta-wearables-dat-ios/issues/260). Photo capture together with the glasses microphone, photo size and time on SDK 1.0.0, `camera.photo` limits, stream restart.
- [Older getting-started skill of the toolkit](https://raw.githubusercontent.com/facebook/meta-wearables-dat-ios/main/plugins/mwdat-ios/skills/getting-started/SKILL.md). It shows that the required keys changed between versions.
- [Claude API, streaming messages](https://platform.claude.com/docs/en/build-with-claude/streaming). Event types, tool use in a stream, error events.
- [Claude API, vision](https://platform.claude.com/docs/en/build-with-claude/vision). Image blocks, size limits, token cost, image before text.

Read only as search excerpts, not as full pages:

- [Android toolkit discussion 96](https://github.com/meta/meta-wearables-dat-android/discussions/96). No custom wake words on the hardware.
- [Toolkit issue 355](https://github.com/facebook/meta-wearables-dat-ios/issues/355) and [Android toolkit issue 245](https://github.com/meta/meta-wearables-dat-android/issues/245). Current problems with "Hey Meta, open the ... app".

For Claude Code to read before Milestone 5. I did not open this page:

- [Meta documentation, Microphones and speakers](https://wearables.developer.meta.com/docs/develop/dat/microphones-and-speakers)
