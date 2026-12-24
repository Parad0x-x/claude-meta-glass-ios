import CMGCore
import CoreGraphics
import Foundation
import MWDATCore
import Observation

@MainActor
@Observable
public final class MetaGlassesCamera: GlassesCamera {
    // Lazy, including on a cold launch from an App Intent. Never touch DAT before opt-in.
    private static let configuration = Result { try Wearables.configure() }
    private let settings: SettingsStore
    private var selector: AutoDeviceSelector?
    private var observers: [Task<Void, Never>] = []
    private var capture: Capture?
    private var test: Task<(recording: CameraRecording, image: CGImage?), any Error>?
    private var permissionCheck = 0
    private var permissionError: String?
    private var allowed = false
    public private(set) var isRegistered = false
    public private(set) var hasDevice = false
    private var lastError: String?
    public var detail: String? { lastError ?? permissionError }
    public private(set) var firstPictureTime: Duration?
    public var isRecording: Bool { capture != nil }
    public var isReady: Bool { enabled && isRegistered && allowed }

    public var enabled: Bool {
        didSet {
            guard enabled != oldValue else { return }
            settings.usesGlassesCamera = enabled
            configure()
        }
    }

    public init(settings: SettingsStore) {
        self.settings = settings
        enabled = settings.usesGlassesCamera
        configure()
    }

    private func configure() {
        lastError = nil
        permissionError = nil
        guard enabled else {
            permissionCheck += 1
            for task in observers { task.cancel() }
            observers.removeAll()
            capture?.interrupt(.permissionDenied)
            selector = nil
            isRegistered = false
            hasDevice = false
            allowed = false
            return
        }
        do { try Self.configuration.get() } catch {
            lastError = error.localizedDescription
            return
        }
        let kit = Wearables.shared
        let selector = AutoDeviceSelector(wearables: kit)
        self.selector = selector
        hasDevice = selector.activeDevice != nil
        observers = [
            Task { [weak self] in
                guard !Task.isCancelled else { return }
                let changes = kit.registrationStateStream()
                await self?.refresh()
                for await _ in changes {
                    guard !Task.isCancelled else { return }
                    await self?.refresh()
                }
            },
            Task { [weak self] in
                guard !Task.isCancelled else { return }
                for await device in selector.activeDeviceStream() {
                    guard !Task.isCancelled else { return }
                    self?.hasDevice = device != nil
                    if device == nil { self?.capture?.interrupt(.notConnected) }
                    await self?.refresh()
                }
            }
        ]
    }

    public func refresh() async {
        guard selector != nil else { return }
        permissionCheck += 1
        let check = permissionCheck
        let kit = Wearables.shared
        isRegistered = kit.registrationState == .registered
        guard isRegistered else {
            allowed = false
            capture?.interrupt(.permissionDenied)
            return
        }
        do {
            let status = try await kit.checkPermissionStatus(.camera)
            guard permissionCheck == check else { return }
            permissionError = nil
            allowed = status == .granted
            if !allowed { capture?.interrupt(.permissionDenied) }
        } catch {
            guard permissionCheck == check else { return }
            // A check that fails says nothing about the camera that is running now.
            if capture == nil { allowed = false }
            permissionError = error.localizedDescription
        }
    }

    public func nextStep() async {
        guard selector != nil else { return }
        lastError = nil
        do {
            if isRegistered {
                _ = try await Wearables.shared.requestPermission(.camera)
            } else {
                try await Wearables.shared.startRegistration()
            }
            await refresh()
        } catch { lastError = error.localizedDescription }
    }

    public func open(_ url: URL) async {
        guard enabled, selector != nil, url.scheme?.lowercased() == "claudemetaglass",
              URLComponents(url: url, resolvingAgainstBaseURL: false)?.queryItems?
                .contains(where: { $0.name == "metaWearablesAction" }) == true else { return }
        do {
            _ = try await Wearables.shared.handleUrl(url)
            await refresh()
        } catch { lastError = error.localizedDescription }
    }

    public func record(for duration: Duration) async throws -> CameraRecording {
        try await take(duration, preview: false).recording
    }

    private func take(_ duration: Duration, preview: Bool) async throws -> (recording: CameraRecording, image: CGImage?) {
        try Task.checkCancellation()
        guard isReady, let selector else { throw CameraFailure.permissionDenied }
        guard !isRecording, duration > .zero else { throw CameraFailure.failed }
        firstPictureTime = nil
        lastError = nil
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
            let stopped = await current.stop()
            if stopped {
                capture = nil
            } else {
                lastError = "The glasses did not confirm that recording stopped. Check the camera light."
                // Nothing new may start while the camera can still be on (ADR 0058).
                Task {
                    while !(await current.stop()) {}
                    capture = nil
                }
            }
            try Task.checkCancellation()
            let recording = try result.get()
            guard stopped else { throw CameraFailure.timeout }
            guard isReady else { throw CameraFailure.permissionDenied }
            return (recording, image)
        } catch {
            if Task.isCancelled || error is CancellationError { throw CancellationError() }
            if !(error is CameraFailure) { lastError = error.localizedDescription }
            let failure = cameraFailure(error)
            if failure == .permissionDenied { allowed = false }
            throw failure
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
        let task = Task { try await take(.seconds(1), preview: true) }
        test = task
        let timer = Task {
            try await Task.sleep(for: .seconds(16))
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
