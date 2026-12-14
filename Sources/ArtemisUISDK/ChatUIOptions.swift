import SwiftUI

/// Controls the color appearance used by the native chat window.
public enum ChatAppearance: Sendable, Equatable {
    case system
    case light
    case dark
}

/// Controls whether tapping the chat's Close button asks for confirmation.
public struct CloseOrMinimizePopupConfiguration: Sendable, Equatable {
    /// When false, tapping Close closes the chat immediately.
    public var isShow: Bool

    public init(isShow: Bool = true) {
        self.isShow = isShow
    }
}

/// Presentation options shared by the stock chat and its built-in templates.
/// Which surfaces the chat offers, as the Web SDK widget's `mode`. Voice needs
/// `FeaturesConfig.enableSpeechToSpeech`; without it every mode shows chat only.
public enum ChatWidgetMode: String, Sendable, Equatable {
    /// Chat only.
    case chat
    /// Opens in voice, without the Chat/Voice toggle.
    case voice
    /// Opens in chat, with a Chat/Voice toggle under the header.
    case unified
}

public struct ChatUIOptions: Sendable, Equatable {
    public var enableMessageFeedback: Bool
    public var feedbackCommentMaxLength: Int
    public var strings: ChatStrings?
    public var timestamps: MessageTimestampSettings?
    public var appearance: ChatAppearance
    public var closeOrMinimizePopup: CloseOrMinimizePopupConfiguration
    /// Show the header's Minimize button when the chat is opened with an `AgentChatHandle`.
    /// Set to false to hide it. The Close button is not affected.
    public var showMinimizeButton: Bool
    /// Chat, voice, or both with a toggle (the default). Voice also needs
    /// `FeaturesConfig.enableSpeechToSpeech`, which is off by default.
    public var mode: ChatWidgetMode

    public init(
        enableMessageFeedback: Bool = false, feedbackCommentMaxLength: Int = 500,
        timestamps: MessageTimestampSettings? = nil, strings: ChatStrings? = nil,
        appearance: ChatAppearance = .light,
        closeOrMinimizePopup: CloseOrMinimizePopupConfiguration = .init(),
        showMinimizeButton: Bool = true,
        mode: ChatWidgetMode = .unified
    ) {
        self.enableMessageFeedback = enableMessageFeedback
        self.timestamps = timestamps
        self.strings = strings
        self.feedbackCommentMaxLength = min(4000, max(1, feedbackCommentMaxLength))
        self.appearance = appearance
        self.closeOrMinimizePopup = closeOrMinimizePopup
        self.showMinimizeButton = showMinimizeButton
        self.mode = mode
    }
}

private struct ChatUIOptionsKey: EnvironmentKey {
    static let defaultValue = ChatUIOptions()
}

extension EnvironmentValues {
    var artemisChatOptions: ChatUIOptions {
        get { self[ChatUIOptionsKey.self] }
        set { self[ChatUIOptionsKey.self] = newValue }
    }
}

extension View {
    /// Customize SDK presentation without changing the connection configuration.
    public func artemisChatOptions(_ options: ChatUIOptions) -> some View {
        environment(\.artemisChatOptions, options)
    }
}

private struct ChatThemeKey: EnvironmentKey { static let defaultValue: ChatTheme? = nil }
extension EnvironmentValues {
    var chatTheme: ChatTheme? {
        get { self[ChatThemeKey.self] }
        set { self[ChatThemeKey.self] = newValue }
    }
}
