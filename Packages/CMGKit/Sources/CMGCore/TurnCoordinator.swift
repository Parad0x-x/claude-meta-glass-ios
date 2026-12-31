import Foundation
import Observation

/// The time limits of the listening phase (ADR 0051).
public struct ListeningLimits: Sendable {
    /// When no new words came for this long, the text is the question. The user chooses it in Settings.
    public var silence: Duration
    /// Added to `silence` when the text stops in the middle of a sentence.
    public var unfinishedExtra = Duration.milliseconds(1_800)
    /// How long after the last new words a voice without words, such as "ummm", can hold the question. A television is a voice too.
    public var voiceHold = Duration.seconds(5)
    /// The longest question, counted from the first words. Then the text counts as final.
    public var longestSentence = Duration.seconds(120)
    /// When the user says nothing for this long after listening starts, the turn ends.
    public var noSpeech = Duration.seconds(6)

    public init(silence: Duration = .milliseconds(2_200)) {
        self.silence = silence
    }

    /// When the text is the question, if nothing more comes. All times are on one clock.
    func endOfQuestion(_ text: String, locale: String, lastWords: Duration, lastVoice: Duration?) -> Duration {
        let wait = SpokenText.soundsUnfinished(text, locale: locale) ? silence + unfinishedExtra : silence
        return max(lastWords + wait, min((lastVoice ?? .zero) + wait, lastWords + voiceHold))
    }
}

/// The state machine of a conversation turn. See "Turn state machine" in docs/PLAN.md.
///
/// One turn runs at a time, in one task that the coordinator owns. Cancelling that task
/// stops everything the turn does. `VoiceSession` makes the audio session ready when the turn starts and
/// releases it when the turn ends.
///
/// A turn can hold several questions. After an answer, and after barge-in (the user interrupts the
/// answer), the turn listens for a follow-up question (ADR 0023). The turn ends when the user says
/// nothing, presses the button while the app listens, or something fails. An audio interruption or a
/// lost route stops the turn at once, in any state (see `observeAudioSession()`).
///
/// The timers of the listening phase run here, on the injected clock, and not in the
/// transcriber (ADR 0020). Every question sends the same session ID (ADR 0021).
@MainActor
@Observable
public final class TurnCoordinator {
    public private(set) var state: TurnState = .idle
    /// What the user said in the current question, as the recogniser heard it.
    public private(set) var transcript = ""
    /// The text of the answer to the current question, as the gateway sent it.
    public private(set) var answer = ""
    /// The times of the current question. Nil before the first turn.
    public private(set) var timings: TurnTimings?
    /// The times of the last answer that was spoken. They stay while a follow-up question records new
    /// `timings`, so the Home screen can still show them (ADR 0030).
    ///
    /// Set when an answer ends: spoken to the end, stopped by barge-in, or stopped by an interruption or
    /// a lost route. An answer that failed, or that ended before its first sentence started to play, does not change it.
    /// Nil before the first answer.
    public private(set) var lastAnswerTimings: TurnTimings?
    /// Why the last turn failed. Nil while a turn runs and after a turn without failure.
    public private(set) var failure: TurnFailure?
    /// The last trigger and what came of it. Nil before the first trigger.
    public private(set) var lastTrigger: TriggerRecord?

    /// True while a turn runs.
    public var isBusy: Bool {
        state != .idle
    }

    /// True when a trigger works without opening the app first: armed mode has the audio, or a turn runs already
    /// and the trigger only stops or interrupts it. Otherwise iOS refuses to record from the background.
    public var canStartInBackground: Bool {
        isBusy || voice.canStartInBackground
    }

    /// Called just before the app listens to a question, the first one or a follow-up. The wake phrase listener gives the
    /// microphone tap back here.
    @ObservationIgnored public var willStartQuestion: (@MainActor () -> Void)?
    /// Stops the wake listener before the camera starts, without waiting for state observation.
    @ObservationIgnored var willStartCapture: (@MainActor () -> Void)?
    /// The system text of the last recogniser failure, spoken or not, for the Home screen.
    public private(set) var lastTranscriberError: String?

    @ObservationIgnored private let voice: VoiceSession
    @ObservationIgnored private let cues: any CuePlaying
    @ObservationIgnored private let microphone: any MicrophonePermission
    @ObservationIgnored private let speech: any SpeechPermission
    @ObservationIgnored private let transcriber: any Transcriber
    @ObservationIgnored private let speaker: any Speaker
    @ObservationIgnored private let gateway: any GatewayClient
    @ObservationIgnored private let camera: (any GlassesCamera)?
    @ObservationIgnored private let watch: WatchHeart?
    @ObservationIgnored private let health: PhoneHealth?
    @ObservationIgnored private let owner: (any OwnerPrompt)?
    @ObservationIgnored private let location: (any PhoneLocating)?
    @ObservationIgnored private let clock: any TurnClock
    @ObservationIgnored private let currentLocale: @MainActor () -> String
    @ObservationIgnored private let wantsAnswerAudio: @MainActor () -> Bool
    @ObservationIgnored let sessionID: String
    @ObservationIgnored private let currentLimits: @MainActor () -> ListeningLimits
    @ObservationIgnored private var turnTask: Task<Void, Never>?
    /// The task that reads and speaks the answer. Barge-in cancels it, and the turn goes on.
    /// Nil when no answer is read.
    @ObservationIgnored private var answerTask: Task<TurnFailure?, Never>?
    /// The clock time when the listening of the current question started: the trigger for the
    /// first question of a turn. Every value in `timings` is measured from it.
    @ObservationIgnored private var turnStart: Duration = .zero
    /// Listens to the user while the answer is spoken. Nil when nobody does (ADR 0052).
    @ObservationIgnored private var overAnswer: (hearing: Hearing?, hasWords: Bool, task: Task<Void, Never>)?
    /// What the user said over the answer. It is the start of the next question.
    @ObservationIgnored private var interruption: Interruption?
    /// What the microphone heard over the last answer, for the Home screen. It shows if the glasses hear the voice of the app.
    public private(set) var heardOverAnswer = ""
    /// The microphone can hear it as well as the answer.
    @ObservationIgnored private var errorSentence = ""
    /// A recording is on its way to the gateway, which can take minutes. A press stops it (ADR 0057).
    public private(set) var isSendingRecording = false
    /// When the words in `answer` began to sound. After a look, `timings.firstSound` is the sound of the notice.
    @ObservationIgnored private var soundStart: Duration?
    /// If the microphone hears the voice of the app. The app learns it from every answer.
    @ObservationIgnored private var echo = OverheardSpeech.Echo.unknown
    /// The gateway said that the conversation is over.
    @ObservationIgnored private var isConversationOver = false
    /// The user stopped the answer that is spoken, or the news that is about to be spoken.
    @ObservationIgnored private var isAnswerStopped = false
    /// Asks the gateway for news while no turn runs. A question of the user cancels it (ADR 0066).
    @ObservationIgnored private var newsFetch: Task<NewsFetch, Never>?
    /// The news that the turn begins with. The turn takes it when it has the audio.
    @ObservationIgnored private var news: FetchedNews?
    /// What became of the news that the turn began with.
    @ObservationIgnored private var newsOutcome = NewsOutcome.waits
    /// Why the audio session stopped the running turn, or nil. The turn's cleanup reads it.
    @ObservationIgnored private var sessionStop: SessionStop?

    /// Creates the coordinator. The app creates one per launch.
    ///
    /// - Parameters:
    ///   - voice: The audio session for voice. A turn starts only when the audio check does not use the audio (ADR 0033).
    ///   - camera: The glasses camera, when available. Only a ready camera is offered to the gateway. Otherwise it hears what is missing.
    ///   - watch: The heart rate of the watch, when available.
    ///   - health: The values of the Health app and the battery of the phone, when available (ADR 0072).
    ///   - owner: Asks on the watch or the phone if it is the owner who speaks, when available (ADR 0068).
    ///   - locale: Returns the language for speech recognition and for the gateway, for example `en-US`.
    ///     The coordinator reads it once per question.
    ///   - wantsAnswerAudio: Returns true when the gateway must send the answer as sound too (ADR 0046).
    ///     The coordinator reads it once per question.
    ///   - sessionID: The conversation ID for the gateway. Every turn of this coordinator uses it (ADR 0021).
    ///   - limits: Returns the time limits of the listening phase. The coordinator reads them once per question.
    public init(
        voice: VoiceSession,
        cues: any CuePlaying,
        microphone: any MicrophonePermission,
        speech: any SpeechPermission,
        transcriber: any Transcriber,
        speaker: any Speaker,
        gateway: any GatewayClient,
        camera: (any GlassesCamera)? = nil,
        watch: WatchHeart? = nil,
        health: PhoneHealth? = nil,
        owner: (any OwnerPrompt)? = nil,
        location: (any PhoneLocating)? = nil,
        clock: any TurnClock,
        locale: @escaping @MainActor () -> String,
        wantsAnswerAudio: @escaping @MainActor () -> Bool = { false },
        sessionID: String = UUID().uuidString,
        limits: @escaping @MainActor () -> ListeningLimits = { ListeningLimits() }
    ) {
        self.voice = voice
        self.cues = cues
        self.microphone = microphone
        self.speech = speech
        self.transcriber = transcriber
        self.speaker = speaker
        self.gateway = gateway
        self.camera = camera
        self.watch = watch
        self.health = health
        self.owner = owner
        self.location = location
        self.clock = clock
        currentLocale = locale
        self.wantsAnswerAudio = wantsAnswerAudio
        self.sessionID = sessionID
        currentLimits = limits
        speaker.onSentenceStarted = { [weak self] in
            self?.sentenceStarted()
        }
        camera?.onWorn = { [voice] in
            voice.glassesReported(isWorn: $0)
        }
    }

    /// The talk button, and every other trigger.
    ///
    /// - Idle: starts a turn, unless the audio check uses the audio (ADR 0033).
    /// - Listening or capturing: cancels the turn. A stopped recording or measurement is discarded.
    /// - Speaking: barge-in. The voice stops at once, the answer stream is cancelled,
    ///   and the turn listens for the next question.
    /// - Thinking: does nothing (ADR 0032), but cancels the turn while a recording is sent (ADR 0057). An error sentence after a failure while thinking plays in the
    ///   speaking state, so a press stops it.
    ///
    /// A command that a headset can also send with no press does nothing in every state (ADR 0041). The wake phrase does
    /// nothing while the app listens, and while it speaks an answer that says the name (ADR 0049).
    ///
    /// Every press that cancels something stops the speaker first, so a sentence never plays on.
    ///
    /// Returns what came of the trigger, and keeps it in `lastTrigger`. The caller may ignore the result.
    @discardableResult
    public func trigger(from kind: TriggerKind = .button) -> TriggerResult {
        // The record shows in the hardware check that an ignored command arrived.
        let isIgnored = !kind.isAlwaysAPress || (kind == .wakePhrase && ignoresWakePhrase)
        let result = isIgnored ? .ignoredCommand : act()
        lastTrigger = TriggerRecord(kind: kind, result: result)
        return result
    }

    /// True when the wake phrase asks for nothing (ADR 0049).
    private var ignoresWakePhrase: Bool {
        switch state {
        case .listening:
            // It came just before the answer ended. The user has what they want, and a press would end the turn.
            true
        case .speaking:
            // The microphone may have heard the app say it.
            WakePhrase.isHeard(in: answer)
        case .capturing:
            // Its listener is off, so this one came just before the notice ended.
            true
        case .idle, .thinking:
            false
        }
    }

    /// Does what the trigger asks for in the current state.
    private func act() -> TriggerResult {
        switch state {
        case .idle:
            guard voice.claimForTurn() else {
                return .audioInUse
            }
            startTurn()
        case .listening, .capturing:
            // A failure sentence may play while the state is listening. During capture the same
            // cancellation waits for the camera to stop before the session is released.
            speaker.stopNow()
            // The turn task cleans up and goes back to idle.
            turnTask?.cancel()
        case .speaking:
            speaker.stopNow()
            // The user wants to say more, also after a goodbye.
            isConversationOver = false
            isAnswerStopped = true
            // Cancelling the task that reads the stream cancels the request. The turn task then
            // starts the next question. After a failure the answer task has ended already: the press
            // only stops the error sentence, and the turn ends.
            answerTask?.cancel()
        case .thinking where isSendingRecording:
            turnTask?.cancel()
        case .thinking:
            // The table has no row for a trigger while thinking (ADR 0032).
            return .ignoredWhileThinking
        }
        return .accepted
    }

    /// Reads the route changes and interruptions of the audio session until the calling task
    /// is cancelled. Start it once, for example in `.task`.
    ///
    /// An interruption (a phone call, or another app took the audio) or a lost route (the device in
    /// use went away, for example the glasses were folded) stops a running turn at once: "a phone call
    /// always wins". A restart of the media services of iOS stops it too, because every audio object of the turn is dead
    /// then. Every other event changes nothing for a turn. A stopped turn never resumes. `VoiceSession` gets
    /// every event after that, because armed mode comes back after an interruption (ADR 0043).
    public func observeAudioSession() async {
        // Subscribe before anything else, so no event is lost.
        let events = voice.events
        for await event in events {
            handle(event)
        }
    }

    // MARK: The turn

    private func startTurn() {
        failure = nil
        // The question goes first, and the news waits.
        newsFetch?.cancel()
        // The state changes at once, so a second press cannot start a second turn.
        beginQuestion()
        // The task body starts only after this method returns, so `turnTask` is set first.
        turnTask = Task { await runTurn() }
    }

    /// Starts the listening of a question: the first one at the trigger, a follow-up after an answer
    /// or after barge-in. The text of the last question goes, and the times start again (ADR 0023).
    private func beginQuestion() {
        // Also when the app thought that it hears itself: the user may have repeated a part of an answer.
        if let hearing = overAnswer?.hearing, isSilent(hearing) {
            echo = .none
        }
        keepWordsOfTheUser()
        listenOverAnswer(false)
        willStartQuestion?()
        state = .listening
        forgetLastQuestion()
    }

    private func forgetLastQuestion() {
        transcript = ""
        answer = ""
        errorSentence = ""
        isSendingRecording = false
        isAnswerStopped = false
        soundStart = nil
        timings = TurnTimings()
        turnStart = clock.now()
    }

    private func runTurn() async {
        let failure = await runTurnSteps()
        self.failure = failure
        state = .idle
        turnTask = nil
        sessionStop = nil
    }

    /// Runs the turn and releases the session. Returns why the turn failed, or nil.
    private func runTurnSteps() async -> TurnFailure? {
        // Nobody asked for news, so nothing that goes wrong with it is told. It comes only while the wake phrase listener hears, so
        // both permissions are there.
        let isNews = news != nil
        let deniedPermission = isNews ? nil : await missingPermission()
        guard !Task.isCancelled else {
            voice.cancelTurn()
            return nil
        }
        do {
            try await voice.beginTurn()
        } catch {
            // Its stream closes the request when it is released.
            news = nil
            // The user or a call stopped the turn while it waited for the session. That is not a failure.
            // A permission that was denied before stays on the screen.
            guard !Task.isCancelled, !isNews else {
                return deniedPermission
            }
            // The session is not active, so nothing can be spoken.
            return deniedPermission ?? .audio(String(describing: error))
        }

        let failure: TurnFailure?
        if let deniedPermission {
            // The user wears the glasses and may not look at the phone, so the failure is spoken.
            await speak(deniedPermission.spokenSentence)
            failure = deniedPermission
        } else {
            failure = await converse()
        }

        // The microphone tap goes before the engine.
        listenOverAnswer(false)
        interruption?.hearing.stop()
        interruption = nil
        await voice.endTurn(interrupted: sessionStop == .interrupted)
        return failure
    }

    /// Asks for the microphone, then for speech recognition.
    /// Returns the failure of the first permission that the user did not give, or nil.
    private func missingPermission() async -> TurnFailure? {
        guard await microphone.request() else {
            return .microphoneDenied
        }
        // The user may have cancelled the turn while iOS asked. Then do not ask again.
        guard !Task.isCancelled else {
            return nil
        }
        guard await speech.request() else {
            return .speechDenied
        }
        return nil
    }

    /// How one question ended.
    private enum QuestionOutcome {
        /// The answer was spoken, or barge-in stopped it. The turn listens for the next question.
        case listenAgain
        /// The turn ends, with the failure or nil.
        case endTurn(TurnFailure?)
    }

    /// Asks questions and speaks the answers until the turn ends. Returns why the turn failed, or nil.
    private func converse() async -> TurnFailure? {
        var outcome: QuestionOutcome
        if let news {
            self.news = nil
            outcome = await speak(news)
        } else {
            outcome = await askAndAnswer(isFollowUp: false)
        }
        while true {
            switch outcome {
            case .listenAgain:
                beginQuestion()
                outcome = await askAndAnswer(isFollowUp: true)
            case let .endTurn(failure):
                return failure
            }
        }
    }

    /// Plays the start cue, listens, sends the question to the gateway and speaks the answer.
    ///
    /// A cue is only a hint, so a cue that fails does not stop the turn. A broken audio engine
    /// also makes the transcriber fail, and that failure is spoken (ADR 0020).
    private func askAndAnswer(isFollowUp: Bool) async -> QuestionOutcome {
        // The user may have cancelled the turn while the session started. Then no cue plays.
        guard !Task.isCancelled else {
            return .endTurn(nil)
        }
        // The same recognition goes on (ADR 0052). When the user speaks already, nothing beeps.
        let interruption = interruption
        self.interruption = nil
        await interruption?.reader.value
        if interruption?.hearing.text.isEmpty ?? true {
            // Every question starts with the start cue, also a follow-up question (ADR 0023).
            try? await cues.play(.start)
            guard !Task.isCancelled else {
                interruption?.hearing.stop()
                return .endTurn(nil)
            }
        }
        let locale = currentLocale()
        // An outcome that arrives after a cancel is dropped too.
        var result = await listen(locale: locale, isFollowUp: isFollowUp, after: interruption)
        if case .recogniserEnded = result {
            transcript = ""
            result = await listen(locale: locale, isFollowUp: isFollowUp, after: nil)
        }
        guard let outcome = result, !Task.isCancelled else {
            return .endTurn(nil)
        }
        switch outcome {
        case .nothingHeard, .recogniserEnded:
            try? await cues.play(.end)
            return .endTurn(nil)
        case let .failed(failure):
            await speak(failure.spokenSentence)
            return .endTurn(failure)
        case let .question(text, sound):
            try? await cues.play(.confirm)
            guard !Task.isCancelled else {
                return .endTurn(nil)
            }
            state = .thinking
            let request = await makeRequest(text: text, locale: locale, voice: sound)
            // A call or folded glasses may have stopped the turn while it waited.
            guard !Task.isCancelled else {
                return .endTurn(nil)
            }
            let failure = await receiveAnswer(to: request)
            // A spoken answer ended: to its end, by barge-in, or because the turn was stopped. Its times
            // stay, because the next question starts new ones. An answer stopped before its first sound
            // was not heard, so the times of the last answer that was heard stay (ADR 0030).
            if failure == nil, timings?.firstSound != nil {
                lastAnswerTimings = timings
            }
            guard !Task.isCancelled else {
                return .endTurn(nil)
            }
            guard let failure else {
                return await afterAnswer()
            }
            if state == .speaking {
                // The rest of the answer is dropped, so the error sentence plays at once.
                speaker.stopNow()
            } else {
                // Nothing of the answer was queued, so there is nothing to stop. The state shows that a
                // sentence plays, so a press of the button can stop the error sentence (ADR 0032).
                state = .speaking
            }
            await speak(failure.spokenSentence)
            // "Try again" over the error sentence is a question too.
            return self.interruption == nil ? .endTurn(failure) : .listenAgain
        }
    }

    /// After an answer the turn listens for the next question, unless the gateway said that the conversation is over.
    private func afterAnswer() async -> QuestionOutcome {
        guard isConversationOver, overAnswer?.hasWords != true else {
            return .listenAgain
        }
        try? await cues.play(.end)
        return .endTurn(nil)
    }

    /// Makes the request, with what every request tells the gateway. It can wait for the position (ADR 0062).
    private func makeRequest(text: String?, news: String? = nil, locale: String, voice: TurnVoice) async -> TurnRequest {
        let fix = await location?.currentFix()
        var request = TurnRequest(
            sessionID: sessionID,
            text: text,
            news: news,
            locale: locale,
            audio: wantsAnswerAudio() ? AnswerAudio.requestFormat : nil,
            camera: camera?.isReady == true,
            cameraProblem: camera?.problem,
            location: fix,
            voice: voice
        )
        request.watch = watch?.report()
        request.health = health?.report()
        if news == nil, owner?.isAllowed == true {
            request.confirm = .offered
        }
        return request
    }

    /// Sends the question, or takes over the request of `news`, and speaks the answer. Returns why the answer failed, or nil when
    /// the answer was spoken to the end or barge-in stopped it.
    ///
    /// The answer runs in its own task, `answerTask`, so barge-in can cancel it and the turn goes on.
    /// That task reads the answer stream, so cancelling it cancels the request. Cancelling the turn
    /// task cancels the answer task too.
    private func receiveAnswer(to request: TurnRequest, news: FetchedNews? = nil) async -> TurnFailure? {
        // The request starts now, not later when the task runs. Only the task holds the stream,
        // so the stream is released when the task ends.
        isConversationOver = false
        let task = Task { [request, events = news?.events ?? gateway.startTurn(request)] in
            // Music pauses while the gateway thinks, so this costs no time, and before the first sentence is spoken (ADR 0043).
            await voice.beginAnswer()
            if news != nil, !Task.isCancelled {
                try? await cues.play(.news)
            }
            // Also when it is cancelled: reading is what closes the request.
            return await readAnswer(from: events, startingWith: news?.firstText, for: request)
        }
        answerTask = task
        if isAnswerStopped {
            // The user was faster than the news.
            task.cancel()
        }
        defer {
            answerTask = nil
        }
        return await withTaskCancellationHandler {
            await task.value
        } onCancel: {
            task.cancel()
        }
    }

    /// Reads the answer stream. Each sentence goes to the speaker as soon as it is complete, and the
    /// first one moves the state to speaking. After `done` it waits until the speaker has finished.
    ///
    /// With `request.audio`, the speaker gets the `audio` events instead, and the text is only shown. An older gateway sends no
    /// `audio` event at all. Then `done` sends the whole text to the speaker (ADR 0046).
    /// Returns why the answer failed, or nil when it was spoken to the end or the task was cancelled.
    private func readAnswer(
        from events: AsyncThrowingStream<TurnEvent, any Error>,
        startingWith firstText: String? = nil,
        for request: TurnRequest
    ) async -> TurnFailure? {
        var look: LookRequest?
        /// Runs from the event on, also while the notice is spoken: the watch needs seconds to start (ADR 0064).
        var measurement: Task<Measured, Never>?
        /// As for the watch: the question can be tapped while the notice is still spoken (ADR 0068).
        var tap: (id: String, answer: Task<OwnerAnswer, Never>)?
        defer {
            measurement?.cancel()
            tap?.answer.cancel()
        }
        var chunker = SentenceChunker()
        /// The sentences that wait for their sound.
        var unspoken: [String] = []
        var hasSound = false
        func take(_ text: String) {
            if timings?.firstText == nil {
                timings?.firstText = clock.now() - turnStart
            }
            answer += text
            let sentences = chunker.append(text)
            if request.audio != nil {
                unspoken += sentences
            } else {
                speakAnswer(sentences)
            }
        }
        if let firstText, !Task.isCancelled {
            take(firstText)
        }
        do {
            for try await event in events {
                // An event that was already on its way when barge-in came is dropped.
                guard !Task.isCancelled else {
                    return nil
                }
                switch event {
                case .turnStarted:
                    // The gateway's ID of the turn is for its logs. Nothing changes here.
                    break
                case let .delta(text):
                    take(text)
                case let .audio(audio):
                    hasSound = true
                    state = .speaking
                    speaker.enqueue(audio)
                case let .look(wanted):
                    // Only the first request can offer the camera. A second look never starts another recording.
                    guard request.camera == true, request.news == nil, look == nil, measurement == nil, tap == nil else {
                        return .gateway(GatewayError(code: .invalidResponse, message: "Unexpected camera request."))
                    }
                    look = wanted
                case let .measure(wanted):
                    // As for the camera: only the first request offers the watch and Health, so there is no second measurement.
                    guard request.news == nil, look == nil, measurement == nil, tap == nil,
                          let measure = measuring(wanted, for: request) else {
                        return .gateway(GatewayError(code: .invalidResponse, message: "Unexpected request to measure."))
                    }
                    measurement = measure
                case let .confirm(wanted):
                    // Only the first request offers it, so one question never asks for two taps.
                    guard let owner, request.confirm == .offered, request.news == nil, look == nil, measurement == nil, tap == nil else {
                        return .gateway(GatewayError(code: .invalidResponse, message: "Unexpected question for the owner."))
                    }
                    tap = (wanted.id, Task { [clock] in await owner.answer(within: .seconds(wanted.seconds), clock: clock) })
                case let .done(summary):
                    guard (summary.stopReason == "look") == (look != nil),
                          (summary.stopReason == "measure") == (measurement != nil),
                          (summary.stopReason == "confirm") == (tap != nil) else {
                        return .gateway(GatewayError(code: .invalidResponse, message: "What the gateway needs and the stop reason disagree."))
                    }
                    isConversationOver = summary.endsConversation
                    if !hasSound {
                        speakAnswer(unspoken + chunker.finish())
                    }
                    // With no sentence at all, the state is still thinking and nothing plays.
                    if state == .speaking {
                        await speaker.waitUntilFinished()
                    }
                    // A press or words just before the notice ended start a new question instead.
                    guard look != nil || measurement != nil || tap != nil, !Task.isCancelled, overAnswer?.hasWords != true else {
                        return nil
                    }
                    listenOverAnswer(false)
                    if let tap {
                        return await answerWithTap(tap.answer, id: tap.id, for: request)
                    }
                    guard let look else {
                        return await answerWithReading(of: measurement, for: request)
                    }
                    willStartCapture?()
                    state = .capturing
                    let missing = camera?.problem
                    let result = await record(for: look.duration)
                    guard !Task.isCancelled else { return nil }

                    // Same answer task, music pause and first sound. Only the new text can echo now.
                    answer = ""
                    soundStart = nil
                    // Also after a failure: a press ends the wait for the camera.
                    isSendingRecording = true
                    state = .thinking
                    let next = TurnRequest(
                        sessionID: request.sessionID, text: request.text, locale: request.locale, audio: request.audio,
                        media: TurnMedia(
                            kind: look.kind, result: result,
                            detail: missing == nil ? camera?.recordingError : missing?.detail
                        ),
                        location: request.location
                    )
                    // The request goes out now. Its answer waits in the stream, because the glasses would not play it (ADR 0060).
                    let answer = gateway.startTurn(next)
                    await camera?.waitUntilOff()
                    if case .failure = result { isSendingRecording = false }
                    return await readAnswer(from: answer, for: next)
                case let .failed(error):
                    return .gateway(error)
                }
            }
        } catch {
            // Barge-in or a stopped turn cancels this task and the request. That is not a failure.
            // A cancellation from somewhere else, for example iOS, lost the answer: it is a failure like any other.
            if Task.isCancelled {
                return nil
            }
            // A gateway error has its own sentence. Any other error gets the general sentence.
            return .gateway(error as? GatewayError ?? GatewayError(code: .unknown, message: String(describing: error)))
        }
        // A stream that is cancelled ends without an error.
        guard !Task.isCancelled else {
            return nil
        }
        // A complete answer ends with `done`. Without it the answer was cut, and that must not look like success.
        return .gateway(GatewayError(code: .invalidResponse, message: "The answer stream ended without done."))
    }

    /// What came of the event `measure`.
    private enum Measured {
        case heart(TurnWatch)
        case health(TurnHealth)
    }

    /// Starts what the gateway wants, or returns nil when the request did not offer it.
    private func measuring(_ wanted: MeasureRequest, for request: TurnRequest) -> Task<Measured, Never>? {
        let limit = Duration.seconds(wanted.seconds)
        switch wanted.kind {
        case .heartRate:
            guard let watch, request.watch?.ready == true else { return nil }
            return Task { .heart(await watch.measure(within: limit)) }
        case .health:
            guard let health, request.health?.ready == true else { return nil }
            return Task { .health(await health.read(within: limit)) }
        }
    }

    /// Waits for the watch or for Health, and sends the question again with what came. A press cancels it, as it does a recording.
    private func answerWithReading(of measurement: Task<Measured, Never>?, for request: TurnRequest) async -> TurnFailure? {
        state = .capturing
        let result = await withTaskCancellationHandler {
            await measurement?.value
        } onCancel: {
            measurement?.cancel()
        }
        guard !Task.isCancelled else { return nil }

        // As after a look: only the new text can echo now.
        answer = ""
        soundStart = nil
        state = .thinking
        // It offers neither the watch, Health nor the camera, so it never leads to a third request.
        var next = TurnRequest(
            sessionID: request.sessionID, text: request.text, locale: request.locale, audio: request.audio, location: request.location
        )
        switch result {
        case let .heart(watch): next.watch = watch
        case .health(var health):
            // A single question can ask for steps and battery. Keep the charge without offering another read.
            health.battery = request.health?.battery
            health.charging = request.health?.charging
            next.health = health
        case nil: break
        }
        return await readAnswer(from: gateway.startTurn(next), for: next)
    }

    /// Waits for the tap and sends the question again with it. A press cancels it, as it does a recording. Unlike a reading, the tap
    /// answers no question of the user, so the camera and the watch are offered again.
    private func answerWithTap(_ tap: Task<OwnerAnswer, Never>, id: String, for request: TurnRequest) async -> TurnFailure? {
        state = .capturing
        let result = await withTaskCancellationHandler {
            await tap.value
        } onCancel: {
            tap.cancel()
        }
        guard !Task.isCancelled else { return nil }

        // As after a look: only the new text can echo now.
        answer = ""
        soundStart = nil
        state = .thinking
        var next = request
        next.confirm = .answered(id: id, result)
        next.watch = watch?.report()
        next.health = health?.report()
        // The gateway has the sound. It needs to know only if the same glasses are still on, so this is the wearing of now: when they
        // came off during the wait, the yes must not count for whoever has them (ADR 0065).
        next.voice = TurnVoice(data: Data(), wearing: voice.wearing)
        return await readAnswer(from: gateway.startTurn(next), for: next)
    }

    /// Waits for the camera to stop, also after a timeout. A recording that was complete before the stop counts (ADR 0060).
    private func record(for duration: Duration) async -> Result<CameraRecording, CameraFailure> {
        let recording = Task { try await startCamera(for: duration) }
        let timer = Task { [clock] in
            try await clock.sleep(for: duration + cameraStartLimit)
            recording.cancel()
        }
        defer { timer.cancel() }
        do {
            return .success(try await withTaskCancellationHandler {
                try await recording.value
            } onCancel: {
                recording.cancel()
            })
        } catch is CancellationError {
            // A press cancels too, but then nobody reads this.
            return .failure(.timeout)
        } catch {
            return .failure(error as? CameraFailure ?? .failed)
        }
    }

    private func startCamera(for duration: Duration) async throws -> CameraRecording {
        try Task.checkCancellation()
        // The setting or the permission may have changed during the notice.
        guard let camera, camera.isReady else { throw CameraFailure.failed }
        return try await camera.record(for: duration)
    }

    /// Queues the sentences of the answer. The first one moves the state from thinking to speaking.
    private func speakAnswer(_ sentences: [String]) {
        for sentence in sentences {
            state = .speaking
            speaker.enqueue(sentence)
        }
    }

    /// Records the first sound of the answer. The speaker calls it when a sentence starts to play.
    private func sentenceStarted() {
        // Only a sentence of the answer counts. An error sentence plays after the answer task has ended.
        guard answerTask != nil, state == .speaking, soundStart == nil else {
            return
        }
        soundStart = clock.now()
        if timings?.firstSound == nil {
            timings?.firstSound = clock.now() - turnStart
        }
    }

    /// Speaks one sentence and returns when it has been spoken.
    /// Does nothing when the turn was stopped: after a press of the button, an interruption or a lost route,
    /// nothing more is spoken (ADR 0043). The stop can come while iOS starts the session, before this call.
    private func speak(_ sentence: String) async {
        guard !Task.isCancelled else {
            return
        }
        errorSentence = sentence
        speaker.enqueue(sentence)
        await speaker.waitUntilFinished()
    }

    // MARK: News

    /// How the request for news ended.
    private enum NewsFetch {
        /// The gateway has something to say. The rest of it is still in the stream.
        case ready(FetchedNews)
        /// There is nothing to speak.
        case over(NewsOutcome)
    }

    /// Asks the gateway for the news `id`, speaks it, and listens for the answer of the user, as after every answer. Returns when that
    /// turn has ended, or when nothing is spoken (ADR 0066).
    ///
    /// The turn begins only with the first words, so until then the wake phrase, the button and the screen know nothing of it.
    /// Cancelling the calling task stops only the request. A turn that has begun goes on.
    ///
    /// - Parameter isGoodMoment: Asked when the first words are there: somebody may have begun to talk.
    func tell(_ id: String, if isGoodMoment: @MainActor () -> Bool) async -> NewsOutcome {
        guard newsFetch == nil, state == .idle, voice.armedState == .armed else {
            return .waits
        }
        let fetch = Task { await fetchNews(id) }
        newsFetch = fetch
        let result = await withTaskCancellationHandler {
            await fetch.value
        } onCancel: {
            fetch.cancel()
        }
        newsFetch = nil
        switch result {
        case let .over(outcome):
            return outcome
        case let .ready(fetched):
            // Without a turn the stream is released here, and that closes the request.
            guard !fetch.isCancelled, state == .idle, voice.armedState == .armed, isGoodMoment(), voice.claimForTurn() else {
                return .waits
            }
            failure = nil
            forgetLastQuestion()
            news = fetched
            newsOutcome = .waits
            // Not thinking: from now on a press or words must stop it, also before the first sound.
            state = .speaking
            let turn = Task { await runTurn() }
            turnTask = turn
            await turn.value
            return newsOutcome
        }
    }

    /// Sends the request and reads until the first words.
    private func fetchNews(_ id: String) async -> NewsFetch {
        let request = await makeRequest(
            text: nil, news: id, locale: currentLocale(), voice: TurnVoice(data: Data(), wearing: voice.wearing))
        guard !Task.isCancelled else {
            return .over(.waits)
        }
        let events = gateway.startTurn(request)
        var text = ""
        do {
            for try await event in events {
                switch event {
                case .turnStarted, .audio:
                    continue
                case let .delta(more):
                    text += more
                    if text.contains(where: { !$0.isWhitespace }) {
                        return .ready(FetchedNews(request: request, events: events, firstText: text))
                    }
                case .done:
                    return .over(.nothingToSay)
                case .look, .measure, .confirm, .failed:
                    return .over(.failed)
                }
            }
        } catch {
            return .over(Task.isCancelled ? .waits : .failed)
        }
        return .over(Task.isCancelled ? .waits : .failed)
    }

    /// Speaks the news after a soft cue. A failure is never spoken, because nobody asked. What was queued before it is spoken to its end.
    private func speak(_ news: FetchedNews) async -> QuestionOutcome {
        let failure = await receiveAnswer(to: news.request, news: news)
        if soundStart != nil {
            newsOutcome = .told
        } else if isAnswerStopped || Task.isCancelled {
            newsOutcome = .waits
        } else {
            newsOutcome = failure == nil ? .told : .failed
        }
        if failure != nil {
            await speaker.waitUntilFinished()
        }
        guard !Task.isCancelled else {
            return .endTurn(nil)
        }
        if failure != nil, !isAnswerStopped, overAnswer?.hasWords != true {
            return .endTurn(nil)
        }
        return await afterAnswer()
    }

    // MARK: Listening over the answer

    /// Starts or stops to listen for words of the user while the answer is spoken. They stop the voice, as a press does, and are
    /// the start of the next question (ADR 0052). `followWakePhrase` calls it, because it knows when the glasses listen.
    func listenOverAnswer(_ isOn: Bool) {
        // After an interruption the question has the microphone.
        guard isOn, interruption == nil else {
            overAnswer?.task.cancel()
            // At once, not when the task runs again: the next question takes the microphone in the same step.
            overAnswer?.hearing?.stop()
            overAnswer = nil
            return
        }
        guard overAnswer == nil else {
            return
        }
        heardOverAnswer = ""
        overAnswer = (nil, false, Task { await waitForTheUser() })
    }

    /// The answer ended by itself or by a press. The user may have started to speak just before, so the recognition goes on for the
    /// question. A new one starts only when the microphone hears the app: the last words of the answer can come late.
    private func keepWordsOfTheUser() {
        guard interruption == nil, let overAnswer, let hearing = overAnswer.hearing,
              overAnswer.hasWords || (hearing.text.isEmpty && echo != .heard) else {
            return
        }
        self.overAnswer = nil
        interruption = Interruption(hearing: hearing, reader: overAnswer.task, spoken: "\(answer) \(errorSentence)")
        // The question has its own timers. This one would end it at once.
        hearing.timers.stop(.interruption)
        if hearing.text.isEmpty {
            // What was heard until now can only be the app.
            _ = transcriber.takeVoice()
        }
        // A cancelled task would end the stream, and the question needs it.
        hearing.release()
    }

    private func waitForTheUser() async {
        while !Task.isCancelled {
            let hearing = Hearing(transcriber: transcriber, locale: currentLocale(), clock: clock)
            overAnswer?.hearing = hearing
            transcriber.isWaitingForTheUser = true
            let isInterrupted = await hearsTheUser(in: hearing)
            // Somebody else has stopped the hearing, or uses it for the question.
            guard overAnswer?.hearing === hearing else {
                return
            }
            if isInterrupted {
                keepWordsOfTheUser()
                trigger(from: .speech)
                return
            }
            // The recogniser gave up, for example because it heard nothing for a long time. One that fails at once gets a pause.
            hearing.stop()
            overAnswer?.hearing = nil
            overAnswer?.hasWords = false
            if clock.now() - hearing.start < .seconds(1) {
                try? await clock.sleep(for: .seconds(1))
            }
        }
    }

    /// True when nothing was heard although the app has spoken for a while: the microphone does not hear the app.
    private func isSilent(_ hearing: Hearing) -> Bool {
        guard hearing.text.isEmpty, let soundStart else {
            return false
        }
        return clock.now() - max(hearing.start, soundStart) >= OverheardSpeech.echoComesWithin
    }

    /// Returns true when the user speaks, and false when the transcriber ended.
    private func hearsTheUser(in hearing: Hearing) async -> Bool {
        var finding: OverheardSpeech.Finding?
        var since = Duration.zero
        for await input in hearing.inputs {
            switch input {
            case let .transcript(.partial(text)), let .transcript(.final(text)):
                // The first words come late, so they are not from the app.
                if echo == .unknown, isSilent(hearing) {
                    echo = .none
                }
                heardOverAnswer = text
                hearing.text = text
                let spoken = interruption?.spoken ?? "\(answer) \(errorSentence)"
                echo = OverheardSpeech.learn(from: text, answer: spoken, before: echo)
                let new = OverheardSpeech.find(in: text, answer: spoken, echo: echo)
                overAnswer?.hasWords = new != nil
                transcriber.isWaitingForTheUser = new == nil
                hearing.wearing = new == nil ? nil : hearing.wearing ?? voice.wearing
                if let new {
                    // The words must stay, not be the same: more of them come all the time.
                    since = finding == nil ? clock.now() : since
                    hearing.timers.start(.interruption, after: max(.zero, since + new.settle - clock.now()))
                } else {
                    hearing.timers.stop(.interruption)
                }
                finding = new
            case let .timerFired(timer, id):
                if hearing.timers.isRunning(timer, id: id), finding != nil {
                    hearing.timers.stop(timer)
                    return true
                }
            case .transcriberFinished, .transcriberFailed, .released:
                return false
            }
        }
        return false
    }

    // MARK: Audio session events

    /// Why the audio session stopped the running turn.
    private enum SessionStop {
        /// A phone call or another app took the audio, or iOS restarted its media services.
        /// iOS has already deactivated the session.
        case interrupted
        /// The device in use went away, for example the glasses were folded. The session is still active.
        case routeLost
    }

    private func handle(_ event: AudioSessionEvent) {
        // The turn stops first. Then armed mode sees a turn that ends.
        defer {
            voice.handle(event)
        }
        switch event {
        case .interruptionBegan:
            stopTurn(because: .interrupted)
        case .routeChanged(_, reason: .oldDeviceUnavailable):
            stopTurn(because: .routeLost)
        case .mediaServicesReset:
            // The voice and the recogniser of the running turn are dead, and the session is gone, as after an interruption.
            stopTurn(because: .interrupted)
            speaker.rebuild()
        case .routeChanged, .inputsChanged, .interruptionEnded:
            // A new device or another route change does not stop the turn. `VoiceSession` looks for the glasses. After an interruption
            // the user starts a new turn, so its end changes nothing either.
            break
        }
    }

    /// Stops the running turn at once. Nothing more is spoken, because the glasses may not play it any more,
    /// and no failure is set.
    ///
    /// The turn task then cleans up as for every other end of a turn: it stops the engine, releases the session
    /// unless iOS has done it already, and goes to idle. So the state stays busy until the session is released,
    /// and a new turn cannot start while the old one still releases it.
    private func stopTurn(because reason: SessionStop) {
        // In idle there is nothing to stop. A turn that an event has stopped already is not stopped again.
        guard let turnTask, sessionStop == nil else {
            return
        }
        sessionStop = reason
        // The voice stops first, also an error sentence.
        speaker.stopNow()
        // This cancels the transcriber, the answer stream, a recording or a cue that plays.
        turnTask.cancel()
    }

    // MARK: Listening

    /// How the listening phase ended.
    private enum ListeningOutcome {
        /// The question, without white space at the start and the end. It is never empty.
        case question(String, TurnVoice)
        /// No words came, or only white space.
        case nothingHeard
        /// The recognition that went on after an answer has ended, and the user has not spoken yet. A new one must start.
        case recogniserEnded
        case failed(TurnFailure)
    }

    /// Runs the transcriber and the three timers until the question is final (ADR 0020). After an interruption the transcriber runs
    /// already, and the words before the first one of the user are not part of the question (ADR 0052).
    ///
    /// The transcript updates and the fired timers arrive in one stream, and this loop reads them
    /// one at a time. So a timer and a text update never change the state at the same moment.
    /// When listening ends, for any reason, the transcriber is cancelled and every timer stops.
    /// Returns nil when the turn task is cancelled. Then the inputs that wait in the stream are not read.
    private func listen(locale: String, isFollowUp: Bool, after interruption: Interruption?) async -> ListeningOutcome? {
        let hearing = interruption?.hearing ?? Hearing(transcriber: transcriber, locale: locale, clock: clock)
        defer {
            hearing.stop()
        }

        let limits = currentLimits()
        hearing.timers.start(.noSpeech, after: limits.noSpeech)
        var heardWords = false
        /// When the last new words came.
        var lastWords = Duration.zero
        /// How long the silence must still last until the text is the question.
        func silenceLeft() -> Duration {
            let now = clock.now()
            let lastVoice = transcriber.timeSinceVoice.map { now - $0 }
            return limits.endOfQuestion(transcript, locale: locale, lastWords: lastWords, lastVoice: lastVoice) - now
        }
        /// The words before the first one of the user. Nil until the user speaks. When the glasses do not hear the app, every word
        /// after a silent answer is from the user. Else the last words of the answer can come late.
        var before: [Substring]? = interruption?.hearing.text.isEmpty == true && echo == .none ? [] : nil
        /// The text without the voice of the app.
        func own(_ heard: String, after interruption: Interruption) -> String {
            let words = heard.split(whereSeparator: \.isWhitespace)
            // The recogniser can write the words before in another way, such as "5:30" for "five thirty". Then the first word moves.
            if before == nil || !words.starts(with: before ?? []) {
                let start = words.prefix((before ?? words).count + 20).joined(separator: " ")
                if let new = OverheardSpeech.find(in: start, answer: interruption.spoken, echo: echo) {
                    before = Array(words.prefix(new.firstWord))
                }
            }
            return before.map { words.dropFirst($0.count).joined(separator: " ") } ?? ""
        }
        /// "Stop" over the answer has done its work, so it is not part of a question that comes after it.
        var hasStopped = false
        /// Takes the text of the question so far.
        func hear(_ heard: String) {
            var text = if let interruption { own(heard, after: interruption) } else { heard }
            if hasStopped, !OverheardSpeech.asksNothing(text) {
                text = OverheardSpeech.question(after: text)
            }
            guard text != transcript else {
                return
            }
            let words = SpokenText.words(in: text)
            let hasNewWords = words != SpokenText.words(in: transcript)
            transcript = text
            // Text without words is not speech: it starts no timer, so the no-speech limit still holds. The same for "stop" over
            // an answer: the user may ask in a moment.
            guard !words.isEmpty, interruption == nil || !OverheardSpeech.asksNothing(text) else {
                return
            }
            if !heardWords {
                heardWords = true
                hearing.wearing = hearing.wearing ?? voice.wearing
                hearing.timers.stop(.noSpeech)
                hearing.timers.start(.longestSentence, after: limits.longestSentence)
            }
            // The recogniser adds punctuation while the user is silent. That is not speech, but it can end the sentence.
            if hasNewWords {
                lastWords = clock.now()
            }
            hearing.timers.start(.silence, after: silenceLeft())
        }
        /// The first words came while the app spoke.
        var isOverAnswer = false
        if let interruption {
            hear(interruption.hearing.text)
            hasStopped = OverheardSpeech.asksNothing(transcript)
            isOverAnswer = !transcript.isEmpty && !hasStopped
            if !isOverAnswer, !interruption.hearing.text.isEmpty {
                // The question is still to come, and "stop" is not part of it.
                _ = transcriber.takeVoice()
                hearing.wearing = nil
            }
        }
        // The stream ends only when the task is cancelled, because `hearing.stop()` runs in `defer`.
        for await input in hearing.inputs {
            // An input that was already on its way when the turn was cancelled is dropped.
            guard !Task.isCancelled else {
                return nil
            }
            switch input {
            case let .transcript(.partial(text)):
                hear(text)
            case let .transcript(.final(text)):
                hear(text)
                return endOfSpeech(of: hearing, isInterruption: interruption != nil, isOverAnswer: isOverAnswer)
            case .transcriberFinished where interruption != nil && !heardWords,
                 .transcriberFailed where interruption != nil && !heardWords:
                return .recogniserEnded
            case .transcriberFinished:
                // The recogniser stopped without a final text. The text so far is the question.
                return endOfSpeech(of: hearing, isInterruption: interruption != nil, isOverAnswer: isOverAnswer)
            case .released:
                continue
            case let .transcriberFailed(description):
                lastTranscriberError = description
                // After an answer the user often says nothing, and the recogniser may then fail instead of
                // reporting no speech. That is the end of the conversation, not an error to speak.
                if isFollowUp {
                    return endOfSpeech(of: hearing, isInterruption: interruption != nil, isOverAnswer: isOverAnswer)
                }
                return .failed(.transcriber(description))
            case let .timerFired(timer, id):
                guard hearing.timers.isRunning(timer, id: id) else {
                    // The timer was restarted or stopped after it fired.
                    continue
                }
                // The user may have made a sound without words since the timer started.
                let left = silenceLeft()
                if timer == .silence, left > .zero {
                    hearing.timers.start(.silence, after: left)
                    continue
                }
                // Silence and the longest sentence make the text final. With no speech, it is empty.
                return endOfSpeech(of: hearing, isInterruption: interruption != nil, isOverAnswer: isOverAnswer)
            }
        }
        return nil
    }

    /// Makes the transcript the question, and records the end of speech. After silence, this runs when the
    /// silence wait has ended, so the stamp comes that long after the last words (ADR 0030, ADR 0051).
    private func endOfSpeech(of hearing: Hearing, isInterruption: Bool, isOverAnswer: Bool) -> ListeningOutcome {
        var question = transcript.trimmingCharacters(in: .whitespacesAndNewlines)
        // "Stop" over an answer has done its work, and "Hey Aternis" before a question is not part of it.
        if isInterruption {
            question = OverheardSpeech.asksNothing(question) ? "" : WakePhrase.textAfter(in: question) ?? question
        }
        guard !question.isEmpty else {
            // The gateway rejects an empty text, so it is not sent.
            return .nothingHeard
        }
        timings?.endOfSpeech = clock.now() - turnStart
        let sound = transcriber.takeVoice().pcm()
        let wearing = hearing.wearing ?? voice.wearing
        return .question(question, TurnVoice(data: sound, wearing: wearing, isOverAnswer: isOverAnswer))
    }
}

/// What became of a piece of news (ADR 0066).
enum NewsOutcome {
    /// The user has heard it, or at least its beginning.
    case told
    /// The gateway has nothing to say about it any more.
    case nothingToSay
    /// Nothing was heard: the moment was bad, or something else went first.
    case waits
    /// Nothing was heard, because the gateway or the connection failed.
    case failed
}

/// News whose first words are there. The rest is still in the stream.
private struct FetchedNews {
    let request: TurnRequest
    let events: AsyncThrowingStream<TurnEvent, any Error>
    let firstText: String
}

/// What the user said over an answer, or just before its end (ADR 0052).
private struct Interruption {
    /// Goes on for the question, so no word is lost.
    let hearing: Hearing
    /// Reads `hearing` until it has seen `released`. Two tasks must not read a stream together.
    let reader: Task<Void, Never>
    /// What the app said, to know its voice.
    let spoken: String
}

/// The transcriber at work. Its texts and the fired timers arrive in one stream.
@MainActor
private final class Hearing {
    let inputs: AsyncStream<ListeningInput>
    let start: Duration
    var timers: ListeningTimers
    /// What was heard over an answer, also from the app. Empty when nobody spoke.
    var text = ""
    /// `VoiceSession.wearing` at the first words of the user. The glasses can come off before the last ones (ADR 0065).
    var wearing: String?
    private let continuation: AsyncStream<ListeningInput>.Continuation
    private let transcriber: any Transcriber
    private let forwarder: Task<Void, Never>

    init(transcriber: any Transcriber, locale: String, clock: any TurnClock) {
        let (inputs, continuation) = AsyncStream.makeStream(of: ListeningInput.self)
        self.inputs = inputs
        self.continuation = continuation
        self.transcriber = transcriber
        start = clock.now()
        timers = ListeningTimers(clock: clock, inputs: continuation)
        forwarder = Task { [updates = transcriber.transcribe(locale: locale)] in
            do {
                for try await update in updates {
                    continuation.yield(.transcript(update))
                }
                continuation.yield(.transcriberFinished)
            } catch {
                continuation.yield(.transcriberFailed(String(describing: error)))
            }
        }
    }

    /// Asks the task that reads `inputs` to stop, so that another one can.
    func release() {
        continuation.yield(.released)
    }

    func stop() {
        forwarder.cancel()
        timers.stopAll()
        continuation.finish()
        transcriber.cancel()
    }
}

/// One thing that happened while listening.
private enum ListeningInput: Sendable {
    case transcript(TranscriptUpdate)
    /// The transcriber's stream ended without a final text.
    case transcriberFinished
    /// The answer has ended, so another task reads from now on.
    case released
    /// The transcriber's stream threw. The text is the error, for logs.
    case transcriberFailed(String)
    /// A timer fired. `id` tells which start of the timer it was.
    case timerFired(ListeningTimer, id: Int)
}

private enum ListeningTimer: Sendable, Hashable {
    /// Restarts with every new word, and after a voice without words.
    case silence
    /// Starts at the first words.
    case longestSentence
    /// Runs from the start of listening until the first words.
    case noSpeech
    /// Runs while words of the user stay in what is heard over the answer.
    case interruption
}

/// The running timers of the listening phase. A timer sleeps on the clock, then sends
/// `.timerFired` with the number of its start. A restart gives the timer a new number,
/// so the listening loop can ignore a timer that fired just before it was restarted or stopped.
@MainActor
private struct ListeningTimers {
    private let clock: any TurnClock
    private let inputs: AsyncStream<ListeningInput>.Continuation
    private var running: [ListeningTimer: (id: Int, task: Task<Void, Never>)] = [:]
    private var lastID = 0

    init(clock: any TurnClock, inputs: AsyncStream<ListeningInput>.Continuation) {
        self.clock = clock
        self.inputs = inputs
    }

    /// Starts the timer, or starts it again from zero.
    mutating func start(_ timer: ListeningTimer, after duration: Duration) {
        running[timer]?.task.cancel()
        lastID += 1
        let id = lastID
        let task = Task { [clock, inputs] in
            do {
                try await clock.sleep(for: duration)
            } catch {
                // The clock throws only when the timer was stopped or restarted.
                return
            }
            inputs.yield(.timerFired(timer, id: id))
        }
        running[timer] = (id, task)
    }

    mutating func stop(_ timer: ListeningTimer) {
        running.removeValue(forKey: timer)?.task.cancel()
    }

    mutating func stopAll() {
        for (_, timer) in running {
            timer.task.cancel()
        }
        running = [:]
    }

    /// True when the timer runs and `id` is the number of its last start.
    func isRunning(_ timer: ListeningTimer, id: Int) -> Bool {
        running[timer]?.id == id
    }
}
