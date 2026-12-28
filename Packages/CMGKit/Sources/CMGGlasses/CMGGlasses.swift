import CMGCore
import CoreGraphics
import Foundation
import MWDATCore
import Observation

@MainActor
@Observable
public final class MetaGlassesCamera: GlassesCamera {
    private static var isConfigured = false
    private static let stillOn = "The glasses did not confirm that recording stopped. Check the camera light."
    private let settings: SettingsStore
    private var setup: CameraSetup
    private var selector: AutoDeviceSelector?
    private var observers: [Task<Void, Never>] = []
    private var capture: Capture?
    private var test: Task<(recording: CameraRecording, image: CGImage?), any Error>?
    private var retry: Task<Void, any Error>?
    public var problem: CameraProblem? { setup.problem }
    public var isRegistered: Bool { setup.isRegistered }
    public private(set) var hasDevice = false
    public enum Update: Sendable {
        /// Meta's app on the glasses. Only a recording finds out.
        case app
        case firmware
    }

    /// The update that the glasses need before the camera works.
    public private(set) var update: Update?
    private var lastError: String?
    public var recordingError: String? { lastError }
    public var detail: String? { problem?.detail ?? lastError }
    public private(set) var firstPictureTime: Duration?
    public var isRecording: Bool { capture != nil }
    @ObservationIgnored public var onWorn: (@MainActor (Bool?) -> Void)?
    /// The toolkit ends a listener when nobody holds its token.
    private var worn: (device: Device, listener: any AnyListenerToken)?

    public var enabled: Bool {
        get { setup.isOn }
        set {
            guard newValue != setup.isOn else { return }
            settings.usesGlassesCamera = newValue
            setup.turn(on: newValue)
            configure()
        }
    }

    public init(settings: SettingsStore) {
        self.settings = settings
        setup = CameraSetup(isOn: settings.usesGlassesCamera)
        configure()
    }

    /// Never touches DAT before opt-in, also on a cold launch from an App Intent. A failed start is tried again at the next call.
    private static func startToolkit() throws {
        guard !isConfigured else { return }
        do { try Wearables.configure() } catch WearablesError.alreadyConfigured {}
        isConfigured = true
    }

    private func configure() {
        lastError = nil
        update = nil
        guard enabled else {
            for task in observers { task.cancel() }
            observers.removeAll()
            capture?.interrupt(.permissionDenied)
            selector = nil
            worn = nil
            hasDevice = false
            return
        }
        do {
            try Self.startToolkit()
            setup.toolkitStarted(error: nil)
        } catch {
            setup.toolkitStarted(error: toolkitErrorText(error))
            return
        }
        let kit = Wearables.shared
        let selector = AutoDeviceSelector(wearables: kit)
        self.selector = selector
        hasDevice = selector.activeDevice != nil
        // One queue for all reports, so they keep their order.
        let reports = AsyncStream<Bool?>.makeStream()
        observers = [
            Task { [weak self] in
                guard !Task.isCancelled else { return }
                let changes = kit.registrationStateStream()
                await self?.refresh()
                for await state in changes {
                    guard !Task.isCancelled else { return }
                    // The state may have moved on since. Only this one is needed, to see a registration that ends without a reason.
                    if state == .registering, self?.isRegistered == false {
                        self?.setup.registrationChanged(isRegistered: false, isRunning: true)
                    }
                    await self?.refresh()
                }
            },
            Task { [weak self] in
                guard !Task.isCancelled else { return }
                for await device in selector.activeDeviceStream() {
                    guard !Task.isCancelled else { return }
                    // It can be gone for a moment. Only the session tells when a recording has ended.
                    self?.hasDevice = device != nil
                    // The last glasses can still say that they were taken off, so only other ones end their listener.
                    if let device = device.flatMap({ kit.deviceForIdentifier($0) }) {
                        self?.worn = (device, device.addDeviceStateListener { reports.continuation.yield($0.donState.isWorn) })
                    }
                    await self?.refresh()
                }
            },
            Task { [weak self] in
                for await isWorn in reports.stream {
                    guard !Task.isCancelled else { return }
                    self?.onWorn?(isWorn)
                }
            }
        ]
    }

    /// Nothing tells the app when the glasses can be asked again, so it tries until it gets an answer.
    /// Each pause is twice as long, because glasses in their case can stay away all day (ADR 0060).
    public func refresh() async {
        await check()
        retry?.cancel()
        guard setup.needsAnotherCheck else { return }
        retry = Task { [weak self] in
            var pause = Duration.seconds(10)
            while true {
                try await Task.sleep(for: pause)
                guard let self, setup.needsAnotherCheck else { return }
                if !isRecording { await check() }
                pause = min(pause * 2, .seconds(300))
            }
        }
    }

    private func check() async {
        guard enabled else { return }
        // The toolkit did not start. When it does now, its observers come back here.
        guard selector != nil else { return configure() }
        let kit = Wearables.shared
        let state = kit.registrationState
        setup.registrationChanged(isRegistered: state == .registered, isRunning: state == .registering)
        guard isRegistered else {
            capture?.interrupt(.permissionDenied)
            return
        }
        checkFirmware()
        let check = setup.beginCheck()
        do {
            let status = try await kit.checkPermissionStatus(.camera)
            setup.checkAnswered(check, isAllowed: status == .granted)
            if !isReady { capture?.interrupt(.permissionDenied) }
        } catch {
            // A newer check took its place.
            guard !Task.isCancelled else { return }
            setup.checkFailed(check, error: toolkitErrorText(error))
        }
    }

    /// Old firmware gives no error of its own: the toolkit only finds no device.
    private func checkFirmware() {
        let kit = Wearables.shared
        let devices = selector?.activeDevice.map { [$0] } ?? kit.devices
        if devices.contains(where: { kit.deviceForIdentifier($0)?.compatibility() == .deviceUpdateRequired }) {
            update = .firmware
        } else if update == .firmware {
            update = nil
        }
    }

    /// Opens the page of the missing update in Meta AI.
    public func openUpdate() async {
        do {
            switch update {
            case .app: try await Wearables.shared.openDATGlassesAppUpdate()
            case .firmware: try await Wearables.shared.openFirmwareUpdate()
            case nil: return
            }
        } catch { lastError = toolkitErrorText(error) }
    }

    public func nextStep() async {
        guard selector != nil else { return configure() }
        lastError = nil
        setup.stepStarted()
        do {
            if isRegistered {
                // This answer counts, also when the check after it cannot reach the glasses.
                let status = try await Wearables.shared.requestPermission(.camera)
                setup.checkAnswered(setup.beginCheck(), isAllowed: status == .granted)
            } else {
                try await Wearables.shared.startRegistration()
            }
        } catch { setup.stepFailed(error: toolkitErrorText(error)) }
        // Also after an error: "already registered" is one.
        await refresh()
    }

    public func open(_ url: URL) async {
        guard enabled, selector != nil, url.scheme?.lowercased() == "claudemetaglass",
              URLComponents(url: url, resolvingAgainstBaseURL: false)?.queryItems?
                .contains(where: { $0.name == "metaWearablesAction" }) == true else { return }
        do {
            _ = try await Wearables.shared.handleUrl(url)
        } catch { setup.stepFailed(error: toolkitErrorText(error)) }
        await refresh()
    }

    public func record(for duration: Duration) async throws -> CameraRecording {
        try await take(duration, preview: false).recording
    }

    private func take(_ duration: Duration, preview: Bool) async throws -> (recording: CameraRecording, image: CGImage?) {
        try Task.checkCancellation()
        guard isReady, let selector else { throw CameraFailure.permissionDenied }
        guard !isRecording else {
            lastError = Self.stillOn
            throw CameraFailure.failed
        }
        guard duration > .zero else { throw CameraFailure.failed }
        firstPictureTime = nil
        lastError = nil
        update = nil
        do {
            let current = try Capture(selector: selector)
            capture = current
            var image: CGImage?
            let result: Result<CameraRecording, any Error>
            do {
                let recording = try await current.run(for: duration, preview: preview) { elapsed, picture in
                    firstPictureTime = elapsed
                    image = picture
                }
                result = .success(recording)
            } catch {
                result = .failure(error)
            }
            if await current.stop() {
                capture = nil
            } else {
                lastError = Self.stillOn
                // Nothing new may start while the camera can still be on (ADR 0058).
                Task {
                    while !(await current.stop()) {}
                    capture = nil
                    if lastError == Self.stillOn { lastError = nil }
                }
            }
            // A complete recording counts, also when the time ran out or the stop is not confirmed yet (ADR 0060).
            let recording = try result.get()
            guard isReady else { throw CameraFailure.permissionDenied }
            return (recording, image)
        } catch {
            if error is CancellationError { throw error }
            if !(error is CameraFailure) { lastError = toolkitErrorText(error) }
            var failure = cameraFailure(error)
            if failure == .updateNeeded { update = .app }
            if failure == .notConnected || failure == .failed {
                checkFirmware()
                if update == .firmware { failure = .updateNeeded }
            }
            // Only Meta's own refusal counts. The app's own can come from a look that the switch ended.
            if failure == .permissionDenied, !(error is CameraFailure) {
                setup.permissionRefused()
                // The toolkit knows which step is missing now.
                Task { await refresh() }
            }
            throw failure
        }
    }

    public func waitUntilOff() async {
        let deadline = ContinuousClock.now + .seconds(10)
        while isRecording, !Task.isCancelled, ContinuousClock.now < deadline {
            try? await Task.sleep(for: .milliseconds(100))
        }
    }

    public struct Picture: Sendable {
        public let image: CGImage
        public let bytes: Int
        public let first: Duration
        public let total: Duration
    }

    /// Stops the test picture, for example when Settings closes.
    public func cancelTest() {
        test?.cancel()
    }

    public func testPicture(ownership: AudioOwnership) async throws -> Picture {
        guard ownership.owner == nil, ownership.claim(.cameraCheck) else { throw CameraFailure.failed }
        defer { ownership.release(.cameraCheck) }
        let start = ContinuousClock.now
        let duration = Duration.seconds(1)
        let task = Task { try await take(duration, preview: true) }
        test = task
        let timer = Task {
            try await Task.sleep(for: duration + cameraStartLimit)
            task.cancel()
        }
        defer { timer.cancel() }
        let result = await withTaskCancellationHandler { await task.result } onCancel: { task.cancel() }
        try Task.checkCancellation()
        do {
            let (recording, image) = try result.get()
            guard let image, let firstPictureTime else {
                lastError = "VideoToolbox could not display the first picture."
                throw CameraFailure.failed
            }
            return Picture(image: image, bytes: recording.hevc.count, first: firstPictureTime, total: start.duration(to: .now))
        } catch is CancellationError {
            throw CameraFailure.timeout
        }
    }
}

private extension DonState {
    /// Nil when the glasses do not know, or do not tell it.
    var isWorn: Bool? {
        switch self {
        case .donned: true
        case .doffed: false
        case .unknown: nil
        }
    }
}
