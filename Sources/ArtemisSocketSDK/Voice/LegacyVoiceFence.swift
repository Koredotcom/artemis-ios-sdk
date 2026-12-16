import Foundation

/// Older Runtimes (no `voiceAttemptIds` capability) cannot tell replies from two voice attempts
/// apart on one socket. A new attempt waits until Runtime confirms the previous one stopped, and is
/// refused when that cannot be known. Ported from the Web SDK `LegacyVoiceFence`.
@MainActor final class LegacyVoiceFence {
    private enum Phase { case active, ambiguous, stopping }

    private final class Attempt {
        let token = VoiceReservation()
        let sessionId: String?
        var phase = Phase.active
        var confirmations: [Int: () -> Void] = [:]
        init(sessionId: String?) { self.sessionId = sessionId }
    }

    private let stopConfirmationTimeout: TimeInterval
    private var attempt: Attempt?
    private var nextKey = 0

    init(stopConfirmationTimeout: TimeInterval = 5) {
        self.stopConfirmationTimeout = stopConfirmationTimeout
    }

    /// Returns false when a new attempt may begin now. Otherwise waits until the previous attempt
    /// is confirmed stopped (or `signal` aborts) and returns true. Throws when it never can be.
    func waitUntilAvailable(_ signal: VoiceAbortSignal) async throws -> Bool {
        guard let attempt, !signal.isAborted else { return false }
        guard attempt.phase == .stopping else { throw VoiceError.retryUnavailable }
        nextKey += 1
        let key = nextKey
        try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<Void, Error>) in
            let waiter = VoiceWaiter(continuation)
            let timeout = Task { @MainActor [stopConfirmationTimeout] in
                try? await Task.sleep(nanoseconds: UInt64(stopConfirmationTimeout * 1_000_000_000))
                guard !Task.isCancelled else { return }
                waiter.finish(VoiceError.retryUnavailable)
            }
            waiter.onFinish { [weak attempt] in
                timeout.cancel()
                attempt?.confirmations.removeValue(forKey: key)
            }
            attempt.confirmations[key] = { waiter.finish() }
            let abortKey = signal.addListener { waiter.finish() }
            waiter.onFinish { signal.removeListener(abortKey) }
        }
        return true
    }

    func begin(sessionId: String?) throws -> VoiceReservation {
        guard attempt == nil else { throw VoiceError.retryUnavailable }
        let attempt = Attempt(sessionId: sessionId)
        self.attempt = attempt
        return attempt.token
    }

    func stop(_ token: VoiceReservation, startupAcknowledged: Bool) {
        guard let attempt, attempt.token === token, attempt.phase == .active else { return }
        // An older Runtime handles start and stop asynchronously: a stop cannot prove that an
        // unanswered start will not complete later on this socket.
        attempt.phase = startupAcknowledged ? .stopping : .ambiguous
    }

    func observe(_ message: TransportServerMessage) {
        guard let attempt, attempt.phase == .stopping, message.type == "voice_stopped",
            !message.raw.keys.contains("voiceAttemptId"),
            message.raw["sessionId"] as? String == attempt.sessionId
        else { return }
        self.attempt = nil
        confirm(attempt)
    }

    /// The socket is gone: nothing from the old attempt can arrive on the next one.
    func retire() {
        guard let attempt else { return }
        self.attempt = nil
        confirm(attempt)
    }

    private func confirm(_ attempt: Attempt) {
        let confirmations = attempt.confirmations.values
        attempt.confirmations.removeAll()
        for confirm in confirmations { confirm() }
    }
}

/// Cancels one voice start attempt (the Swift counterpart of `AbortSignal`).
@MainActor final class VoiceAbortSignal {
    private(set) var isAborted = false
    private var listeners: [Int: () -> Void] = [:]
    private var nextKey = 0

    /// Runs `listener` at once when already aborted. Returns a key for `removeListener`.
    @discardableResult func addListener(_ listener: @escaping () -> Void) -> Int? {
        if isAborted {
            listener()
            return nil
        }
        nextKey += 1
        listeners[nextKey] = listener
        return nextKey
    }

    func removeListener(_ key: Int?) {
        guard let key else { return }
        listeners.removeValue(forKey: key)
    }

    func abort() {
        guard !isAborted else { return }
        isAborted = true
        let pending = listeners.values
        listeners.removeAll()
        for listener in pending { listener() }
    }
}

/// Resumes a continuation once, then runs its cleanups.
@MainActor final class VoiceWaiter {
    private var continuation: CheckedContinuation<Void, Error>?
    private var cleanups: [() -> Void] = []

    init(_ continuation: CheckedContinuation<Void, Error>) {
        self.continuation = continuation
    }

    /// Runs `cleanup` when the wait finishes, or at once if it already has.
    func onFinish(_ cleanup: @escaping () -> Void) {
        if continuation == nil {
            cleanup()
        } else {
            cleanups.append(cleanup)
        }
    }

    func finish(_ error: Error? = nil) {
        guard let continuation else { return }
        self.continuation = nil
        let pending = cleanups
        cleanups.removeAll()
        for cleanup in pending { cleanup() }
        if let error {
            continuation.resume(throwing: error)
        } else {
            continuation.resume()
        }
    }
}
