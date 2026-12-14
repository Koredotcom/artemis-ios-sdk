import Foundation

#if canImport(ArtemisSocketSDK)
    import ArtemisSocketSDK
#endif

/// The audio side of a realtime voice conversation: microphone capture and reply playback.
@MainActor protocol VoiceConversationAudio: AnyObject {
    /// Reply playback started (true) or drained (false).
    var onSpeakingChange: ((Bool) -> Void)? { get set }
    /// The system took the audio session (a phone call, Siri, an alarm).
    var onInterrupted: (() -> Void)? { get set }
    /// Starts capture; `onFrame` receives base64 PCM16 frames (24 kHz, mono) on the main actor.
    func start(onFrame: @escaping @MainActor (String) -> Void) async throws
    /// Queues PCM16 reply audio (24 kHz, mono, little-endian) for gapless playback.
    func enqueue(_ pcm16: Data)
    /// Drops queued reply audio (barge-in).
    func interrupt()
    /// Stops capture and playback and returns the audio session.
    func stop()
}

enum VoiceConversationError: LocalizedError, Equatable {
    case notConnected
    case alreadyActive
    case microphoneDenied
    case startTimedOut
    case server(String)
    case unsupportedMode(String)
    /// An older Runtime cannot tell two attempts on one connection apart (Web SDK `LegacyVoiceRetryError`).
    case retryUnavailable
    case audioFailed(String)

    var errorDescription: String? {
        switch self {
        case .notConnected: return "Not connected to the platform"
        case .alreadyActive: return "Voice is already active"
        case .microphoneDenied: return "Microphone permission denied"
        case .startTimedOut: return "Voice start acknowledgement timed out"
        case .server(let message): return message
        case .unsupportedMode(let mode): return "Voice mode \"\(mode)\" is not supported on iOS"
        case .retryUnavailable:
            return "Voice cannot safely restart on this connection. Continue with text or explicitly start a new session to use voice again."
        case .audioFailed(let message): return message
        }
    }
}

/// Realtime speech-to-speech conversation, ported from the Web SDK `VoiceClient`.
///
/// `start()` sends `voice_start` and waits up to 5 s for `voice_started`. In realtime mode it then
/// streams microphone audio as `voice_audio` frames (nothing while muted) and plays the model's
/// `voice_realtime_audio`. The Runtime does turn detection; `voice_barge_in_ack` drops queued audio.
/// `stop()` sends `voice_stop`; a lost connection stops without it. The SDK socket offers realtime
/// voice only, so the Web SDK's client-VAD pipeline mode is not ported.
@MainActor final class VoiceConversationClient {
    nonisolated static let startTimeout: TimeInterval = 5
    nonisolated static let legacyStopTimeout: TimeInterval = 5

    private(set) var state: VoiceState = .idle
    private(set) var mode: VoiceMode = .pipeline
    private(set) var capabilities: VoiceSessionCapabilities?
    private(set) var isMuted = false
    private(set) var currentTranscript = ""
    private(set) var lastError: VoiceConversationError?

    /// Called after any published value above changes.
    var onChange: (() -> Void)?

    private final class Attempt {
        let sessionId: String
        let id: String?
        let lifecycle: Int
        var awaitingAck = true
        var serverRejected = false

        init(sessionId: String, id: String?, lifecycle: Int) {
            self.sessionId = sessionId
            self.id = id
            self.lifecycle = lifecycle
        }
    }

    private enum LegacyPhase { case active, ambiguous, stopping }
    private struct LegacyAttempt {
        let lifecycle: Int
        let sessionId: String
        var phase: LegacyPhase
    }

    private let send: (VoiceClientMessage) throws -> Void
    private let sessionId: () -> String?
    private let isConnected: () -> Bool
    private let supportsAttemptIds: () -> Bool
    private let requestPermission: () async -> Bool
    private let makeAudio: () -> VoiceConversationAudio?
    private let startTimeout: TimeInterval
    private let legacyStopTimeout: TimeInterval

    private var attempt: Attempt?
    private var audio: VoiceConversationAudio?
    private var lifecycle = 0
    private var startWaiter: CheckedContinuation<Void, Error>?
    private var startTimeoutTask: Task<Void, Never>?
    private var legacy: LegacyAttempt?
    private var legacyWaiters: [Int: CheckedContinuation<Bool, Never>] = [:]
    private var nextLegacyWaiter = 0
    private static var attemptSequence = 0

    init(
        send: @escaping (VoiceClientMessage) throws -> Void,
        sessionId: @escaping () -> String?,
        isConnected: @escaping () -> Bool,
        supportsAttemptIds: @escaping () -> Bool,
        requestPermission: @escaping () async -> Bool,
        makeAudio: @escaping () -> VoiceConversationAudio?,
        startTimeout: TimeInterval = VoiceConversationClient.startTimeout,
        legacyStopTimeout: TimeInterval = VoiceConversationClient.legacyStopTimeout
    ) {
        self.send = send
        self.sessionId = sessionId
        self.isConnected = isConnected
        self.supportsAttemptIds = supportsAttemptIds
        self.requestPermission = requestPermission
        self.makeAudio = makeAudio
        self.startTimeout = startTimeout
        self.legacyStopTimeout = legacyStopTimeout
    }

    var isActive: Bool { state != .idle && state != .error }

    // MARK: - Start and stop

    /// Starts a conversation. Returns without error when `stop()` cancels the start.
    func start() async throws {
        guard state == .idle else { throw VoiceConversationError.alreadyActive }
        guard isConnected(), let sessionId = sessionId(), !sessionId.isEmpty else {
            throw VoiceConversationError.notConnected
        }
        lifecycle += 1
        let token = lifecycle
        lastError = nil
        setState(.connecting)

        do {
            try await waitForLegacyAvailability(token)
            guard lifecycle == token else { return }
            let granted = await requestPermission()
            guard lifecycle == token else { return }
            guard granted else { throw VoiceConversationError.microphoneDenied }

            try await waitForLegacyAvailability(token)
            guard lifecycle == token else { return }
            let correlated = supportsAttemptIds()
            if !correlated {
                guard legacy == nil else { throw VoiceConversationError.retryUnavailable }
                legacy = LegacyAttempt(lifecycle: token, sessionId: sessionId, phase: .active)
            }
            let attempt = Attempt(
                sessionId: sessionId, id: correlated ? Self.makeAttemptId() : nil, lifecycle: token)
            self.attempt = attempt

            try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<Void, Error>) in
                startWaiter = continuation
                startTimeoutTask = Task { [weak self, startTimeout] in
                    try? await Task.sleep(nanoseconds: UInt64(startTimeout * 1_000_000_000))
                    guard !Task.isCancelled else { return }
                    self?.finishStartWait(VoiceConversationError.startTimedOut)
                }
                do {
                    try send(.start(sessionId: sessionId, attemptId: attempt.id))
                } catch {
                    finishStartWait(error)
                }
            }
            guard lifecycle == token else { return }
            guard mode == .realtime else { throw VoiceConversationError.unsupportedMode(mode.rawValue) }
            guard let audio = makeAudio() else {
                throw VoiceConversationError.audioFailed("Voice audio is not available on this device")
            }
            self.audio = audio
            audio.onSpeakingChange = { [weak self, weak audio] speaking in
                guard let self, let audio, self.audio === audio, self.owns(attempt) else { return }
                self.setState(speaking ? .speaking : .ready)
            }
            audio.onInterrupted = { [weak self, weak audio] in
                guard let self, let audio, self.audio === audio else { return }
                self.stop()
            }
            try await audio.start { [weak self] frame in self?.sendAudio(frame, for: attempt) }
            guard lifecycle == token else {
                audio.stop()
                return
            }
            setState(.ready)
        } catch {
            // A start that stop() cancelled ends quietly, as in the Web SDK.
            guard lifecycle == token else { return }
            let failure = Self.voiceError(error)
            let failed = attempt
            attempt = nil
            lifecycle += 1
            if let failed { markLegacyStopped(failed) }
            releaseAudio()
            if let failed, failed.id != nil || !failed.serverRejected { notifyStop(failed) }
            resetConversation()
            lastError = failure
            setState(.error)
            throw failure
        }
    }

    /// Ends the conversation and tells the Runtime (`voice_stop`).
    func stop() { stopInternal(notifyServer: true) }

    /// The socket closed: release audio without sending `voice_stop` on a replacement connection.
    func connectionLost() {
        stopInternal(notifyServer: false)
        retireLegacy()
    }

    func dispose() {
        stopInternal(notifyServer: true)
        onChange = nil
    }

    func setMuted(_ muted: Bool) {
        guard isMuted != muted else { return }
        isMuted = muted
        onChange?()
    }

    @discardableResult func toggleMute() -> Bool {
        setMuted(!isMuted)
        return isMuted
    }

    private func stopInternal(notifyServer: Bool) {
        let stopped = attempt
        attempt = nil
        lifecycle += 1
        if let stopped { markLegacyStopped(stopped) }
        finishStartWait(CancellationError())
        releaseAudio()
        if notifyServer, let stopped { notifyStop(stopped) }
        resetConversation()
        lastError = nil
        if state != .idle { setState(.idle) } else { onChange?() }
    }

    private func resetConversation() {
        mode = .pipeline
        capabilities = nil
        currentTranscript = ""
    }

    private func releaseAudio() {
        guard let audio else { return }
        self.audio = nil
        audio.onSpeakingChange = nil
        audio.onInterrupted = nil
        audio.stop()
    }

    private func notifyStop(_ attempt: Attempt) {
        guard isConnected() else { return }
        try? send(.stop(sessionId: attempt.sessionId, attemptId: attempt.id))
    }

    private func sendAudio(_ frame: String, for attempt: Attempt) {
        guard !isMuted, owns(attempt), !attempt.awaitingAck else { return }
        try? send(.audio(sessionId: attempt.sessionId, audio: frame, attemptId: attempt.id))
    }

    private func finishStartWait(_ error: Error?) {
        startTimeoutTask?.cancel()
        startTimeoutTask = nil
        guard let waiter = startWaiter else { return }
        startWaiter = nil
        if let error { waiter.resume(throwing: error) } else { waiter.resume() }
    }

    // MARK: - Server frames

    func handle(_ frame: VoiceServerFrame) {
        observeLegacy(frame)
        guard let attempt, owns(attempt), matches(frame, attempt) else { return }
        if attempt.awaitingAck {
            switch frame.event {
            case .started(let mode, let capabilities):
                attempt.awaitingAck = false
                self.mode = mode
                self.capabilities = capabilities
                finishStartWait(nil)
            case .error(let message):
                attempt.awaitingAck = false
                attempt.serverRejected = true
                finishStartWait(VoiceConversationError.server(message))
            default:
                break
            }
            return
        }
        guard !attempt.serverRejected else { return }

        switch frame.event {
        case .transcription(let text, let isFinal, _):
            currentTranscript = text
            setState(isFinal ? .processing : .listening)
            onChange?()
        case .responseStart:
            setState(.speaking)
        case .responseEnd:
            setState(.ready)
        case .speaking(let speaking):
            setState(speaking ? .speaking : .ready)
        case .processing:
            setState(.processing)
        case .error(let message):
            // A mid-call error is reported; the call itself carries on, as in the Web SDK.
            lastError = .server(message)
            onChange?()
        case .realtimeAudio(let pcm16):
            guard mode == .realtime else { return }
            audio?.enqueue(pcm16)
        case .realtimeTranscript(let text, let role, _):
            guard mode == .realtime, role == .user else { return }
            currentTranscript = text
            onChange?()
        case .bargeInAck:
            audio?.interrupt()
            if state == .speaking || state == .processing {
                setState(mode == .realtime ? .ready : .listening)
            }
        case .responseChunk, .started, .stopped:
            break
        }
    }

    private func owns(_ attempt: Attempt) -> Bool {
        self.attempt === attempt && lifecycle == attempt.lifecycle
    }

    private func matches(_ frame: VoiceServerFrame, _ attempt: Attempt) -> Bool {
        (frame.sessionId == nil || frame.sessionId == attempt.sessionId)
            && frame.voiceAttemptId == attempt.id
    }

    private func setState(_ next: VoiceState) {
        guard state != next else { return }
        state = next
        onChange?()
    }

    // MARK: - Older Runtime without voice attempt IDs (Web SDK LegacyVoiceFence)

    private func waitForLegacyAvailability(_ token: Int) async throws {
        while lifecycle == token, !supportsAttemptIds(), let current = legacy {
            guard current.phase == .stopping else { throw VoiceConversationError.retryUnavailable }
            guard await waitForLegacyStop() else { throw VoiceConversationError.retryUnavailable }
        }
    }

    private func waitForLegacyStop() async -> Bool {
        nextLegacyWaiter += 1
        let key = nextLegacyWaiter
        return await withCheckedContinuation { continuation in
            legacyWaiters[key] = continuation
            Task { [weak self, legacyStopTimeout] in
                try? await Task.sleep(nanoseconds: UInt64(legacyStopTimeout * 1_000_000_000))
                self?.legacyWaiters.removeValue(forKey: key)?.resume(returning: false)
            }
        }
    }

    private func markLegacyStopped(_ attempt: Attempt) {
        guard attempt.id == nil, var current = legacy, current.lifecycle == attempt.lifecycle,
            current.phase == .active
        else { return }
        // An older Runtime handles start and stop asynchronously: a stop before the start was
        // acknowledged cannot prove the start will not complete later on this connection.
        current.phase = !attempt.awaitingAck && !attempt.serverRejected ? .stopping : .ambiguous
        legacy = current
    }

    private func observeLegacy(_ frame: VoiceServerFrame) {
        guard let current = legacy, current.phase == .stopping, case .stopped = frame.event,
            frame.voiceAttemptId == nil, frame.sessionId == current.sessionId
        else { return }
        retireLegacy()
    }

    private func retireLegacy() {
        legacy = nil
        let waiters = legacyWaiters.values
        legacyWaiters.removeAll()
        for waiter in waiters { waiter.resume(returning: true) }
    }

    private static func makeAttemptId() -> String {
        attemptSequence += 1
        let millis = Int(Date().timeIntervalSince1970 * 1000)
        return "voice-\(String(millis, radix: 36))-\(attemptSequence)"
    }

    private static func voiceError(_ error: Error) -> VoiceConversationError {
        if let error = error as? VoiceConversationError { return error }
        return .audioFailed(error.localizedDescription)
    }
}
