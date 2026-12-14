import CoreFoundation
import Foundation

/// Runtime chat speech capabilities advertised in `session_start`.
public struct ChatSpeechAvailability: Sendable, Equatable {
    public let dictation: Bool
    public let readAloud: Bool

    public init(dictation: Bool, readAloud: Bool) {
        self.dictation = dictation
        self.readAloud = readAloud
    }
}

/// Dictation and read-aloud frames sent to the Runtime chat speech service.
public enum ChatSpeechClientMessage: Sendable {
    case dictationStart(requestId: String)
    case dictationAudio(dictationId: String, seq: Int, audio: String)
    case dictationStop(dictationId: String)
    case dictationCancel(dictationId: String)
    /// Ask the Runtime to read a final assistant message aloud.
    case speakRequest(messageId: String)
    /// Stop reading aloud. Without a message ID, stops whatever is being read.
    case speakStop(messageId: String?)

    var payload: [String: Any] {
        switch self {
        case .dictationStart(let requestId):
            return ["type": "dictation_start", "requestId": requestId]
        case .dictationAudio(let dictationId, let seq, let audio):
            return ["type": "dictation_audio", "dictationId": dictationId, "seq": seq, "audio": audio]
        case .dictationStop(let dictationId):
            return ["type": "dictation_stop", "dictationId": dictationId]
        case .dictationCancel(let dictationId):
            return ["type": "dictation_cancel", "dictationId": dictationId]
        case .speakRequest(let messageId):
            return ["type": "speak_request", "messageId": messageId]
        case .speakStop(let messageId):
            var payload: [String: Any] = ["type": "speak_stop"]
            if let messageId { payload["messageId"] = messageId }
            return payload
        }
    }

    var isReadAloud: Bool {
        switch self {
        case .speakRequest, .speakStop: return true
        default: return false
        }
    }
}

/// Server events for Runtime-backed chat dictation and read-aloud.
public enum ChatSpeechEvent: Sendable {
    case started(requestId: String, dictationId: String, maxDurationMs: Int, warnAtMs: Int)
    case partial(dictationId: String, seq: Int, text: String, stableText: String?)
    case final(dictationId: String, text: String, reason: String)
    case error(dictationId: String?, requestId: String?, code: String, message: String, retryAfterMs: Int?)
    /// Read-aloud audio: base64 PCM16, 24 kHz, mono (`pcm_24000`).
    case speakAudioChunk(messageId: String, seq: Int, audio: String)
    /// The Runtime finished (`completed`) or stopped (`stopped`) reading a message.
    case speakEnd(messageId: String, reason: String)
    case speakError(messageId: String?, code: String, message: String, retryAfterMs: Int?)
}

enum ChatSpeechNormalizer {
    static let errorCodes: Set<String> = [
        "CHAT_SPEECH_UNAVAILABLE", "CHAT_SPEECH_RATE_LIMITED", "CHAT_SPEECH_BUDGET_EXCEEDED",
        "CHAT_SPEECH_BUSY", "CHAT_SPEECH_NOT_FOUND", "CHAT_SPEECH_PROVIDER_FAILED",
        "CHAT_SPEECH_TIMEOUT", "CHAT_SPEECH_INVALID_AUDIO",
    ]
    static let serverMessageTypes: Set<String> = [
        "dictation_started", "dictation_partial", "dictation_final", "dictation_error",
        "speak_audio_chunk", "speak_end", "speak_error",
    ]

    static func availability(_ value: Any?) -> ChatSpeechAvailability {
        guard let record = value as? [String: Any],
            let dictation = bool(record["dictation"]),
            let readAloud = bool(record["readAloud"])
        else {
            return ChatSpeechAvailability(dictation: false, readAloud: false)
        }
        return ChatSpeechAvailability(dictation: dictation, readAloud: readAloud)
    }

    static func event(_ message: TransportServerMessage) -> ChatSpeechEvent? {
        let raw = message.raw
        switch message.type {
        case "dictation_started":
            guard let requestId = nonEmptyString(raw["requestId"]),
                let dictationId = nonEmptyString(raw["dictationId"]),
                let maxDurationMs = integer(raw["maxDurationMs"]), maxDurationMs > 0,
                let warnAtMs = integer(raw["warnAtMs"]), warnAtMs >= 0
            else { return nil }
            return .started(
                requestId: requestId, dictationId: dictationId,
                maxDurationMs: maxDurationMs, warnAtMs: warnAtMs)

        case "dictation_partial":
            guard let dictationId = nonEmptyString(raw["dictationId"]),
                let seq = integer(raw["seq"]), seq >= 0,
                let text = raw["text"] as? String
            else { return nil }
            let stable = raw["stableText"] as? String
            return .partial(
                dictationId: dictationId, seq: seq, text: text,
                stableText: stable.flatMap { text.hasPrefix($0) ? $0 : nil })

        case "dictation_final":
            guard let dictationId = nonEmptyString(raw["dictationId"]),
                let text = raw["text"] as? String,
                let reason = raw["reason"] as? String,
                ["stopped", "max_duration", "budget"].contains(reason)
            else { return nil }
            return .final(dictationId: dictationId, text: text, reason: reason)

        case "dictation_error":
            guard let code = raw["code"] as? String, errorCodes.contains(code) else { return nil }
            return .error(
                dictationId: nonEmptyString(raw["dictationId"]),
                requestId: nonEmptyString(raw["requestId"]), code: code,
                message: raw["message"] as? String ?? "",
                retryAfterMs: integer(raw["retryAfterMs"]).flatMap { $0 > 0 ? $0 : nil })

        case "speak_audio_chunk":
            guard let messageId = nonEmptyString(raw["messageId"]),
                let seq = integer(raw["seq"]), seq >= 0,
                let audio = nonEmptyString(raw["audio"]),
                raw["format"] as? String == "pcm_24000"
            else { return nil }
            return .speakAudioChunk(messageId: messageId, seq: seq, audio: audio)

        case "speak_end":
            guard let messageId = nonEmptyString(raw["messageId"]),
                let reason = raw["reason"] as? String,
                reason == "completed" || reason == "stopped"
            else { return nil }
            return .speakEnd(messageId: messageId, reason: reason)

        case "speak_error":
            guard let code = raw["code"] as? String, errorCodes.contains(code) else { return nil }
            return .speakError(
                messageId: nonEmptyString(raw["messageId"]), code: code,
                message: raw["message"] as? String ?? "",
                retryAfterMs: retryAfter(raw["retryAfterMs"]))

        default:
            return nil
        }
    }

    private static func retryAfter(_ value: Any?) -> Int? {
        guard let number = value as? NSNumber, CFGetTypeID(number) != CFBooleanGetTypeID(),
            number.doubleValue.isFinite, number.doubleValue > 0
        else { return nil }
        return Int(number.doubleValue.rounded(.up))
    }

    private static func nonEmptyString(_ value: Any?) -> String? {
        guard let value = value as? String, !value.isEmpty else { return nil }
        return value
    }

    private static func bool(_ value: Any?) -> Bool? {
        guard let number = value as? NSNumber,
            CFGetTypeID(number) == CFBooleanGetTypeID()
        else { return nil }
        return number.boolValue
    }

    private static func integer(_ value: Any?) -> Int? {
        guard let number = value as? NSNumber,
            CFGetTypeID(number) != CFBooleanGetTypeID(),
            number.doubleValue.isFinite,
            number.doubleValue.rounded(.towardZero) == number.doubleValue
        else { return nil }
        return Int(exactly: number.doubleValue)
    }
}
