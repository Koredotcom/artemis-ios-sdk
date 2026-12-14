import Foundation

// Realtime speech-to-speech voice conversations over the SDK socket, ported from the
// Web SDK's `VoiceClient`. The Runtime answers `voice_start` with `voice_started`; in
// realtime mode the app streams PCM16 microphone audio at 24 kHz and plays the model's
// PCM16 replies. Frames are exchanged only when `FeaturesConfig.enableSpeechToSpeech` is true.

/// How the Runtime runs a voice conversation. The SDK socket runs realtime voice only;
/// `pipeline` is the Web SDK's older client-VAD path and is not supported on iOS.
public enum VoiceMode: String, Sendable, Equatable {
    case pipeline
    case realtime
}

/// The voice conversation's state, as in the Web SDK.
public enum VoiceState: String, Sendable, Equatable {
    case idle
    case connecting
    case ready
    case listening
    case processing
    case speaking
    case error
}

/// What the Runtime's voice session supports (`voice_started.capabilities`).
public struct VoiceSessionCapabilities: Sendable, Equatable {
    public let localBargeIn: Bool
    public let remoteTypedInterrupt: Bool
    public let dtmf: Bool
    public let returnToParent: Bool
    public let activeAgentSync: Bool

    public init(
        localBargeIn: Bool, remoteTypedInterrupt: Bool, dtmf: Bool, returnToParent: Bool,
        activeAgentSync: Bool
    ) {
        self.localBargeIn = localBargeIn
        self.remoteTypedInterrupt = remoteTypedInterrupt
        self.dtmf = dtmf
        self.returnToParent = returnToParent
        self.activeAgentSync = activeAgentSync
    }
}

public enum VoiceTranscriptRole: String, Sendable, Equatable {
    case user
    case assistant
}

/// A frame the app sends for a voice conversation.
public enum VoiceClientMessage: Sendable, Equatable {
    /// Ask the Runtime to start a voice conversation. `attemptId` is sent when the session
    /// advertises `voiceAttemptIds`, so replies to an older attempt can be told apart.
    case start(sessionId: String, attemptId: String?)
    /// Base64 PCM16 microphone audio (24 kHz, mono, little-endian) for realtime voice.
    case audio(sessionId: String, audio: String, attemptId: String?)
    case stop(sessionId: String, attemptId: String?)

    public var payload: [String: Any] {
        var payload: [String: Any]
        let attemptId: String?
        switch self {
        case .start(let sessionId, let id):
            payload = ["type": "voice_start", "sessionId": sessionId]
            attemptId = id
        case .audio(let sessionId, let audio, let id):
            payload = ["type": "voice_audio", "sessionId": sessionId, "audio": audio]
            attemptId = id
        case .stop(let sessionId, let id):
            payload = ["type": "voice_stop", "sessionId": sessionId]
            attemptId = id
        }
        if let attemptId { payload["voiceAttemptId"] = attemptId }
        return payload
    }
}

/// A voice frame from the Runtime.
public enum VoiceServerEvent: Sendable, Equatable {
    case started(mode: VoiceMode, capabilities: VoiceSessionCapabilities?)
    case stopped
    case error(message: String)
    /// Decoded PCM16 reply audio (24 kHz, mono, little-endian).
    case realtimeAudio(Data)
    case realtimeTranscript(text: String, role: VoiceTranscriptRole, isFinal: Bool)
    /// The Runtime cancelled the reply; drop the audio that is still queued.
    case bargeInAck
    case transcription(text: String, isFinal: Bool, confidence: Double?)
    case responseStart(messageId: String)
    case responseChunk(messageId: String, text: String)
    case responseEnd(messageId: String, text: String)
    case speaking(Bool)
    case processing
}

/// A voice frame with the session and attempt it belongs to.
public struct VoiceServerFrame: Sendable, Equatable {
    public let event: VoiceServerEvent
    public let sessionId: String?
    public let voiceAttemptId: String?

    public init(event: VoiceServerEvent, sessionId: String?, voiceAttemptId: String?) {
        self.event = event
        self.sessionId = sessionId
        self.voiceAttemptId = voiceAttemptId
    }
}

enum VoiceFrameNormalizer {
    static let serverMessageTypes: Set<String> = [
        "voice_started", "voice_stopped", "voice_error", "voice_realtime_audio",
        "voice_realtime_transcript", "voice_barge_in_ack", "transcription", "voice_response_start",
        "voice_response_chunk", "voice_response_end", "voice_speaking", "voice_processing",
    ]

    static func frame(_ message: TransportServerMessage) -> VoiceServerFrame? {
        let raw = message.raw
        guard let event = event(type: message.type, raw: raw) else { return nil }
        return VoiceServerFrame(
            event: event, sessionId: raw["sessionId"] as? String,
            voiceAttemptId: raw["voiceAttemptId"] as? String)
    }

    private static func event(type: String, raw: [String: Any]) -> VoiceServerEvent? {
        switch type {
        case "voice_started":
            let mode = VoiceMode(rawValue: raw["voiceMode"] as? String ?? "") ?? .pipeline
            return .started(mode: mode, capabilities: capabilities(raw["capabilities"]))
        case "voice_stopped":
            return .stopped
        case "voice_error":
            let message = raw["message"] as? String ?? raw["error"] as? String
            return .error(message: message?.isEmpty == false ? message! : "Voice error")
        case "voice_realtime_audio":
            guard let audio = raw["audio"] as? String, !audio.isEmpty,
                let data = Data(base64Encoded: audio), !data.isEmpty
            else { return nil }
            return .realtimeAudio(data)
        case "voice_realtime_transcript":
            guard let text = raw["text"] as? String,
                let role = VoiceTranscriptRole(rawValue: raw["role"] as? String ?? "")
            else { return nil }
            return .realtimeTranscript(text: text, role: role, isFinal: raw["isFinal"] as? Bool == true)
        case "voice_barge_in_ack":
            return .bargeInAck
        case "transcription":
            guard let text = raw["text"] as? String else { return nil }
            return .transcription(
                text: text, isFinal: raw["isFinal"] as? Bool == true,
                confidence: (raw["confidence"] as? NSNumber)?.doubleValue)
        case "voice_response_start":
            return .responseStart(messageId: raw["messageId"] as? String ?? "")
        case "voice_response_chunk":
            return .responseChunk(messageId: raw["messageId"] as? String ?? "", text: raw["text"] as? String ?? "")
        case "voice_response_end":
            return .responseEnd(messageId: raw["messageId"] as? String ?? "", text: raw["text"] as? String ?? "")
        case "voice_speaking":
            return .speaking(raw["isSpeaking"] as? Bool == true)
        case "voice_processing":
            return .processing
        default:
            return nil
        }
    }

    private static func capabilities(_ value: Any?) -> VoiceSessionCapabilities? {
        guard let map = value as? [String: Any] else { return nil }
        return VoiceSessionCapabilities(
            localBargeIn: map["localBargeIn"] as? Bool == true,
            remoteTypedInterrupt: map["remoteTypedInterrupt"] as? Bool == true,
            dtmf: map["dtmf"] as? Bool == true,
            returnToParent: map["returnToParent"] as? Bool == true,
            activeAgentSync: map["activeAgentSync"] as? Bool == true)
    }
}
