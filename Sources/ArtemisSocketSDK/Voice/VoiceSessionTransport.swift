import Combine
import Foundation

/// Identity token for a voice reservation or legacy attempt.
final class VoiceReservation {}

/// A physical connection, or the session on it, can no longer carry voice.
struct VoiceConnectionInvalidated {
    let generation: Int
    /// Set when only this session changed; nil when the whole socket is gone.
    let sessionId: String?
    let sessionScoped: Bool

    static func connection(_ generation: Int) -> VoiceConnectionInvalidated {
        VoiceConnectionInvalidated(generation: generation, sessionId: nil, sessionScoped: false)
    }

    static func session(_ generation: Int, _ sessionId: String?) -> VoiceConnectionInvalidated {
        VoiceConnectionInvalidated(generation: generation, sessionId: sessionId, sessionScoped: true)
    }
}

/// The parts of the session transport a voice call needs. `SessionManager` implements it;
/// tests provide a fake.
@MainActor protocol VoiceSessionTransport: AnyObject {
    func isConnected() -> Bool
    func getSessionId() -> String?
    func getScope() -> SDKSessionScope?

    /// Capabilities announced by Runtime in `session_start`.
    var sessionCapabilities: [String: Any]? { get }

    /// Identity of the physical socket, independent of the conversation id.
    var connectionGeneration: Int { get }

    /// Every server frame, delivered synchronously in order.
    var voiceMessages: AnyPublisher<TransportServerMessage, Never> { get }
    var connectionInvalidated: AnyPublisher<VoiceConnectionInvalidated, Never> { get }

    func send(_ message: TransportClientMessage) throws

    /// Reserve voice on `generation` and `sessionId`. Nil when another voice call already owns
    /// this connection, or the connection is not current.
    func claimVoiceOwnership(generation: Int, sessionId: String?) -> VoiceReservation?
    func isVoiceOwnershipCurrent(_ reservation: VoiceReservation, generation: Int, sessionId: String?) -> Bool
    func releaseVoiceOwnership(_ reservation: VoiceReservation)

    var legacyVoiceFence: LegacyVoiceFence { get }
}

/// One voice reservation across every voice client sharing a connection.
@MainActor final class VoiceConnectionOwnership {
    private struct Owner {
        let token: VoiceReservation
        let generation: Int
        let sessionId: String?
    }

    private var owner: Owner?

    func claim(generation: Int, sessionId: String?) -> VoiceReservation? {
        if let owner, owner.generation == generation, owner.sessionId == sessionId { return nil }
        let token = VoiceReservation()
        owner = Owner(token: token, generation: generation, sessionId: sessionId)
        return token
    }

    func owns(_ token: VoiceReservation, generation: Int, sessionId: String?) -> Bool {
        guard let owner else { return false }
        return owner.token === token && owner.generation == generation && owner.sessionId == sessionId
    }

    /// Whether any voice call, starting or live, holds `generation`.
    func isHeld(generation: Int) -> Bool { owner?.generation == generation }

    func release(_ token: VoiceReservation) {
        if owner?.token === token { owner = nil }
    }

    func invalidate(generation: Int, sessionScoped: Bool = false, sessionId: String? = nil) {
        guard let owner, owner.generation == generation, !sessionScoped || owner.sessionId == sessionId
        else { return }
        self.owner = nil
    }
}
