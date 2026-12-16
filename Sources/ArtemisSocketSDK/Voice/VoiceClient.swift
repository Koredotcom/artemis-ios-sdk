import Combine
import Foundation

/// Real-time voice conversation over the chat session's WebSocket. Create one with
/// `AgentSDK.createVoiceClient(_:)`.
///
/// Ported from the Web SDK `VoiceClient`. `start()` sends `voice_start`; Runtime answers
/// `voice_started` with the voice mode. SDK sessions run in realtime mode: the microphone streams
/// PCM16 at 24 kHz as `voice_audio` frames, the model's PCM16 replies arrive as
/// `voice_realtime_audio`, and transcripts as `voice_realtime_transcript`. The model detects turns
/// and interruptions, so the client runs no voice activity detection.
///
/// Every attempt is correlated with a `voiceAttemptId` when Runtime supports it; older Runtimes are
/// fenced so replies from a stopped attempt are never taken for a new one. A dropped connection
/// ends the call without reusing the replacement socket. Only one call can run on a connection.
///
/// Events are delivered synchronously on the main actor. It is safe to call `stop()` from an event.
@MainActor public final class VoiceClient {
    /// Runtime opens SDK realtime sessions as PCM16 at 24 kHz.
    public nonisolated static let realtimeSampleRate = 24_000
    /// How long `start()` waits for `voice_started`.
    public nonisolated static let startTimeout: TimeInterval = 5

    struct Options {
        /// `FeaturesConfig.enableSpeechToSpeech`.
        var enabled = true
        /// `FeaturesConfig.enableActivityUpdates`.
        var activityUpdates = true
        /// `ChatConfig.enableThoughts`.
        var thoughts = true
        var debug = false
        var startTimeout = VoiceClient.startTimeout
    }

    private final class Attempt {
        let reservation: VoiceReservation
        let generation: Int
        let sessionId: String?
        /// Correlation id, when Runtime announces `voiceAttemptIds`.
        let id: String?
        let legacyFence: LegacyVoiceFence?
        let legacyToken: VoiceReservation?
        var awaitingAck = true
        var serverRejected = false

        init(
            reservation: VoiceReservation, generation: Int, sessionId: String?, id: String?,
            legacyFence: LegacyVoiceFence?, legacyToken: VoiceReservation?
        ) {
            self.reservation = reservation
            self.generation = generation
            self.sessionId = sessionId
            self.id = id
            self.legacyFence = legacyFence
            self.legacyToken = legacyToken
        }
    }

    private static var attemptSequence = 0

    private let transport: VoiceSessionTransport
    private let audio: VoiceAudioDevice
    private let options: Options
    private let eventSubject = PassthroughSubject<VoiceEvent, Never>()

    private var messageSubscription: AnyCancellable?
    private var invalidationSubscription: AnyCancellable?
    private var voiceTransportGeneration: Int?
    private var voiceReservation: VoiceReservation?
    private var stoppingSynchronously = false

    private var startAttempt: VoiceAbortSignal?
    private var activeAttempt: Attempt?
    private var currentTranscript = ""
    private var hasMicPermission: Bool?
    private var capabilities: VoiceSessionCapabilities?

    /// The attempt whose microphone and speaker are open.
    private var captureAttempt: Attempt?
    private var playbackAttempt: Attempt?

    /// Every voice event, in order, on the main actor. Finishes when the client is disposed.
    public var events: AnyPublisher<VoiceEvent, Never> { eventSubject.eraseToAnyPublisher() }

    public private(set) var state: VoiceState = .idle
    public private(set) var voiceMode: VoiceMode = .pipeline
    public private(set) var isMuted = false
    public private(set) var isDisposed = false
    public private(set) var lastThought: VoiceThought?
    public private(set) var statusMessage: String?

    public var isActive: Bool { state != .idle && state != .error }
    public var isListening: Bool { state == .listening }
    public var isSpeaking: Bool { state == .speaking }

    public var info: VoiceInfo {
        VoiceInfo(
            state: state, voiceMode: voiceMode, isMuted: isMuted, currentTranscript: currentTranscript,
            hasMicPermission: hasMicPermission, capabilities: capabilities)
    }

    init(transport: VoiceSessionTransport, audio: VoiceAudioDevice, options: Options = Options()) {
        self.transport = transport
        self.audio = audio
        self.options = options
    }

    // MARK: - Public API

    /// Start a voice call. Returns when the microphone is live, or throws a `VoiceError`.
    /// A call that is stopped or loses its connection while starting returns without error.
    public func start() async throws {
        if isDisposed { throw VoiceError.clientDisposed }
        guard options.enabled else {
            throw VoiceError(
                code: .disabled,
                message: "Speech-to-speech voice is not enabled. Set features.enable_speech_to_speech to true.")
        }
        guard transport.isConnected() else {
            throw VoiceError(code: .notConnected, message: "Not connected to the platform")
        }
        guard state == .idle else {
            throw VoiceError(code: .invalidState, message: "Cannot start voice from state: \(state.rawValue)")
        }

        let generation = transport.connectionGeneration
        let sessionId = transport.getSessionId()
        guard let reservation = transport.claimVoiceOwnership(generation: generation, sessionId: sessionId) else {
            emit(.error(.connectionBusy))
            throw VoiceError.connectionBusy
        }
        voiceReservation = reservation
        let signal = VoiceAbortSignal()
        startAttempt = signal
        // A cancelled attempt may finish after a replacement has started.
        defer { if startAttempt === signal { startAttempt = nil } }
        watchTransport(generation: generation, sessionId: sessionId, reservation: reservation)
        setState(.connecting)

        func current() -> Bool {
            isStartCurrent(signal, generation: generation, sessionId: sessionId, reservation: reservation)
        }

        do {
            guard current() else { return }
            try await waitForLegacyVoiceAvailability(
                signal, generation: generation, sessionId: sessionId, reservation: reservation)
            guard current() else { return }

            log("Requesting microphone permission")
            let granted = await audio.requestMicrophonePermission()
            guard current() else { return }
            guard granted else {
                hasMicPermission = false
                emit(.micPermissionDenied)
                throw VoiceError(code: .micPermissionDenied, message: "Microphone permission denied")
            }
            hasMicPermission = true

            try await waitForLegacyVoiceAvailability(
                signal, generation: generation, sessionId: sessionId, reservation: reservation)
            guard current() else { return }

            let attempt: Attempt
            if transport.sessionCapabilities?["voiceAttemptIds"] as? Bool == true {
                attempt = Attempt(
                    reservation: reservation, generation: generation, sessionId: sessionId,
                    id: Self.makeAttemptId(), legacyFence: nil, legacyToken: nil)
            } else {
                let fence = transport.legacyVoiceFence
                attempt = Attempt(
                    reservation: reservation, generation: generation, sessionId: sessionId, id: nil,
                    legacyFence: fence, legacyToken: try fence.begin(sessionId: sessionId))
            }
            activeAttempt = attempt
            setupMessageHandlers()

            // Runtime answers voice_start with voice_started (with the voice mode).
            var start: [String: Any] = ["type": "voice_start"]
            if let sessionId { start["sessionId"] = sessionId }
            try await waitForVoiceStarted(signal, attempt) {
                try transport.send(.raw(start.merging(attemptEnvelope(attempt)) { _, new in new }))
            }
            guard current() else { return }

            guard voiceMode == .realtime else {
                throw VoiceError(
                    code: .modeUnsupported,
                    message:
                        "Runtime offered pipeline voice, which this SDK does not support. Enable realtime voice for this deployment."
                )
            }
            // Stream the microphone to Runtime (it forwards to the realtime model) and play the
            // model's PCM16 back.
            await initRealtimePlayer(attempt)
            try await initRealtimeCapture(attempt)

            guard current() else { return }
            setState(.ready)
            guard current() else { return }
            emit(.ready)
            log("Voice started", ["mode": voiceMode.rawValue])
        } catch {
            guard current() else { return }
            signal.abort()
            let failedAttempt = activeAttempt
            activeAttempt = nil
            stoppingSynchronously = true
            detachTransport()
            if let failedAttempt { markLegacyVoiceStopped(failedAttempt) }
            teardownMessageHandlers()
            _ = releaseAudio()
            if let failedAttempt, failedAttempt.id != nil || !failedAttempt.serverRejected {
                notifyVoiceStop(failedAttempt)
            }
            releaseVoiceReservation(reservation)
            stoppingSynchronously = false
            resetCall()
            setState(.error)
            let voiceError = Self.asVoiceError(error)
            log("Voice start failed", ["error": voiceError.message])
            emit(.error(voiceError))
            throw voiceError
        }
    }

    /// End the voice call and release the microphone and speaker. Safe to call at any time.
    public func stop() {
        guard !isDisposed else { return }
        stopInternal(notifyServer: true)
    }

    /// Permanently tear down this client and finish `events`; use `stop()` to end a reusable call.
    public func dispose() {
        guard !isDisposed else { return }
        isDisposed = true
        stopInternal(notifyServer: true)
        eventSubject.send(completion: .finished)
    }

    /// Stop sending microphone audio. The call stays open.
    public func mute() {
        guard !isDisposed else { return }
        isMuted = true
        log("Muted")
    }

    public func unmute() {
        guard !isDisposed else { return }
        isMuted = false
        log("Unmuted")
    }

    /// Returns the new muted state.
    @discardableResult public func toggleMute() -> Bool {
        if isMuted { unmute() } else { mute() }
        return isMuted
    }

    // MARK: - Stop

    private func stopInternal(notifyServer: Bool) {
        // A host can call stop from inside a state notification.
        guard !stoppingSynchronously else { return }
        stoppingSynchronously = true
        log("Stopping voice")
        let stoppedAttempt = activeAttempt
        activeAttempt = nil
        if let stoppedAttempt { markLegacyVoiceStopped(stoppedAttempt) }
        let reservation = voiceReservation
        detachTransport()
        startAttempt?.abort()
        startAttempt = nil

        teardownMessageHandlers()
        let audioError = releaseAudio()
        // Keep the reservation until this owner's stop has been sent.
        if notifyServer, let stoppedAttempt { notifyVoiceStop(stoppedAttempt) }
        releaseVoiceReservation(reservation)
        stoppingSynchronously = false
        resetCall()
        setState(.idle)

        if let audioError {
            log("Failed to release voice audio", ["error": audioError.localizedDescription])
            if notifyServer, !isDisposed {
                emit(.error(VoiceError(code: .audioFailed, message: audioError.localizedDescription)))
            }
        }
    }

    private func resetCall() {
        voiceMode = .pipeline
        capabilities = nil
        currentTranscript = ""
    }

    // MARK: - Message handlers

    private func setupMessageHandlers() {
        guard messageSubscription == nil else { return }
        messageSubscription = transport.voiceMessages.sink { [weak self] message in
            self?.handleServerMessage(message)
        }
    }

    private func teardownMessageHandlers() {
        messageSubscription?.cancel()
        messageSubscription = nil
    }

    private func handleServerMessage(_ message: TransportServerMessage) {
        guard !isDisposed else { return }
        let attempt = activeAttempt
        if let attempt, !owns(attempt) || attempt.awaitingAck || attempt.serverRejected { return }
        let type = message.type
        let raw = message.raw
        if type.hasPrefix("voice_") || (type == "transcription" && attempt?.id != nil),
            attempt != nil || Self.value(raw["voiceAttemptId"]) != nil,
            attempt.map({ !matches(message, $0) }) ?? true
        {
            return
        }

        switch type {
        case "transcription":
            handleTranscription(
                Self.string(raw["text"]), isFinal: raw["isFinal"] as? Bool == true,
                confidence: (raw["confidence"] as? NSNumber)?.doubleValue, attempt: attempt)
        case "voice_response_start":
            setState(.speaking)
            guard isCallbackCurrent(attempt) else { return }
            emit(.responseStart(messageId: raw["messageId"] as? String))
        case "voice_response_chunk":
            emit(.responseChunk(messageId: raw["messageId"] as? String, text: Self.string(raw["text"])))
        case "voice_response_end":
            setState(.ready)
            guard isCallbackCurrent(attempt) else { return }
            emit(.responseEnd(messageId: raw["messageId"] as? String, text: Self.string(raw["text"])))
        case "voice_speaking":
            let speaking = raw["isSpeaking"] as? Bool == true
            setState(speaking ? .speaking : .ready)
            guard isCallbackCurrent(attempt) else { return }
            emit(.speakingChanged(speaking))
        case "voice_error":
            emit(.error(VoiceError(code: .serverError, message: Self.voiceMessageError(raw))))
        case "voice_barge_in_ack":
            log("Barge-in acknowledged by server")
            handleServerBargeInAck(attempt)
        case "voice_processing":
            setState(.processing)
        case "voice_realtime_audio":
            guard voiceMode == .realtime, let attempt, playbackAttempt === attempt,
                let pcm16 = Self.decodeAudio(raw["audio"])
            else { return }
            audio.enqueuePlayback(pcm16)
            guard isCallbackCurrent(attempt) else { return }
            emit(.realtimeAudio(pcm16))
        case "voice_realtime_transcript":
            guard voiceMode == .realtime else { return }
            let text = Self.string(raw["text"])
            let role: VoiceTranscriptRole = raw["role"] as? String == "assistant" ? .assistant : .user
            let isFinal = raw["isFinal"] as? Bool == true
            emit(.realtimeTranscript(text: text, role: role, isFinal: isFinal))
            guard isCallbackCurrent(attempt) else { return }
            // Also report standard transcription events for compatibility.
            if role == .user {
                currentTranscript = text
                emit(.transcription(text: text, isFinal: isFinal, confidence: 1))
                if isFinal { emit(.transcriptionFinal(text: text, confidence: 1)) }
            }
        case "trace_event":
            handleTraceEvent(raw)
        default:
            break
        }
    }

    private func handleTranscription(_ text: String, isFinal: Bool, confidence: Double?, attempt: Attempt?) {
        currentTranscript = text
        if isFinal {
            setState(.processing)
            guard isCallbackCurrent(attempt) else { return }
            emit(.transcriptionFinal(text: text, confidence: confidence ?? 1))
        } else {
            setState(.listening)
            guard isCallbackCurrent(attempt) else { return }
            emit(.transcription(text: text, isFinal: false, confidence: confidence))
        }
    }

    private func handleServerBargeInAck(_ attempt: Attempt?) {
        if playbackAttempt != nil { audio.interruptPlayback() }
        guard isCallbackCurrent(attempt) else { return }
        if state == .speaking || state == .processing {
            setState(voiceMode == .realtime ? .ready : .listening)
        }
        guard isCallbackCurrent(attempt) else { return }
        emit(.speakingChanged(false))
    }

    private func handleTraceEvent(_ raw: [String: Any]) {
        let event: [String: Any]
        if let nested = raw["event"] as? [String: Any] {
            event = nested
        } else if let eventType = raw["eventType"] as? String, !eventType.isEmpty {
            event = raw.merging(["type": eventType]) { _, new in new }
        } else {
            return
        }
        guard let type = event["type"] as? String else { return }
        let data = event["data"] as? [String: Any] ?? event
        let scope = transport.getScope()
        let showActivityUpdates = options.activityUpdates && scope?.showActivityUpdates == true
        let policy = VoiceActivityPolicy(scope?.activityVisibilityPolicy.mapValues(\.value))

        func read(_ key: String, _ fallbackKey: String? = nil) -> String {
            if let value = (data[key] ?? event[key]) as? String, !value.isEmpty { return value }
            guard let fallbackKey else { return "" }
            return (data[fallbackKey] ?? event[fallbackKey]) as? String ?? ""
        }

        switch type {
        case "tool_thought":
            guard showActivityUpdates, options.thoughts, policy.shows(.thoughtSummaries) else { return }
            let thought = VoiceThought(
                thought: policy.trim(read("thought")), reasoning: policy.trim(read("reasoning")),
                toolName: policy.exposeToolNames ? read("toolName") : "",
                agent: policy.exposeAgentNames ? read("agentName", "agent") : "")
            lastThought = thought
            emit(.thought(thought))
        case "status_update":
            guard showActivityUpdates, policy.shows(.fillers) else { return }
            let text = policy.trim(read("text"))
            statusMessage = text
            let operation = read("operation")
            let fillerId = read("fillerId")
            let turnId = read("turnId")
            emit(.statusUpdate(
                text: text, operation: operation.isEmpty ? "general" : operation,
                fillerId: fillerId.isEmpty ? nil : fillerId, turnId: turnId.isEmpty ? nil : turnId))
        case "status_clear":
            guard showActivityUpdates, policy.shows(.fillers) else { return }
            statusMessage = nil
            emit(.statusClear)
        default:
            break
        }
    }

    // MARK: - Realtime audio

    /// Stream the microphone continuously as `voice_audio` frames. The model does turn detection,
    /// so there is no client VAD. A muted call sends nothing.
    private func initRealtimeCapture(_ attempt: Attempt) async throws {
        captureAttempt = attempt
        try await audio.startCapture(sampleRate: Self.realtimeSampleRate) { [weak self, weak attempt] pcm16 in
            guard let self, let attempt, !self.isMuted, self.captureAttempt === attempt, self.owns(attempt),
                !attempt.awaitingAck, let sessionId = attempt.sessionId, !pcm16.isEmpty
            else { return }
            var frame: [String: Any] = [
                "type": "voice_audio", "sessionId": sessionId, "audio": pcm16.base64EncodedString(),
            ]
            frame.merge(self.attemptEnvelope(attempt)) { _, new in new }
            // The socket may close between the ownership check and the send.
            try? self.transport.send(.raw(frame))
        }
    }

    private func initRealtimePlayer(_ attempt: Attempt) async {
        guard playbackAttempt == nil else { return }
        // Mark playback ready now: audio may follow voice_started at once, and the device queues it.
        playbackAttempt = attempt
        do {
            try await audio.startPlayback(
                sampleRate: Self.realtimeSampleRate,
                onSpeakingChange: { [weak self, weak attempt] speaking in
                    guard let self, let attempt, self.playbackAttempt === attempt, self.owns(attempt) else {
                        return
                    }
                    self.emit(.speakingChanged(speaking))
                    self.setState(speaking ? .speaking : .ready)
                },
                onInterrupted: { [weak self, weak attempt] in
                    guard let self, let attempt, self.playbackAttempt === attempt, self.owns(attempt) else {
                        return
                    }
                    if self.state == .speaking { self.setState(.ready) }
                    self.emit(.speakingChanged(false))
                })
        } catch {
            log("Failed to start voice playback", ["error": error.localizedDescription])
        }
    }

    /// Close the microphone and speaker of the current attempt. Returns the first failure.
    private func releaseAudio() -> Error? {
        let hadCapture = captureAttempt != nil
        let hadPlayback = playbackAttempt != nil
        captureAttempt = nil
        playbackAttempt = nil
        var failure: Error?
        if hadCapture {
            do { try audio.stopCapture() } catch { failure = error }
        }
        if hadPlayback {
            do { try audio.stopPlayback() } catch { failure = failure ?? error }
        }
        return failure
    }

    // MARK: - Attempt ownership

    private func notifyVoiceStop(_ attempt: Attempt) {
        guard let sessionId = attempt.sessionId,
            transport.isVoiceOwnershipCurrent(
                attempt.reservation, generation: attempt.generation, sessionId: sessionId)
        else { return }
        var frame: [String: Any] = ["type": "voice_stop", "sessionId": sessionId]
        frame.merge(attemptEnvelope(attempt)) { _, new in new }
        do {
            try transport.send(.raw(frame))
        } catch {
            log("Failed to notify platform of voice stop", ["error": error.localizedDescription])
        }
    }

    private func attemptEnvelope(_ attempt: Attempt?) -> [String: Any] {
        guard let id = attempt?.id else { return [:] }
        return ["voiceAttemptId": id]
    }

    private func matches(_ message: TransportServerMessage, _ attempt: Attempt) -> Bool {
        let sessionId = Self.value(message.raw["sessionId"])
        let attemptId = Self.value(message.raw["voiceAttemptId"])
        guard owns(attempt), sessionId == nil || sessionId as? String == attempt.sessionId else { return false }
        if let id = attempt.id { return attemptId as? String == id }
        return attemptId == nil
    }

    private func waitForLegacyVoiceAvailability(
        _ signal: VoiceAbortSignal, generation: Int, sessionId: String?, reservation: VoiceReservation
    ) async throws {
        while true {
            guard isStartCurrent(signal, generation: generation, sessionId: sessionId, reservation: reservation)
            else { return }
            if transport.sessionCapabilities?["voiceAttemptIds"] as? Bool == true { return }
            guard try await transport.legacyVoiceFence.waitUntilAvailable(signal) else { return }
        }
    }

    private func watchTransport(generation: Int, sessionId: String?, reservation: VoiceReservation) {
        voiceTransportGeneration = generation
        invalidationSubscription = transport.connectionInvalidated.sink { [weak self, weak reservation] event in
            guard let self, let reservation, self.voiceReservation === reservation,
                !event.sessionScoped || event.sessionId == sessionId
            else { return }
            self.handleTransportLoss(event.generation)
        }
    }

    private func detachTransport() {
        voiceTransportGeneration = nil
        invalidationSubscription?.cancel()
        invalidationSubscription = nil
    }

    private func releaseVoiceReservation(_ reservation: VoiceReservation?) {
        guard let reservation else { return }
        if voiceReservation === reservation { voiceReservation = nil }
        transport.releaseVoiceOwnership(reservation)
    }

    private func handleTransportLoss(_ generation: Int) {
        guard voiceTransportGeneration == generation else { return }
        // Tear down without notifying: the replacement socket must never carry this call's stop.
        stopInternal(notifyServer: false)
    }

    private func isStartCurrent(
        _ signal: VoiceAbortSignal, generation: Int, sessionId: String?, reservation: VoiceReservation
    ) -> Bool {
        if isDisposed || signal.isAborted || voiceReservation !== reservation { return false }
        if voiceTransportGeneration == generation,
            transport.isVoiceOwnershipCurrent(reservation, generation: generation, sessionId: sessionId)
        {
            return true
        }
        handleTransportLoss(generation)
        return false
    }

    private func owns(_ attempt: Attempt) -> Bool {
        if isDisposed || activeAttempt !== attempt || voiceReservation !== attempt.reservation
            || voiceTransportGeneration != attempt.generation
        {
            return false
        }
        guard
            transport.isVoiceOwnershipCurrent(
                attempt.reservation, generation: attempt.generation, sessionId: attempt.sessionId)
        else {
            handleTransportLoss(attempt.generation)
            return false
        }
        return true
    }

    private func isCallbackCurrent(_ attempt: Attempt?) -> Bool {
        guard !isDisposed else { return false }
        if let attempt { return owns(attempt) }
        return activeAttempt == nil
    }

    private func markLegacyVoiceStopped(_ attempt: Attempt) {
        guard let fence = attempt.legacyFence, let token = attempt.legacyToken else { return }
        fence.stop(token, startupAcknowledged: !attempt.awaitingAck && !attempt.serverRejected)
    }

    private func waitForVoiceStarted(
        _ signal: VoiceAbortSignal, _ attempt: Attempt, send: () throws -> Void
    ) async throws {
        try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<Void, Error>) in
            let waiter = VoiceWaiter(continuation)
            let timeout = Task { @MainActor [startTimeout = options.startTimeout] in
                try? await Task.sleep(nanoseconds: UInt64(startTimeout * 1_000_000_000))
                guard !Task.isCancelled else { return }
                // With or without correlation, no acknowledgement is not readiness.
                waiter.finish(VoiceError(code: .startTimeout, message: "Voice start acknowledgement timed out"))
            }
            waiter.onFinish { timeout.cancel() }
            let subscription = transport.voiceMessages.sink { [weak self, weak attempt] message in
                guard let self, let attempt, self.matches(message, attempt) else { return }
                switch message.type {
                case "voice_started":
                    attempt.awaitingAck = false
                    self.voiceMode = message.raw["voiceMode"] as? String == "realtime" ? .realtime : .pipeline
                    self.capabilities = VoiceFrameNormalizer.capabilities(message.raw["capabilities"])
                    waiter.finish()
                case "voice_error":
                    attempt.awaitingAck = false
                    attempt.serverRejected = true
                    waiter.finish(VoiceError(code: .serverError, message: Self.voiceMessageError(message.raw)))
                default:
                    break
                }
            }
            waiter.onFinish { subscription.cancel() }
            let abortKey = signal.addListener { waiter.finish() }
            waiter.onFinish { signal.removeListener(abortKey) }
            do {
                try send()
            } catch {
                waiter.finish(error)
            }
        }
    }

    // MARK: - Internal

    private func setState(_ next: VoiceState) {
        guard state != next else { return }
        let previous = state
        state = next
        emit(.stateChanged(state: next, previousState: previous))
    }

    private func emit(_ event: VoiceEvent) {
        eventSubject.send(event)
    }

    private func log(_ message: String, _ metadata: [String: Any] = [:]) {
        if options.debug { ArtemisLogger.debug("[Voice] \(message)", metadata: metadata) }
    }

    private static func makeAttemptId() -> String {
        attemptSequence += 1
        let millis = Int(Date().timeIntervalSince1970 * 1000)
        return "voice-\(String(millis, radix: 36))-\(attemptSequence)"
    }

    private static func asVoiceError(_ error: Error) -> VoiceError {
        if let error = error as? VoiceError { return error }
        return VoiceError(code: .audioFailed, message: error.localizedDescription)
    }

    private static func voiceMessageError(_ raw: [String: Any]) -> String {
        let message = raw["message"] as? String ?? raw["error"] as? String
        return message?.isEmpty == false ? message! : "Voice error"
    }

    private static func string(_ value: Any?) -> String { value as? String ?? "" }

    /// JSON `null` reads as absent.
    private static func value(_ value: Any?) -> Any? { value is NSNull ? nil : value }

    private static func decodeAudio(_ value: Any?) -> Data? {
        guard let text = value as? String, !text.isEmpty, let bytes = Data(base64Encoded: text), bytes.count >= 2
        else { return nil }
        return bytes
    }
}

/// The session's activity visibility policy, with the Web SDK defaults.
struct VoiceActivityPolicy {
    enum Category { case fillers, thoughtSummaries }

    var enabled = true
    var fillers = true
    var thoughtSummaries = false
    var exposeToolNames = false
    var exposeAgentNames = false
    var maxTextChars = 240

    init(_ value: [String: Any]?) {
        guard let value, !value.isEmpty else { return }
        enabled = value["enabled"] as? Bool ?? true
        fillers = value["fillers"] as? Bool ?? true
        thoughtSummaries = value["thoughtSummaries"] as? Bool ?? false
        exposeToolNames = value["exposeToolNames"] as? Bool ?? false
        exposeAgentNames = value["exposeAgentNames"] as? Bool ?? false
        if let max = (value["maxTextChars"] as? NSNumber)?.doubleValue, max.isFinite {
            maxTextChars = Swift.min(4000, Swift.max(40, Int(max)))
        }
    }

    func shows(_ category: Category) -> Bool {
        guard enabled else { return false }
        switch category {
        case .fillers: return fillers
        case .thoughtSummaries: return thoughtSummaries
        }
    }

    func trim(_ value: String) -> String {
        guard value.count > maxTextChars else { return value }
        guard maxTextChars > 1 else { return String(value.prefix(maxTextChars)) }
        return "\(value.prefix(maxTextChars - 3))..."
    }
}
