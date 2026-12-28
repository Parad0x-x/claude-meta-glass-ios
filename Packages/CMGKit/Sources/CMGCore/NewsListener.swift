import Observation

/// Lets Aternis speak first (ADR 0066). While armed mode has the audio, it holds one quiet connection to the gateway and hears there
/// that there is news. It waits for a good moment and then has the coordinator tell it.
///
/// Nothing that goes wrong here is spoken or shown, because nobody asked for anything.
@MainActor
public final class NewsListener {
    /// The pauses before the next connection. The last one repeats.
    private static let pauses: [Duration] = [.seconds(2), .seconds(5), .seconds(15), .seconds(30), .seconds(60)]
    /// After a connection that held for this long, the pauses start again.
    private static let steadyAfter = Duration.seconds(60)
    /// How long nobody may have talked near the glasses.
    private static let quietBefore = Duration.seconds(4)
    /// Between the end of one piece of news and the next.
    private static let gap = Duration.seconds(10)
    private static let gapAfterFailure = Duration.seconds(60)

    private struct Waiting {
        let id: String
        let end: Duration
    }

    private let gateway: any GatewayClient
    private let coordinator: TurnCoordinator
    private let voice: VoiceSession
    private let clock: any TurnClock
    private let quietTime: @MainActor () -> Duration?
    private let onWords: @MainActor ([UncommonWord]) -> Void

    /// The switch in Settings.
    public var isOn: Bool {
        didSet {
            follow()
        }
    }

    /// For whom the connection is. Nil while there is none to hold.
    private var wearing: String?
    private var connection: Task<Void, Never>?
    /// The gateway is too old for news.
    private var isUnknownToGateway = false
    private var isNetworkThere = true

    /// The oldest first.
    private var waiting: [Waiting] = []
    /// What was told, and until when the gateway could send it again.
    private var told: [String: Duration] = [:]
    private var telling: Task<Void, Never>?
    /// Looks again when the moment may be good.
    private var nextLook: Task<Void, Never>?
    private var notBefore = Duration.zero

    /// Works for as long as the app runs.
    ///
    /// - Parameters:
    ///   - quietTime: How long the glasses microphone has heard no voice. Nil when it hears nothing.
    ///   - onWords: Gets the uncommon words of the gateway on every new connection (ADR 0068).
    public init(
        gateway: any GatewayClient,
        coordinator: TurnCoordinator,
        voice: VoiceSession,
        clock: any TurnClock,
        isOn: Bool,
        quietTime: @escaping @MainActor () -> Duration?,
        onWords: @escaping @MainActor ([UncommonWord]) -> Void
    ) {
        self.gateway = gateway
        self.coordinator = coordinator
        self.voice = voice
        self.clock = clock
        self.isOn = isOn
        self.quietTime = quietTime
        self.onWords = onWords
        Task {
            while true {
                follow()
                await waitForChange {
                    _ = voice.armedState
                    _ = voice.wearing
                    _ = coordinator.state
                }
            }
        }
    }

    /// Call it with every report of iOS about the network. When it is back, the app connects at once. A connection from before may be dead.
    public func networkChanged(isThere: Bool) {
        let isBack = isThere && !isNetworkThere
        isNetworkThere = isThere
        if isBack {
            connect()
        }
    }

    private func follow() {
        let wanted = isOn && voice.armedState == .armed ? voice.wearing : nil
        if wanted != wearing {
            if wearing == nil {
                isUnknownToGateway = false
            }
            wearing = wanted
            // It stops only a request. Words that are spoken belong to the turn.
            telling?.cancel()
            connect()
        }
        lookForAGoodMoment()
    }

    // MARK: The connection

    private func connect() {
        connection?.cancel()
        connection = nil
        guard let wearing, !isUnknownToGateway else {
            return
        }
        connection = Task { await listen(wearing: wearing) }
    }

    /// Holds the connection, and makes a new one after each that ends, until the task is cancelled.
    private func listen(wearing: String) async {
        var failures = 0
        while !Task.isCancelled {
            var openedAt: Duration?
            do {
                for try await event in gateway.news(sessionID: coordinator.sessionID, wearing: wearing) {
                    guard !Task.isCancelled else {
                        return
                    }
                    switch event {
                    case .opened: openedAt = clock.now()
                    case let .words(words): onWords(words)
                    case let .news(news): add(news)
                    case let .gone(id): waiting.removeAll { $0.id == id }
                    }
                }
            } catch let error as GatewayError where error.code == .notFound {
                isUnknownToGateway = !Task.isCancelled
                return
            } catch {
                // The next one may work.
            }
            if let openedAt, clock.now() - openedAt >= Self.steadyAfter {
                failures = 0
            }
            try? await clock.sleep(for: Self.pauses[min(failures, Self.pauses.count - 1)])
            failures += 1
        }
    }

    // MARK: The good moment

    private func add(_ news: News) {
        dropOld()
        // The gateway sends what is still open again on every new connection.
        guard told[news.id] == nil, !waiting.contains(where: { $0.id == news.id }) else {
            return
        }
        waiting.append(Waiting(id: news.id, end: clock.now() + news.lifetime))
        lookForAGoodMoment()
    }

    private func dropOld() {
        let now = clock.now()
        waiting.removeAll { $0.end <= now }
        told = told.filter { $0.value > now }
    }

    /// Tells the oldest news, or looks again when the moment can be good at the earliest. Every change of the turn, of armed mode and
    /// of the list looks too, so nothing has to be polled.
    private func lookForAGoodMoment() {
        nextLook?.cancel()
        nextLook = nil
        dropOld()
        guard wearing != nil, telling == nil, coordinator.state == .idle, let news = waiting.first else {
            return
        }
        let wait = max(notBefore - clock.now(), Self.quietBefore - (quietTime() ?? .zero))
        guard wait <= .zero else {
            nextLook = Task {
                try? await clock.sleep(for: wait)
                if !Task.isCancelled {
                    lookForAGoodMoment()
                }
            }
            return
        }
        telling = Task { await tell(news) }
    }

    private func tell(_ news: Waiting) async {
        let outcome = await coordinator.tell(news.id) {
            // Somebody may have begun to talk, or the gateway has taken it back.
            (quietTime() ?? .zero) >= Self.quietBefore && waiting.contains { $0.id == news.id }
        }
        telling = nil
        notBefore = clock.now() + (outcome == .failed ? Self.gapAfterFailure : Self.gap)
        switch outcome {
        case .waits:
            break
        case .failed:
            // To the end, so that it does not hold the rest.
            if let index = waiting.firstIndex(where: { $0.id == news.id }) {
                waiting.append(waiting.remove(at: index))
            }
        case .told, .nothingToSay:
            waiting.removeAll { $0.id == news.id }
            if outcome == .told {
                told[news.id] = news.end
            }
        }
        lookForAGoodMoment()
    }
}
