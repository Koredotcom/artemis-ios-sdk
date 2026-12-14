import Foundation
import SwiftUI

/// SDK-owned copy only. Server-authored prompts and message content are never translated here.
/// Supply overrides using English source text as keys, or localized strings in the host bundle.
public struct ChatStrings: Sendable, Equatable {
    public var localeIdentifier: String
    public var fallbackLocaleIdentifier: String
    public var overrides: [String: String]
    public var bundleURL: URL
    public init(
        localeIdentifier: String = "en", fallbackLocaleIdentifier: String = "en",
        overrides: [String: String] = [:], bundle: Bundle = .main
    ) {
        self.localeIdentifier = localeIdentifier
        self.fallbackLocaleIdentifier = fallbackLocaleIdentifier
        self.overrides = overrides
        self.bundleURL = bundle.bundleURL
    }
    public func callAsFunction(_ key: String) -> String {
        if let value = overrides[key] { return value }
        let fallback = Self.defaults[key] ?? key
        let roots: [Bundle]
        #if SWIFT_PACKAGE
            roots = [Bundle(url: bundleURL), Bundle.module].compactMap { $0 }
        #else
            roots = [Bundle(url: bundleURL)].compactMap { $0 }
        #endif
        let candidates = [
            localeIdentifier, localeIdentifier.replacingOccurrences(of: "_", with: "-"),
            String(localeIdentifier.prefix(while: { $0 != "_" && $0 != "-" })), fallbackLocaleIdentifier,
        ]
        for locale in candidates {
            for root in roots {
                guard let path = root.path(forResource: locale, ofType: "lproj"), let bundle = Bundle(path: path)
                else { continue }
                for table in ["ArtemisChat", "Localizable"] {
                    let value = bundle.localizedString(
                        forKey: key, value: "__artemis_missing__", table: table)
                    if value != "__artemis_missing__" { return value }
                }
            }
        }
        return fallback
    }
    public func format(_ key: String, _ values: [String: String]) -> String {
        // Replace placeholders in the template, never recursively inside user data.
        let template = self(key)
        guard let regex = try? NSRegularExpression(pattern: #"\{([A-Za-z][A-Za-z0-9_]*)\}"#) else {
            return template
        }
        var result = template
        for match in regex.matches(in: template, range: NSRange(template.startIndex..., in: template))
            .reversed()
        {
            guard let keyRange = Range(match.range(at: 1), in: template),
                let range = Range(match.range, in: result),
                let value = values[String(template[keyRange])]
            else { continue }
            result.replaceSubrange(range, with: value)
        }
        return result
    }
    private static let defaults = [
        "validation.required": "This field is required.",
        "validation.option": "Choose one of the available options.",
        "validation.number": "Enter a valid number.",
        "validation.email": "Enter a valid email address.",
        "validation.date": "Choose a valid date.",
        "validation.time": "Choose a valid time.",
        "Waiting for a human agent.": "Waiting for a human agent.",
        "Connected to a human agent.": "Connected to a human agent.",
        "The human agent has disconnected. You are now back with the AI assistant.":
            "The human agent has disconnected. You are now back with the AI assistant.",
        "Speak your message": "Speak your message",
        "Speak now": "Speak now",
        "Stop and add text": "Stop and add text",
        "Cancel voice input": "Cancel voice input",
        "Dismiss voice input message": "Dismiss voice input message",
        "Listening": "Listening",
        "Starting microphone…": "Starting microphone…",
        "Finishing…": "Finishing…",
        "10 seconds left": "10 seconds left",
        "Microphone access was denied.": "Microphone access was denied. Allow microphone access in Settings or type your message.",
        "This device cannot capture audio for dictation.": "This device cannot capture audio for dictation.",
        "Dictation was cancelled.": "Dictation was cancelled.",
        "Microphone capture is already active.": "Microphone capture is already active.",
        "Voice input could not start. Please type your message.": "Voice input could not start. Please type your message.",
        "Voice input timed out. Please try again.": "Voice input timed out. Please try again.",
        "The connection was lost. Voice input stopped.": "Connection lost. Voice input stopped. Text already added is kept.",
        "The speech service took too long. Try again.": "The speech service took too long. Try again.",
        "Voice input is busy right now. Please type your message.": "Voice input is busy right now. Please type your message.",
        "Voice is not available in this chat right now.": "Voice is not available in this chat right now.",
        "Too many voice requests. Try again in a moment.": "Too many voice requests. Try again in a moment.",
        "Voice is busy with another request. Try again.": "Voice is busy with another request. Try again.",
        "Your audio could not be used. Try again.": "Your audio could not be used. Try again.",
        "The speech service is not responding. Please type your message.": "The speech service is not responding. Please type your message.",
        "Read replies aloud": "Read replies aloud",
        "Speaking…": "Speaking…",
        "Stop reading": "Stop reading",
        "On": "On",
        "Off": "Off",
        "Replies will be read aloud.": "Replies will be read aloud.",
        "Replies will not be read aloud.": "Replies will not be read aloud.",
        "Chat": "Chat",
        "Voice": "Voice",
        "Chat mode": "Chat mode",
        "Voice mode": "Voice mode",
        "Tap to start voice": "Tap to start voice",
        "Connecting...": "Connecting...",
        "Listening...": "Listening...",
        "Processing...": "Processing...",
        "Speaking...": "Speaking...",
        "Error occurred": "Error occurred",
        "Start voice conversation": "Start voice conversation",
        "End voice conversation": "End voice conversation",
        "Mute": "Mute",
        "Unmute": "Unmute",
        "Microphone access is off. Allow it in Settings to talk to the agent.":
            "Microphone access is off. Allow it in Settings to talk to the agent.",
        "Voice cannot safely restart on this connection. Continue with text or explicitly start a new session to use voice again.":
            "Voice cannot safely restart on this connection. Continue with text or explicitly start a new session to use voice again.",
        "Voice cannot safely restart on this connection. Explicitly start a new session to use voice again.":
            "Voice cannot safely restart on this connection. Explicitly start a new session to use voice again.",
        "No agent is available right now. You are back with the AI assistant.":
            "No agent is available right now. You are back with the AI assistant.",
        "Answered by AI": "Answered by AI",
    ]
}

private struct ChatStringsKey: EnvironmentKey { static let defaultValue = ChatStrings() }
extension EnvironmentValues {
    var chatStrings: ChatStrings {
        get { self[ChatStringsKey.self] }
        set { self[ChatStringsKey.self] = newValue }
    }
}
