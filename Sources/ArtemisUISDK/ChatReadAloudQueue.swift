import Foundation

#if canImport(ArtemisSocketSDK)
    import ArtemisSocketSDK
#endif

/// Why read-aloud stopped. Matches the Web SDK's stop triggers.
enum ChatReadAloudStopReason: Sendable, Equatable {
    case user
    case dictation
    case typing
    case toggleOff
    case close
    case disconnected
}

/// The playback operations the read-aloud queue uses.
@MainActor protocol ChatReadAloudPlayer: AnyObject {
    /// Called whenever queued audio starts or finishes playing.
    var onSpeakingChange: ((Bool) -> Void)? { get set }
    var isSpeaking: Bool { get }
    /// Play one chunk of PCM16, 24 kHz, mono, little-endian audio after any queued audio.
    func enqueue(_ pcm16: Data)
    /// Drop queued audio and stop playing now.
    func interrupt()
    /// Give the audio session back to the host app.
    func release()
}

/// Reads final assistant replies aloud, one at a time, with the same rules as
/// the Web SDK's `ReadAloudQueue`:
///
/// - Only new final assistant messages are queued, each ID once, in arrival
///   order; at most 20 wait (the oldest is dropped).
/// - One `speak_request` at a time. The next starts only after the server
///   ended the current one and its audio finished playing.
/// - Every stop trigger interrupts playback, drops the queue, and sends
///   `speak_stop`. The next request waits for the server's answer to that stop
///   (or a short timeout), so it never races into `CHAT_SPEECH_BUSY`.
/// - Errors end the current message. `CHAT_SPEECH_NOT_FOUND` skips quietly to
///   the next message; any other code reports an error and drops the queue.
@MainActor final class ChatReadAloudQueue {
    nonisolated static let maxQueued = 20
    /// Remembered message IDs, so a re-delivered reply is not read twice.
    nonisolated static let seenLimit = 200
    /// Longest wait for the server to confirm a `speak_stop`.
    nonisolated static let stopAckTimeout: TimeInterval = 2

    private struct CurrentRequest {
        let messageId: String
        var lastSeq: Int
        var serverDone: Bool
    }

    private let send: (ChatSpeechClientMessage) -> Bool
    private let makePlayer: () -> ChatReadAloudPlayer?
    private let onChange: () -> Void
    private let onError: (_ code: String, _ retryAfterMs: Int?) -> Void
    private let stopAckTimeout: TimeInterval
    private var player: ChatReadAloudPlayer?
    private var queue: [String] = []
    private var seenOrder: [String] = []
    private var seen = Set<String>()
    private var current: CurrentRequest?
    private var awaitingStopFor: String?
    private var stopAckTask: Task<Void, Never>?

    private(set) var isEnabled = false
    /// The message being requested or played, if any.
    var speakingMessageId: String? { current?.messageId }
    var queuedCount: Int { queue.count }

    init(
        send: @escaping (ChatSpeechClientMessage) -> Bool,
        makePlayer: @escaping () -> ChatReadAloudPlayer?,
        onChange: @escaping () -> Void,
        onError: @escaping (_ code: String, _ retryAfterMs: Int?) -> Void,
        stopAckTimeout: TimeInterval = ChatReadAloudQueue.stopAckTimeout
    ) {
        self.send = send
        self.makePlayer = makePlayer
        self.onChange = onChange
        self.onError = onError
        self.stopAckTimeout = stopAckTimeout
    }

    /// Turn read-aloud on. Nothing is read until the next final reply arrives.
    func enable() {
        guard !isEnabled else { return }
        _ = ensurePlayer()
        isEnabled = true
        onChange()
    }

    func disable() {
        guard isEnabled else { return }
        stop(.toggleOff)
        isEnabled = false
        onChange()
    }

    /// Queue a newly final assistant message. Returns false when it is ignored.
    @discardableResult func enqueue(_ messageId: String) -> Bool {
        guard isEnabled, !messageId.isEmpty, !seen.contains(messageId) else { return false }
        remember(messageId)
        queue.append(messageId)
        if queue.count > Self.maxQueued { queue.removeFirst(queue.count - Self.maxQueued) }
        pump()
        onChange()
        return true
    }

    /// Apply a stop trigger. Returns true when audio was playing or a request was in flight.
    @discardableResult func stop(_ reason: ChatReadAloudStopReason) -> Bool {
        let stopped = current
        let wasActive = stopped != nil || player?.isSpeaking == true
        // Clear the queue before interrupting, so the player's "finished" callback
        // cannot start the next queued message.
        queue.removeAll()
        current = nil
        player?.interrupt()
        player?.release()
        if let stopped, reason != .disconnected {
            _ = send(.speakStop(messageId: stopped.messageId))
            if !stopped.serverDone { awaitStopAck(stopped.messageId) }
        }
        if reason == .disconnected { clearStopAck() }
        if wasActive { onChange() }
        return wasActive
    }

    func handle(_ event: ChatSpeechEvent) {
        switch event {
        case .speakAudioChunk(let messageId, let seq, let audio):
            guard var request = current, request.messageId == messageId, seq > request.lastSeq else {
                return
            }
            request.lastSeq = seq
            current = request
            guard let pcm = Self.decodePCM(audio) else { return }
            player?.enqueue(pcm)

        case .speakEnd(let messageId, _):
            if awaitingStopFor == messageId {
                clearStopAck()
                pump()
                return
            }
            guard current?.messageId == messageId else { return }
            current?.serverDone = true
            finishIfDrained()

        case .speakError(let messageId, let code, _, let retryAfterMs):
            if let awaiting = awaitingStopFor, messageId == nil || messageId == awaiting {
                clearStopAck()
                pump()
                return
            }
            guard let currentId = current?.messageId, messageId == nil || messageId == currentId else {
                return
            }
            current = nil
            player?.interrupt()
            if code == "CHAT_SPEECH_NOT_FOUND" {
                pump()
            } else {
                queue.removeAll()
                onError(code, retryAfterMs)
            }
            releasePlayerIfIdle()
            onChange()

        default:
            return
        }
    }

    /// The chat closed: stop, forget the queue and the toggle, and release audio.
    func dispose() {
        stop(.close)
        clearStopAck()
        isEnabled = false
        seen.removeAll()
        seenOrder.removeAll()
        player?.onSpeakingChange = nil
        player?.release()
        player = nil
        onChange()
    }

    private func ensurePlayer() -> ChatReadAloudPlayer? {
        if let player { return player }
        let created = makePlayer()
        created?.onSpeakingChange = { [weak self] isSpeaking in
            guard let self else { return }
            if !isSpeaking { self.finishIfDrained() }
            self.onChange()
        }
        player = created
        return created
    }

    private func remember(_ messageId: String) {
        seen.insert(messageId)
        seenOrder.append(messageId)
        if seenOrder.count > Self.seenLimit {
            seen.remove(seenOrder.removeFirst())
        }
    }

    private func pump() {
        guard isEnabled, current == nil, awaitingStopFor == nil, !queue.isEmpty else { return }
        let messageId = queue.removeFirst()
        current = CurrentRequest(messageId: messageId, lastSeq: -1, serverDone: false)
        if !send(.speakRequest(messageId: messageId)) {
            current = nil
            queue.removeAll()
        }
        onChange()
    }

    private func finishIfDrained() {
        guard current?.serverDone == true, player?.isSpeaking != true else { return }
        current = nil
        pump()
        releasePlayerIfIdle()
        onChange()
    }

    private func releasePlayerIfIdle() {
        if current == nil { player?.release() }
    }

    private func awaitStopAck(_ messageId: String) {
        clearStopAck()
        awaitingStopFor = messageId
        let timeout = stopAckTimeout
        stopAckTask = Task { @MainActor [weak self] in
            do { try await Task.sleep(nanoseconds: UInt64(timeout * 1_000_000_000)) } catch { return }
            guard let self, self.awaitingStopFor == messageId else { return }
            self.stopAckTask = nil
            self.awaitingStopFor = nil
            self.pump()
        }
    }

    private func clearStopAck() {
        stopAckTask?.cancel()
        stopAckTask = nil
        awaitingStopFor = nil
    }

    /// Decode base64 PCM16, dropping a trailing odd byte.
    nonisolated static func decodePCM(_ audio: String) -> Data? {
        guard var data = Data(base64Encoded: audio), !data.isEmpty else { return nil }
        if data.count % 2 != 0 { data.removeLast() }
        return data.isEmpty ? nil : data
    }
}
