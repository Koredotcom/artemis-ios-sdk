import Combine
import Foundation
import SwiftUI
#if os(iOS)
    import Network
#endif

// Host apps need the socket module's initializers even with MemberImportVisibility enabled.
// Public aliases alone expose the type names but not their members.
#if canImport(ArtemisSocketSDK)
    @_exported import ArtemisSocketSDK
    public typealias SDKConfiguration = ArtemisSocketSDK.SDKConfiguration
    public typealias ConnectionConfig = ArtemisSocketSDK.ConnectionConfig
    public typealias ChannelConfig = ArtemisSocketSDK.ChannelConfig
    public typealias Message = ArtemisSocketSDK.Message
#endif
#if canImport(UIKit)
    import UIKit
#endif

public struct ChatHeaderContext {
    public let title: String
    public let theme: ChatTheme?
    public let onMinimize: () -> Void
    public let onClose: () -> Void
    /// Empty while connected; populated while connecting or disconnected.
    public let statusText: String
    public let canMinimize: Bool
    /// Show a speaker toggle: the host enabled text-to-speech and the session supports it.
    public let readAloudAvailable: Bool
    /// The speaker toggle's state.
    public let readAloudEnabled: Bool
    /// Flip the speaker toggle. Nil when read-aloud is not available.
    public let onToggleReadAloud: (() -> Void)?
    public init(
        title: String, theme: ChatTheme?, onMinimize: @escaping () -> Void,
        onClose: @escaping () -> Void,
        statusText: String = "", canMinimize: Bool = false,
        readAloudAvailable: Bool = false, readAloudEnabled: Bool = false,
        onToggleReadAloud: (() -> Void)? = nil
    ) {
        self.title = title
        self.theme = theme
        self.onMinimize = onMinimize
        self.onClose = onClose
        self.statusText = statusText
        self.canMinimize = canMinimize
        self.readAloudAvailable = readAloudAvailable
        self.readAloudEnabled = readAloudEnabled
        self.onToggleReadAloud = onToggleReadAloud
    }
}
public typealias ChatHeaderBuilder = @MainActor (ChatHeaderContext) -> AnyView

public enum ChatDictationStatus: String, Sendable, Equatable {
    case idle
    case starting
    case listening
    case stopping
}

public struct ChatFooterContext {
    public let text: Binding<String>
    public let enabled: Bool
    public let placeholder: String
    public let theme: ChatTheme?
    public let onSend: () -> Void
    public let onAttach: (() -> Void)?
    public let canSend: Bool
    public let isUploading: Bool
    public let pendingAttachments: [ChatAttachment]
    public let dictationAvailable: Bool
    public let dictationStatus: ChatDictationStatus
    public let dictationPartialText: String
    public let dictationNotice: String?
    public let dictationWarning: Bool
    public let dictationElapsedSeconds: Int
    public let onStartDictation: (() -> Void)?
    public let onStopDictation: (() -> Void)?
    public let onCancelDictation: (() -> Void)?
    public let onDismissDictationNotice: (() -> Void)?
    public init(
        text: Binding<String>, enabled: Bool, placeholder: String, theme: ChatTheme?,
        onSend: @escaping () -> Void,
        onAttach: (() -> Void)? = nil, canSend: Bool? = nil, isUploading: Bool = false,
        pendingAttachments: [ChatAttachment] = [], dictationAvailable: Bool = false,
        dictationStatus: ChatDictationStatus = .idle, dictationPartialText: String = "",
        dictationNotice: String? = nil, dictationWarning: Bool = false,
        dictationElapsedSeconds: Int = 0,
        onStartDictation: (() -> Void)? = nil, onStopDictation: (() -> Void)? = nil,
        onCancelDictation: (() -> Void)? = nil, onDismissDictationNotice: (() -> Void)? = nil
    ) {
        self.text = text
        self.enabled = enabled
        self.placeholder = placeholder
        self.theme = theme
        self.onSend = onSend
        self.onAttach = onAttach
        self.canSend =
            canSend
            ?? (enabled && !text.wrappedValue.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
        self.isUploading = isUploading
        self.pendingAttachments = pendingAttachments
        self.dictationAvailable = dictationAvailable
        self.dictationStatus = dictationStatus
        self.dictationPartialText = dictationPartialText
        self.dictationNotice = dictationNotice
        self.dictationWarning = dictationWarning
        self.dictationElapsedSeconds = dictationElapsedSeconds
        self.onStartDictation = onStartDictation
        self.onStopDictation = onStopDictation
        self.onCancelDictation = onCancelDictation
        self.onDismissDictationNotice = onDismissDictationNotice
    }
}
public typealias ChatFooterBuilder = @MainActor (ChatFooterContext) -> AnyView

public enum RichTemplateTypes {
    public static let image = "image"
    public static let html = "html"
    public static let video = "video"
    public static let audio = "audio"
    public static let file = "file"
    public static let list = "list"
    public static let kpi = "kpi"
    public static let table = "table"
    public static let chart = "chart"
    public static let form = "form"
    public static let progress = "progress"
    public static let feedback = "feedback"
    public static let actions = "actions"
    public static let quickReplies = "quick_replies"
    public static let deepLink = "deep_link"
    public static let channelFallback = "channel_fallback"
}

public struct RichTemplateContext {
    public let message: Message
    public let theme: ChatTheme?
    public let accentColor: Color
    public let submitAction:
        (_ actionId: String, _ value: String?, _ formData: [String: String]?, _ renderId: String?) ->
            Void
    public let performAction: ((String, String?, [String: String]?, String?, String?) async throws -> Void)?
    public let sendFeedback: ((String, String, Int, String?) async throws -> Void)?
    public let sendRichFeedback:
        ((String, String, Int, String?, Int?, String?) async throws -> Void)?
    public let presentation: ChatPresentationState?
    public let deepLinkBaseURL: String?
    public let onInternalDeepLink: ((String) -> Void)?
    public let onInternalDeepLinkDetails: ((String, String?, String?) -> Void)?
    public let submitFeedback:
        (_ messageId: String, _ ratingType: String, _ ratingValue: Int, _ actionRenderId: String?) ->
            Void
    public init(
        message: Message, theme: ChatTheme?, accentColor: Color,
        submitAction: @escaping (String, String?, [String: String]?, String?) -> Void,
        submitFeedback: @escaping (String, String, Int, String?) -> Void = { _, _, _, _ in },
        performAction: ((String, String?, [String: String]?, String?, String?) async throws -> Void)? =
            nil,
        sendFeedback: ((String, String, Int, String?) async throws -> Void)? = nil,
        sendRichFeedback: ((String, String, Int, String?, Int?, String?) async throws -> Void)? = nil,
        presentation: ChatPresentationState? = nil, deepLinkBaseURL: String? = nil,
        onInternalDeepLink: ((String) -> Void)? = nil,
        onInternalDeepLinkDetails: ((String, String?, String?) -> Void)? = nil
    ) {
        self.message = message
        self.theme = theme
        self.accentColor = accentColor
        self.submitAction = submitAction
        self.submitFeedback = submitFeedback
        self.performAction = performAction
        self.sendFeedback = sendFeedback
        self.sendRichFeedback = sendRichFeedback
        self.presentation = presentation
        self.deepLinkBaseURL = deepLinkBaseURL
        self.onInternalDeepLink = onInternalDeepLink
        self.onInternalDeepLinkDetails = onInternalDeepLinkDetails
    }
}

public struct RichTemplateRenderer {
    public let type: String
    public let matches: (_ message: Message) -> Bool
    public let build: @MainActor (_ message: Message, _ context: RichTemplateContext) -> AnyView
    public init(
        type: String, matches: @escaping (Message) -> Bool,
        build: @escaping @MainActor (Message, RichTemplateContext) -> AnyView
    ) {
        self.type = type
        self.matches = matches
        self.build = build
    }
}

public struct RichTemplateRegistry {
    private var renderers: [String: RichTemplateRenderer] = [:]
    private var order: [String] = []
    public init() {}
    public mutating func register(_ renderer: RichTemplateRenderer, override: Bool = false) {
        if renderers[renderer.type] != nil && !override { return }
        if renderers[renderer.type] == nil { order.append(renderer.type) }
        renderers[renderer.type] = renderer
    }
    var registeredTypes: Set<String> { Set(order) }
    func renderer(for message: Message) -> RichTemplateRenderer? {
        order.lazy.compactMap { renderers[$0] }.first { $0.matches(message) }
    }
    func renderers(for message: Message) -> [RichTemplateRenderer] {
        order.compactMap { renderers[$0] }.filter { $0.matches(message) }
    }
}

public struct ChatFonts: Sendable {
    public var family: String?
    public var monospaceFamily: String?
    public init(family: String? = nil, monospaceFamily: String? = nil) {
        self.family = family
        self.monospaceFamily = monospaceFamily
    }
}

public struct ChatTheme: Sendable {
    public let primaryColor: String
    public let backgroundColor: String
    public let surfaceColor: String
    public let textColor: String
    public let mutedTextColor: String
    public let headerBackgroundColor: String
    public let headerTextColor: String
    public let userBubbleColor: String
    public let userBubbleTextColor: String
    public let assistantBubbleColor: String
    public let assistantBubbleTextColor: String
    public let composeBarBackgroundColor: String
    public let composeBarTextColor: String
    public let composeBarPlaceholderColor: String
    public let borderColor: String
    public let borderRadius: Double

    public let fontFamily: String
    public let baseFontSize: Double
    public let density: String
    public let messageBubbleRadius: Double
    public let backgroundImageURL: URL?
    public var spacingScale: CGFloat { density == "compact" ? 0.85 : density == "spacious" ? 1.2 : 1 }
    public func font(size: CGFloat? = nil, weight: Font.Weight = .regular) -> Font {
        let resolved = size.map { $0 * CGFloat(baseFontSize / 16) } ?? CGFloat(baseFontSize)
        return fontFamily == "System"
            ? .system(size: resolved, weight: weight) : .custom(fontFamily, size: resolved).weight(weight)
    }
    public let darkMode: Bool
    public let timestamps: MessageTimestampSettings
    public let disabledNumbersHyperlink: Bool
    public init(
        configuration: SDKConfiguration, widgetConfig: WidgetConfig? = nil, systemDarkMode: Bool = false,
        appearance: ChatAppearance = .system
    ) {
        let base = configuration.theme
        let server = widgetConfig?.theme
        let raw = server?.raw.mapValues(\.value) ?? [:]
        let baseRadius = base.borderRadius.isFinite ? min(48, max(0, base.borderRadius)) : 16
        fontFamily = raw["fontFamily"] as? String ?? base.fontFamily
        let size = (raw["baseFontSize"] as? NSNumber)?.doubleValue ?? Double(server?.baseFontSize ?? 16)
        baseFontSize = size.isFinite ? min(32, max(12, size)) : 16
        density =
            ["compact", "comfortable", "spacious"].contains(server?.density ?? "")
            ? server!.density! : "comfortable"
        let radii: [String: Double] = ["xs": 4, "s": 8, "m": 12, "l": 16, "xl": 24]
        let radius =
            (raw["messageBubbleRadius"] as? NSNumber)?.doubleValue
            ?? radii[raw["messageBubbleRadius"] as? String ?? ""]
            ?? Double(server?.borderRadius ?? Int(baseRadius))
        messageBubbleRadius = radius.isFinite ? min(48, max(0, radius)) : 16
        backgroundImageURL = server?.backgroundImage.flatMap(URL.init(string:)).flatMap {
            $0.isHTTP ? $0 : nil
        }
        timestamps = MessageTimestampSettings(
            widgetTheme: server, configurationTheme: configuration.theme)
        disabledNumbersHyperlink = base.disabledNumbersHyperlink
        let dark: Bool
        switch appearance {
        case .system: dark = server?.darkMode ?? (base.darkMode || systemDarkMode)
        case .light: dark = false
        case .dark: dark = true
        }
        darkMode = dark
        func pick(_ serverValue: String?, _ fallback: String) -> String {
            serverValue?.isEmpty == false ? serverValue! : fallback
        }
        func adaptive(_ value: String, lightDefaults: [String], darkValue: String) -> String {
            dark && lightDefaults.contains(value.uppercased()) ? darkValue : value
        }
        primaryColor = pick(server?.primaryColor, base.primaryColor)
        backgroundColor = pick(
            server?.backgroundColor,
            adaptive(base.backgroundColor, lightDefaults: ["#FFFFFF"], darkValue: "#0F172A"))
        surfaceColor = pick(
            server?.surfaceColor,
            adaptive(base.surfaceColor, lightDefaults: ["#F5F5F5", "#F8FAFC"], darkValue: "#1E293B"))
        textColor = pick(
            server?.textColor,
            adaptive(base.textColor, lightDefaults: ["#1A1A1A", "#1E293B"], darkValue: "#E2E8F0"))
        mutedTextColor = pick(server?.textMutedColor, dark ? "#94A3B8" : "#64748B")
        headerBackgroundColor = pick(server?.headerBackgroundColor, primaryColor)
        headerTextColor = pick(server?.headerTextColor, "#FFFFFF")
        userBubbleColor = pick(server?.userBubbleColor, primaryColor)
        userBubbleTextColor = pick(server?.userBubbleTextColor, "#FFFFFF")
        assistantBubbleColor = pick(server?.assistantBubbleColor, dark ? surfaceColor : "#F1F5F9")
        assistantBubbleTextColor = pick(server?.assistantBubbleTextColor, textColor)
        composeBarBackgroundColor = pick(
            server?.composeBarBackgroundColor, dark ? "#1E293B" : "#FFFFFF")
        composeBarTextColor = pick(server?.composeBarTextColor, textColor)
        composeBarPlaceholderColor = pick(server?.composeBarPlaceholderColor, mutedTextColor)
        borderColor = pick(server?.borderColor, dark ? "#334155" : "#E2E8F0")
        borderRadius = min(48, max(0, Double(server?.borderRadius ?? Int(baseRadius))))

    }
}

public enum ConnectionStatus: String, Sendable { case notConnected, connecting, connected }
public struct UIConfigurationError: Error, LocalizedError, Sendable {
    public let message: String
    public var errorDescription: String? { message }
    public init(_ message: String) { self.message = message }
}

#if canImport(ArtemisSocketSDK)
    public enum SDKConfigurationLoader {
        public static func createDefault(
            projectId: String, endpoint: String, apiKey: String? = nil,
            bootstrapToken: String? = nil, channelId: String? = nil,
            channelName: String? = nil
        ) throws -> SDKConfiguration {
            guard !projectId.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
                throw UIConfigurationError("projectId is required")
            }
            guard let url = URL(string: endpoint), ["http", "https"].contains(url.scheme?.lowercased())
            else {
                throw UIConfigurationError("endpoint must be an HTTP(S) URL")
            }
            guard (apiKey != nil) != (bootstrapToken != nil) else {
                throw UIConfigurationError("Provide exactly one of apiKey or bootstrapToken")
            }
            return SDKConfiguration(
                environment: "dev",
                connection: ConnectionConfig(
                    projectId: projectId, endpoint: endpoint, apiKey: apiKey, bootstrapToken: bootstrapToken),
                channel: ChannelConfig(channelId: channelId, channelName: channelName))
        }
        @MainActor public static func load(
            fromBundle bundle: Bundle = .main, resourceName: String = "sdk_configurations",
            environment: String? = nil,
            runtimeUserContext: SDKUserContext? = nil
        ) throws -> SDKConfiguration {
            try AgentSDK.initialize(
                fromBundle: bundle, resourceName: resourceName, environment: environment,
                runtimeUserContext: runtimeUserContext
            ).configuration
        }
    }
#endif

public enum AgentChatUI {
    public static func view(
        configuration: SDKConfiguration? = nil, title: String = "Chat", fonts: ChatFonts? = nil,
        environment: String? = nil, configResource: String = "sdk_configurations",
        runtimeUserContext: SDKUserContext? = nil, headerBuilder: ChatHeaderBuilder? = nil,
        footerBuilder: ChatFooterBuilder? = nil, templateRegistry: RichTemplateRegistry? = nil,
        uiOptions: ChatUIOptions? = nil, onEvent: ArtemisUiListener? = nil,
        onClose: (() -> Void)? = nil
    ) -> AgentChatView {
        AgentChatView(
            configuration: configuration, title: title, fonts: fonts, environment: environment,
            configResource: configResource, runtimeUserContext: runtimeUserContext,
            headerBuilder: headerBuilder,
            footerBuilder: footerBuilder, templateRegistry: templateRegistry, uiOptions: uiOptions,
            onEvent: onEvent, onClose: onClose)
    }

    #if canImport(UIKit)
        /// Pushes chat onto an existing navigation stack. Returns false if no stack
        /// is available or chat is already its top screen.
        @MainActor @discardableResult
        public static func show(
            in controller: UIViewController, configuration: SDKConfiguration? = nil,
            title: String = "Chat", fonts: ChatFonts? = nil, environment: String? = nil,
            configResource: String = "sdk_configurations", runtimeUserContext: SDKUserContext? = nil,
            headerBuilder: ChatHeaderBuilder? = nil, footerBuilder: ChatFooterBuilder? = nil,
            templateRegistry: RichTemplateRegistry? = nil, uiOptions: ChatUIOptions? = nil,
            hidesBottomBarWhenPushed: Bool = true, animated: Bool = true,
            onEvent: ArtemisUiListener? = nil
        ) -> Bool {
            guard
                let navigationController = (controller as? UINavigationController)
                    ?? controller.navigationController,
                let source = navigationController.topViewController,
                !(source is ChatNavigationHostingController<AgentChatView>)
            else { return false }

            let chat = view(
                configuration: configuration, title: title, fonts: fonts, environment: environment,
                configResource: configResource, runtimeUserContext: runtimeUserContext,
                headerBuilder: headerBuilder, footerBuilder: footerBuilder,
                templateRegistry: templateRegistry, uiOptions: uiOptions, onEvent: onEvent
            ) { [weak navigationController, weak source] in
                guard let navigationController, let source,
                    navigationController.topViewController is ChatNavigationHostingController<AgentChatView>,
                    navigationController.viewControllers.contains(where: { $0 === source })
                else { return }
                navigationController.popToViewController(source, animated: animated)
            }
            let host = ChatNavigationHostingController(rootView: chat)
            host.title = title
            host.hidesBottomBarWhenPushed = hidesBottomBarWhenPushed
            navigationController.pushViewController(host, animated: animated)
            return true
        }

        @MainActor public static func present(
            from controller: UIViewController, configuration: SDKConfiguration? = nil,
            title: String = "Chat", fonts: ChatFonts? = nil, environment: String? = nil,
            configResource: String = "sdk_configurations", runtimeUserContext: SDKUserContext? = nil,
            headerBuilder: ChatHeaderBuilder? = nil, footerBuilder: ChatFooterBuilder? = nil,
            templateRegistry: RichTemplateRegistry? = nil, uiOptions: ChatUIOptions? = nil,
            onEvent: ArtemisUiListener? = nil
        ) {
            let chat = view(
                configuration: configuration, title: title, fonts: fonts, environment: environment,
                configResource: configResource, runtimeUserContext: runtimeUserContext,
                headerBuilder: headerBuilder,
                footerBuilder: footerBuilder, templateRegistry: templateRegistry, uiOptions: uiOptions,
                onEvent: onEvent
            ) { [weak controller] in
                controller?.dismiss(animated: true)
            }
            let host = UIHostingController(rootView: chat)
            let navigationController = UINavigationController(rootViewController: host)
            // AgentChatView provides its own header and close action.
            navigationController.setNavigationBarHidden(true, animated: false)
            navigationController.modalPresentationStyle = .fullScreen
            controller.present(navigationController, animated: true)
        }
    #endif
}

#if os(iOS)
    private struct ReleasedContactCenterCall {
        let endpoint: ContactCenterCallEndpoint
        let customer: ContactCenterCustomer
    }

    private enum ContactCenterCallSetupError: Error, LocalizedError {
        case endpointTimedOut
        case sbcUnavailable
        case sbcTimedOut
        case callEnded

        var errorDescription: String? {
            switch self {
            case .endpointTimedOut: return "Timed out waiting for Contact Center SIP credentials"
            case .sbcUnavailable: return "Contact Center SBC details are unavailable"
            case .sbcTimedOut: return "Timed out waiting for Contact Center SBC details"
            case .callEnded: return "The Contact Center call ended"
            }
        }
    }
#endif

@MainActor public final class AgentChatViewModel: ObservableObject {
    @Published public private(set) var messages: [Message] = []
    @Published public private(set) var status: ConnectionStatus = .notConnected
    @Published public private(set) var isInternetAvailable = true
    @Published public private(set) var isTyping = false
    @Published public private(set) var activityText: String?
    @Published public private(set) var transferStatus: AgentTransferStatus = .none
    @Published public private(set) var contactCenterCall: ContactCenterCall?
    #if os(iOS)
        @Published private(set) var contactCenterCallStatus: ContactCenterCallPresentationStatus = .idle
        @Published private(set) var contactCenterError: String?
        @Published private(set) var contactCenterMediaController: ContactCenterCallMediaController?
        @Published private(set) var isContactCenterMuted = false
        @Published private(set) var isContactCenterCameraEnabled = true
        @Published private(set) var isContactCenterSpeakerEnabled = false
        private var contactCenterCapabilities: ContactCenterSessionCapabilities?
        private var contactCenterSbcDetails: ContactCenterSbcDetails?
        private var contactCenterSbcRequestId: String?
        private var contactCenterEndpoint: ContactCenterCallEndpoint?
        private var reportedContactCenterEndedCallIds = Set<String>()
        private var pendingAcceptedCallId: String?
        private var releasedCallParts: [String: ReleasedContactCenterCall] = [:]
        private var endpointReleaseCallId: String?
        private var endpointReleaseContinuation: CheckedContinuation<ReleasedContactCenterCall, Error>?
        private var endpointReleaseTimeout: Task<Void, Never>?
        private var sbcDetailsContinuation: CheckedContinuation<ContactCenterSbcDetails, Error>?
        private var sbcDetailsTimeout: Task<Void, Never>?
    #endif
    @Published private(set) var scrollToBottomRequest = 0
    @Published private(set) var forceScrollRequest = 0
    @Published public private(set) var theme: ChatTheme?
    @Published public private(set) var strings = ChatStrings()
    private var stringOverrides: ChatStrings?
    var showAnsweredByAI: Bool {
        sdk?.configuration.features.showAnsweredByAI ?? configuration?.features.showAnsweredByAI ?? false
    }
    public func configureStrings(_ overrides: ChatStrings?) {
        stringOverrides = overrides
        let localization = sdk?.configuration.localization ?? configuration?.localization
        strings =
            overrides
            ?? ChatStrings(
                localeIdentifier: localization?.defaultLocale ?? "en",
                fallbackLocaleIdentifier: localization?.fallbackLocale ?? "en",
                overrides: localization?.overrides ?? [:])
    }
    @Published public var errorMessage: String?
    @Published public var composeText = ""
    @Published public private(set) var chatSpeechDictationAvailable = false
    @Published public private(set) var dictationStatus: ChatDictationStatus = .idle
    @Published public private(set) var dictationPartialText = ""
    @Published public private(set) var dictationNotice: String?
    @Published public private(set) var dictationWarning = false
    @Published public private(set) var dictationElapsedSeconds = 0
    /// True when the host enabled `FeaturesConfig.enableTextToSpeech` and the
    /// Runtime session advertises `chatSpeech.readAloud`.
    @Published public private(set) var readAloudAvailable = false
    /// The user's speaker toggle. Off until the user turns it on.
    @Published public private(set) var readAloudEnabled = false
    /// The assistant message currently being read aloud, if any.
    @Published public private(set) var readAloudSpeakingMessageId: String?
    /// True when the host enabled `FeaturesConfig.enableSpeechToSpeech` (iOS only).
    @Published public internal(set) var voiceConversationAvailable = false
    /// Whether the chat or the voice conversation panel is shown.
    @Published public internal(set) var interactionMode: ChatInteractionMode = .chat
    @Published public internal(set) var voiceState: VoiceState = .idle
    /// The user's words as the Runtime recognises them in the current voice conversation.
    @Published public internal(set) var voiceTranscript = ""
    @Published public internal(set) var voiceMuted = false
    @Published var voiceError: VoiceConversationError?
    @Published public internal(set) var pendingAttachments: [ChatAttachment] = []
    @Published public internal(set) var attachmentDrafts: [AttachmentDraft] = []
    @Published public internal(set) var isUploadingAttachment = false
    @Published public internal(set) var uploadingFilename: String?
    @Published public internal(set) var isSending = false
    @Published public internal(set) var attachmentsAllowed = false
    @Published var sentAttachments: [String: [ChatAttachment]] = [:]
    var uiEventHandler: ArtemisUiListener?
    private var lastUiTypingState = false
    public private(set) var sdk: AgentSDK?
    public let presentation = ChatPresentationState()
    var attachmentSessionId: String?
    var uploadTask: Task<Void, Never>?
    var attachmentsUnavailable = false
    private var connectionTask: Task<Void, Never>?
    private var presenceTask: Task<Void, Never>?
    private var sdkCancellable: AnyCancellable?
    private var chatCancellable: AnyCancellable?
    private var chatSpeechCancellable: AnyCancellable?
    private var chatSpeechAvailabilityCancellable: AnyCancellable?
    #if os(iOS)
        private var dictationCapture: ChatSpeechAudioCapture?
        private var dictationAudioDrainTask: Task<Void, Never>?
        private var dictationStartTimeoutTask: Task<Void, Never>?
        private var dictationFinalTimeoutTask: Task<Void, Never>?
        private var dictationWarningTask: Task<Void, Never>?
        private var dictationLimitTask: Task<Void, Never>?
        private var dictationElapsedTask: Task<Void, Never>?
        private var dictationStartedAt: Date?
        private var dictationRequestId: String?
        private var dictationId: String?
        private var dictationSequence = 0
        private var lastDictationPartialSequence = -1
        private var pendingDictationFrames: [String] = []
        private var orphanDictationRequests: [String] = []
        private var dictationStartSent = false
        private var dictationStopRequested = false
        private var dictationDisabledForSession = false
        private var dictationEchoGuardUntil: Date?
    #endif
    private var readAloudRuntimeAvailable = false
    private var readAloudDisabledForSession = false
    var widgetMode: ChatWidgetMode = .unified
    var voiceFrameCancellable: AnyCancellable?
    lazy var voiceConversation = makeVoiceConversation()
    private lazy var readAloud = ChatReadAloudQueue(
        send: { [weak self] frame in
            guard let sdk = self?.sdk else { return false }
            do {
                try sdk.sendChatSpeechMessage(frame)
                return true
            } catch {
                return false
            }
        },
        makePlayer: { [weak self] in self?.makeReadAloudPlayer() },
        onChange: { [weak self] in self?.syncReadAloudState() },
        onError: { [weak self] code, _ in self?.handleReadAloudError(code) })
    #if os(iOS)
        private var contactCenterCancellable: AnyCancellable?
        private var networkPathMonitor: NWPathMonitor?
        private let networkPathMonitorQueue = DispatchQueue(label: "com.kore.artemis.chat-network")
    #endif
    private let configuration: SDKConfiguration?
    private let environment: String?
    private let configResource: String
    private let runtimeUserContext: SDKUserContext?
    private var surveys: [String: SurveyPresentation] = [:]
    private var systemDarkMode = false
    private var appearance: ChatAppearance = .light
    public func updateAppearance(isDark: Bool) {
        systemDarkMode = isDark
        updatePolicy()
    }
    func configureAppearance(_ appearance: ChatAppearance, systemIsDark: Bool) {
        self.appearance = appearance
        systemDarkMode = systemIsDark
        updatePolicy()
    }
    public var placeholder: String {
        sdk?.getWidgetConfig()?.placeholderText ?? strings("Type a message...")
    }
    public var statusText: String {
        if status == .connecting {
            return sdk?.getWidgetConfig()?.connectingStatusText ?? strings("Connecting…")
        }
        if status != .connected { return strings("Disconnected") }
        switch transferStatus {
        case .queued: return strings("Waiting for a human agent…")
        case .connected: return strings("Connected to a human agent")
        default: return strings("Connected")
        }
    }
    public var contactCenterEnabled: Bool {
        sdk?.configuration.features.enableContactCenter ?? configuration?.features.enableContactCenter
            ?? false
    }
    #if os(iOS)
        var shouldShowContactCenterCall: Bool {
            contactCenterCall != nil && contactCenterCallStatus != .idle
        }

        func acceptContactCenterCall() async {
            guard let call = contactCenterCall, contactCenterCallStatus == .incoming,
                let sdk, sdk.isConnected()
            else { return }
            var accepted = false
            do {
                let controller = try makeContactCenterMediaController(sdk: sdk)
                contactCenterCallStatus = .permissionPending
                contactCenterError = nil
                try await controller.waitUntilReady()
                guard contactCenterCall?.callId == call.callId,
                    contactCenterCallStatus == .permissionPending
                else { return }
                try await controller.requestPermissions(for: call.callType)
                guard contactCenterCall?.callId == call.callId,
                    contactCenterCallStatus == .permissionPending
                else { return }
                isContactCenterSpeakerEnabled = call.callType == .video

                pendingAcceptedCallId = call.callId
                try sdk.respondToContactCenterCall(.accepted, call: call)
                accepted = true
                contactCenterCallStatus = .connecting

                let released = try await waitForEndpointRelease(callId: call.callId)
                guard contactCenterCall?.callId == call.callId,
                    contactCenterCallStatus == .connecting
                else { return }
                let sbc = try await resolveContactCenterSbc(endpoint: released.endpoint, sdk: sdk)
                guard contactCenterCall?.callId == call.callId,
                    contactCenterCallStatus == .connecting
                else { return }
                try controller.startCall(
                    call: call, endpoint: released.endpoint, customer: released.customer, sbc: sbc)
            } catch {
                if contactCenterCall?.callId == call.callId {
                    try? sdk.respondToContactCenterCall(
                        accepted ? .terminated : .rejected, call: call, reason: error.localizedDescription)
                    contactCenterMediaController?.stopCall()
                    contactCenterMediaController = nil
                    pendingAcceptedCallId = nil
                    contactCenterError = error.localizedDescription
                    contactCenterCallStatus = .error
                    emitUiEvent(.contactCenterStateChanged(
                        state: "error", reason: error.localizedDescription, callId: call.callId))
                    emitUiEvent(.contactCenterError(message: error.localizedDescription))
                }
            }
        }

        func rejectContactCenterCall() async {
            guard let call = contactCenterCall,
                contactCenterCallStatus == .incoming || contactCenterCallStatus == .unavailable
            else { return }
            let previousStatus = contactCenterCallStatus
            guard let sdk else {
                contactCenterError = "The call response could not be sent because chat is disconnected."
                return
            }

            contactCenterError = nil
            contactCenterCallStatus = .declining
            do {
                try await sdk.respondToContactCenterCallAsync(.rejected, call: call, reason: "user_rejected")
                guard contactCenterCall?.callId == call.callId, contactCenterCallStatus == .declining else {
                    return
                }
                emitUiEvent(.contactCenterCallRejected(callId: call.callId, reason: "user_rejected"))
                emitContactCenterEnded(callId: call.callId, reason: "user_rejected")
                resetContactCenterCall(status: .idle)
            } catch {
                guard contactCenterCall?.callId == call.callId, contactCenterCallStatus == .declining else {
                    return
                }
                contactCenterError = error.localizedDescription
                contactCenterCallStatus = previousStatus
                emitUiEvent(.contactCenterError(message: error.localizedDescription))
            }
        }

        func endContactCenterCall() {
            guard let call = contactCenterCall else { return }
            try? sdk?.respondToContactCenterCall(.terminated, call: call, reason: "user_ended")
            emitContactCenterEnded(callId: call.callId, reason: "user_ended")
            resetContactCenterCall(status: .idle)
        }

        func dismissContactCenterCall() {
            resetContactCenterCall(status: .idle)
        }

        func setContactCenterMuted(_ muted: Bool) {
            isContactCenterMuted = muted
            contactCenterMediaController?.setMuted(muted)
        }

        func setContactCenterCameraEnabled(_ enabled: Bool) {
            isContactCenterCameraEnabled = enabled
            contactCenterMediaController?.setCameraEnabled(enabled)
        }

        func setContactCenterSpeakerEnabled(_ enabled: Bool) {
            isContactCenterSpeakerEnabled = enabled
            contactCenterMediaController?.setSpeakerEnabled(enabled)
        }

        private func handleContactCenterEvent(_ event: ContactCenterEvent) {
            switch event {
            case .capabilities(let capabilities):
                contactCenterCapabilities = capabilities
                if contactCenterEnabled && (!capabilities.enabled || !capabilities.sbcDetails) {
                    let reason = capabilities.disabledReason
                        ?? "Contact Center calls are not enabled for this session."
                    emitUiEvent(.contactCenterStateChanged(state: "unsupported", reason: reason))
                    emitUiEvent(.contactCenterUnsupported(reason: reason, capabilities: capabilities))
                }
                guard contactCenterEnabled, capabilities.enabled, capabilities.sbcDetails,
                    contactCenterSbcRequestId == nil, let sdk
                else { return }
                emitUiEvent(.contactCenterStateChanged(state: "sbc_pending"))
                do { contactCenterSbcRequestId = try sdk.requestContactCenterSbcDetails() }
                catch {
                    contactCenterError = error.localizedDescription
                    emitUiEvent(.contactCenterError(message: error.localizedDescription))
                }

            case .sbcDetails(let requestId, let ready, let details):
                if let requestId, requestId != contactCenterSbcRequestId { return }
                if let details {
                    contactCenterSbcDetails = details
                    emitUiEvent(.agentMediaSbcDetailsChanged(details))
                    emitUiEvent(.contactCenterStateChanged(state: "ready"))
                    emitUiEvent(.contactCenterReady(details))
                    sbcDetailsTimeout?.cancel()
                    sbcDetailsTimeout = nil
                    sbcDetailsContinuation?.resume(returning: details)
                    sbcDetailsContinuation = nil
                } else if ready {
                    emitUiEvent(.contactCenterStateChanged(
                        state: "unsupported", reason: "SBC details are unavailable"))
                    emitUiEvent(.contactCenterUnsupported(reason: "SBC details are unavailable"))
                    failSbcDetailsWait(ContactCenterCallSetupError.sbcUnavailable)
                }

            case .incomingCall(let call):
                cancelDictation()
                suspendReadAloud()
                stopVoiceConversation()
                guard contactCenterEnabled else { return }
                if let existing = contactCenterCall, contactCenterCallStatus != .idle,
                    existing.callId != call.callId
                { return }
                reportedContactCenterEndedCallIds.remove(call.callId)
                contactCenterCall = call
                emitUiEvent(.contactCenterStateChanged(state: "incoming", callId: call.callId))
                emitUiEvent(.contactCenterIncomingCall(call))
                emitUiEvent(.agentMediaInvite(
                    callType: call.callType.rawValue, conversationId: call.conversationId,
                    providerConversationId: call.providerConversationId, providerAccountId: nil,
                    mediaSessionId: call.mediaSessionId, idempotencyKey: nil,
                    callId: call.callId, displayName: call.displayName))
                contactCenterError = nil
                isContactCenterMuted = false
                isContactCenterCameraEnabled = true
                let supported = contactCenterCapabilities?.enabled == true
                    && contactCenterCapabilities?.sbcDetails == true
                if !supported {
                    contactCenterError = contactCenterCapabilities?.disabledReason
                        ?? "Contact Center calls are not enabled for this session."
                    contactCenterCallStatus = .unavailable
                    emitUiEvent(.contactCenterUnsupported(
                        reason: contactCenterError ?? "Contact Center calls are not enabled for this session.",
                        capabilities: contactCenterCapabilities))
                } else if call.callType == .video, contactCenterCapabilities?.agentVideo == false {
                    contactCenterError = "Video calling is not enabled for this session."
                    contactCenterCallStatus = .unavailable
                    emitUiEvent(.contactCenterUnsupported(
                        reason: contactCenterError ?? "Video calling is not enabled for this session.",
                        capabilities: contactCenterCapabilities))
                } else {
                    contactCenterCallStatus = .incoming
                }

            case .endpointReleased(let callId, let endpoint, let customer):
                contactCenterEndpoint = endpoint
                emitUiEvent(.contactCenterStateChanged(state: "connecting", callId: callId))
                emitUiEvent(.agentMediaEndpointReleased(
                    callId: callId, endpoint: endpoint, customer: customer))
                guard pendingAcceptedCallId == callId else { return }
                let released = ReleasedContactCenterCall(endpoint: endpoint, customer: customer)
                if endpointReleaseCallId == callId, let continuation = endpointReleaseContinuation {
                    endpointReleaseTimeout?.cancel()
                    endpointReleaseTimeout = nil
                    endpointReleaseCallId = nil
                    endpointReleaseContinuation = nil
                    continuation.resume(returning: released)
                } else {
                    releasedCallParts[callId] = released
                }

            case .callTerminated(let callId, let reason):
                emitContactCenterEnded(callId: callId, reason: reason)
                guard let call = contactCenterCall,
                    callId == nil || callId == call.callId
                else { return }
                cancelEndpointRelease(with: ContactCenterCallSetupError.callEnded)
                pendingAcceptedCallId = nil
                contactCenterError = reason
                resetContactCenterCall(status: .idle)
            }
        }

        private func makeContactCenterMediaController(sdk: AgentSDK) throws -> ContactCenterCallMediaController {
            if let contactCenterMediaController { return contactCenterMediaController }
            let controller = try ContactCenterCallMediaController(
                endpoint: sdk.configuration.connection.endpoint,
                scriptURLOverride: sdk.configuration.contactCenter.sipStackUrl)
            controller.onEvent = { [weak self, weak controller] event in
                guard let self, let controller, self.contactCenterMediaController === controller else { return }
                switch event {
                case .ready: break
                case .connected:
                    self.contactCenterCallStatus = .inCall
                    if let call = self.contactCenterCall {
                        self.emitUiEvent(.contactCenterCallAccepted(
                            callId: call.callId, callType: call.callType.rawValue,
                            endpoint: self.contactCenterEndpoint))
                        self.emitUiEvent(.contactCenterStateChanged(
                            state: "in_call", callId: call.callId))
                    }
                case .localStream(let callId, let callType):
                    self.emitUiEvent(.contactCenterLocalStream(callId: callId, callType: callType))
                case .remoteStream(let callId, let callType):
                    self.emitUiEvent(.contactCenterRemoteStream(callId: callId, callType: callType))
                case .terminated(let reason):
                    let callId = self.contactCenterCall?.callId
                    self.emitContactCenterEnded(callId: callId, reason: reason)
                    self.resetContactCenterCall(status: .idle)
                case .failed(let message):
                    if let call = self.contactCenterCall,
                        self.pendingAcceptedCallId == call.callId
                    {
                        try? self.sdk?.respondToContactCenterCall(.terminated, call: call, reason: message)
                    }
                    self.contactCenterError = message
                    self.resetContactCenterCall(status: .error, keepCall: true)
                    self.emitUiEvent(.contactCenterStateChanged(
                        state: "error", reason: message, callId: self.contactCenterCall?.callId))
                    self.emitUiEvent(.contactCenterError(message: message))
                }
            }
            contactCenterMediaController = controller
            return controller
        }

        private func emitContactCenterEnded(callId: String?, reason: String?) {
            if let callId, !reportedContactCenterEndedCallIds.insert(callId).inserted { return }
            if reportedContactCenterEndedCallIds.count > 100 { reportedContactCenterEndedCallIds.removeAll() }
            emitUiEvent(.contactCenterStateChanged(state: "ended", reason: reason, callId: callId))
            emitUiEvent(.contactCenterCallEnded(callId: callId, reason: reason))
            emitUiEvent(.agentMediaCallTerminated(callId: callId, reason: reason))
        }

        private func waitForEndpointRelease(callId: String) async throws -> ReleasedContactCenterCall {
            if let released = releasedCallParts.removeValue(forKey: callId) { return released }
            return try await withCheckedThrowingContinuation {
                (continuation: CheckedContinuation<ReleasedContactCenterCall, Error>) in
                endpointReleaseCallId = callId
                endpointReleaseContinuation = continuation
                endpointReleaseTimeout?.cancel()
                endpointReleaseTimeout = Task { [weak self] in
                    do { try await Task.sleep(nanoseconds: 20_000_000_000) } catch { return }
                    guard self?.endpointReleaseCallId == callId else { return }
                    self?.cancelEndpointRelease(with: ContactCenterCallSetupError.endpointTimedOut)
                }
            }
        }

        private func resolveContactCenterSbc(
            endpoint: ContactCenterCallEndpoint, sdk: AgentSDK
        ) async throws -> ContactCenterSbcDetails {
            let uriDomain = endpoint.sipURI?
                .trimmingCharacters(in: .whitespacesAndNewlines)
                .replacingOccurrences(of: "^sips?:", with: "", options: .regularExpression)
                .split(separator: "@", maxSplits: 1).dropFirst().first
                .map { String($0).split(whereSeparator: { ";:>".contains($0) }).first.map(String.init) ?? String($0) }
            let configuredDomain = endpoint.domain?.trimmingCharacters(in: .whitespacesAndNewlines)
            if !endpoint.addresses.isEmpty,
                let domain = (configuredDomain?.isEmpty == false ? configuredDomain : uriDomain),
                !domain.isEmpty
            {
                return ContactCenterSbcDetails(
                    addresses: endpoint.addresses, domain: domain, iceServers: endpoint.iceServers)
            }
            if let contactCenterSbcDetails { return contactCenterSbcDetails }
            if contactCenterSbcRequestId == nil {
                contactCenterSbcRequestId = try sdk.requestContactCenterSbcDetails()
            }
            return try await withCheckedThrowingContinuation {
                (continuation: CheckedContinuation<ContactCenterSbcDetails, Error>) in
                if let contactCenterSbcDetails {
                    continuation.resume(returning: contactCenterSbcDetails)
                    return
                }
                sbcDetailsContinuation = continuation
                sbcDetailsTimeout?.cancel()
                sbcDetailsTimeout = Task { [weak self] in
                    do { try await Task.sleep(nanoseconds: 10_000_000_000) } catch { return }
                    self?.failSbcDetailsWait(ContactCenterCallSetupError.sbcTimedOut)
                }
            }
        }

        private func failSbcDetailsWait(_ error: Error) {
            sbcDetailsTimeout?.cancel()
            sbcDetailsTimeout = nil
            sbcDetailsContinuation?.resume(throwing: error)
            sbcDetailsContinuation = nil
        }

        private func cancelEndpointRelease(with error: Error) {
            endpointReleaseTimeout?.cancel()
            endpointReleaseTimeout = nil
            endpointReleaseCallId = nil
            endpointReleaseContinuation?.resume(throwing: error)
            endpointReleaseContinuation = nil
        }

        private func resetContactCenterCall(
            status: ContactCenterCallPresentationStatus, keepCall: Bool = false
        ) {
            cancelEndpointRelease(with: ContactCenterCallSetupError.callEnded)
            sbcDetailsTimeout?.cancel()
            sbcDetailsTimeout = nil
            sbcDetailsContinuation?.resume(throwing: ContactCenterCallSetupError.callEnded)
            sbcDetailsContinuation = nil
            releasedCallParts.removeAll()
            pendingAcceptedCallId = nil
            contactCenterEndpoint = nil
            contactCenterMediaController?.stopCall()
            contactCenterMediaController = nil
            contactCenterCallStatus = status
            isContactCenterMuted = false
            isContactCenterCameraEnabled = true
            isContactCenterSpeakerEnabled = false
            if !keepCall { contactCenterCall = nil }
        }

        private func finishContactCenterCallBeforeStopping() {
            if let call = contactCenterCall {
                switch contactCenterCallStatus {
                case .incoming, .unavailable:
                    try? sdk?.respondToContactCenterCall(.rejected, call: call, reason: "chat_closed")
                case .permissionPending:
                    let decision: ContactCenterCallDecision = pendingAcceptedCallId == call.callId
                        ? .terminated : .rejected
                    try? sdk?.respondToContactCenterCall(decision, call: call, reason: "chat_closed")
                case .connecting, .inCall:
                    try? sdk?.respondToContactCenterCall(.terminated, call: call, reason: "chat_closed")
                default: break
                }
            }
            resetContactCenterCall(status: .idle)
        }
    #endif
    public var thoughtsEnabled: Bool {
        guard let sdk, sdk.configuration.chat.enableThoughts, sdk.configuration.features.enableActivityUpdates,
            let scope = sdk.getSessionScope(), scope.showActivityUpdates
        else { return false }
        return scope.activityVisibilityPolicy["enabled"]?.value as? Bool != false
            && scope.activityVisibilityPolicy["thoughtSummaries"]?.value as? Bool == true
    }
    public var thoughtToolNamesVisible: Bool {
        sdk?.getSessionScope()?.activityVisibilityPolicy["exposeToolNames"]?.value as? Bool == true
    }
    public var feedbackEnabled: Bool {
        sdk?.configuration.features.enableFeedback ?? configuration?.features.enableFeedback ?? true
    }
    var sendAllDeepLink: Bool {
        sdk?.configuration.features.sendAllDeepLink ?? configuration?.features.sendAllDeepLink ?? false
    }
    var connectionEndpoint: String? {
        sdk?.configuration.connection.endpoint ?? configuration?.connection.endpoint
    }
    public var citationsEnabled: Bool {
        sdk?.configuration.features.enableCitations ?? configuration?.features.enableCitations ?? true
    }

    public init(
        configuration: SDKConfiguration?, environment: String?, configResource: String,
        runtimeUserContext: SDKUserContext?,
        headerBuilder: ChatHeaderBuilder? = nil, footerBuilder: ChatFooterBuilder? = nil,
        templateRegistry: RichTemplateRegistry? = nil, appearance: ChatAppearance = .light
    ) {
        self.configuration = configuration
        self.environment = environment
        self.configResource = configResource
        self.runtimeUserContext = runtimeUserContext
        self.appearance = appearance
    }
    public func start() {
        #if os(iOS)
            startInternetMonitoring()
        #endif
        if let sdk {
            if !sdk.isConnected(), connectionTask == nil { connect(sdk) }
            return
        }
        do {
            let created: AgentSDK
            if let configuration {
                created = AgentSDK.create(
                    with: runtimeUserContext.map { configuration.copyForUI(context: $0) } ?? configuration)
            } else {
                created = try AgentSDK.initialize(
                    fromBundle: .main, resourceName: configResource, environment: environment,
                    runtimeUserContext: runtimeUserContext)
            }
            sdk = created
            configureStrings(stringOverrides)
            theme = ChatTheme(
                configuration: created.configuration, widgetConfig: created.getWidgetConfig(),
                appearance: appearance)
            sdkCancellable = created.sdkEvents.sink { [weak self] event in self?.handle(event) }
            chatCancellable = created.chatEvents.sink { [weak self] event in self?.handle(event) }
            #if os(iOS)
                chatSpeechCancellable = created.chatSpeechEvents.sink { [weak self] event in
                    self?.handleChatSpeechEvent(event)
                }
            #endif
            chatSpeechAvailabilityCancellable = created.chatSpeechAvailability.sink { [weak self] availability in
                self?.handleChatSpeechAvailability(availability)
            }
            voiceFrameCancellable = created.voiceFrames.sink { [weak self] frame in
                self?.voiceConversation.handle(frame)
            }
            refreshVoiceConversationAvailability(created)
            #if os(iOS)
                contactCenterCancellable = created.contactCenterEvents.sink { [weak self] event in
                    self?.handleContactCenterEvent(event)
                }
            #endif
            connect(created)
        } catch {
            status = .notConnected
            errorMessage = strings(error.localizedDescription)
        }
    }
    func refreshAfterForeground() {
        start()
        guard let sdk else { return }
        messages = sdk.getMessages()
        sdk.refreshHistory()
    }
    private func connect(_ sdk: AgentSDK) {
        status = .connecting
        emitUiEvent(.connectionChanged(status: "CONNECTING"))
        connectionTask = Task { [weak self, weak sdk] in
            guard let self, let sdk else { return }
            defer { self.connectionTask = nil }
            do {
                _ = try await sdk.connect()
                guard self.sdk === sdk else { return }
                self.messages = sdk.getMessages()
                self.updatePolicy()
            } catch {
                guard self.sdk === sdk else { return }
                self.status = .notConnected
                self.errorMessage = strings(error.localizedDescription)
            }
        }
    }
    public func send(_ text: String) {
        composeText = text
        sendComposedText()
    }

    /// Begin Runtime-backed dictation when the connected session advertises it.
    public func startDictation() {
        #if os(iOS)
            guard chatSpeechDictationAvailable, !dictationDisabledForSession,
                dictationStatus == .idle, status == .connected,
                contactCenterCall == nil, !voiceConversation.isActive, let sdk, sdk.isConnected()
            else { return }

            // Stop reading aloud before listening, and drop the first moments of
            // capture so the speaker is not transcribed.
            let wasSpeaking = readAloud.stop(.dictation)
            dictationEchoGuardUntil = wasSpeaking ? Date().addingTimeInterval(0.3) : nil

            let requestId = UUID().uuidString
            let capture = ChatSpeechAudioCapture()
            dictationRequestId = requestId
            dictationId = nil
            dictationSequence = 0
            lastDictationPartialSequence = -1
            pendingDictationFrames.removeAll()
            dictationStartSent = false
            dictationStopRequested = false
            dictationPartialText = ""
            dictationNotice = nil
            dictationWarning = false
            dictationElapsedSeconds = 0
            dictationStartedAt = nil
            dictationStatus = .starting
            dictationCapture = capture

            Task { @MainActor [weak self, weak sdk, weak capture] in
                guard let self, let sdk, let capture else { return }
                do {
                    try await capture.start()
                    guard self.dictationRequestId == requestId, self.sdk === sdk else {
                        capture.stop()
                        return
                    }
                    try sdk.sendChatSpeechMessage(.dictationStart(requestId: requestId))
                    self.dictationStartSent = true
                    self.startDictationFrameDrain(requestId: requestId)
                    self.dictationStartTimeoutTask?.cancel()
                    self.dictationStartTimeoutTask = Task { @MainActor [weak self] in
                        do { try await Task.sleep(nanoseconds: 10_000_000_000) } catch { return }
                        guard let self, self.dictationRequestId == requestId, self.dictationId == nil else {
                            return
                        }
                        self.rememberOrphanDictationRequest(requestId)
                        self.finishDictation(stopCapture: true)
                        self.dictationNotice = self.strings("Voice input timed out. Please try again.")
                    }
                } catch {
                    guard self.dictationRequestId == requestId else { return }
                    self.finishDictation(stopCapture: true)
                    if error is ChatSpeechCaptureError {
                        self.dictationNotice = self.strings(error.localizedDescription)
                    } else {
                        self.dictationNotice = self.strings("Voice input could not start. Please type your message.")
                    }
                }
            }
        #endif
    }

    /// Stop recording and add the Runtime's final transcript to the composer.
    public func stopDictation() {
        #if os(iOS)
            guard dictationStatus == .starting || dictationStatus == .listening else { return }
            guard dictationStartSent else {
                cancelDictation()
                return
            }
            dictationCapture?.stop()
            dictationAudioDrainTask?.cancel()
            dictationAudioDrainTask = nil
            dictationElapsedTask?.cancel()
            dictationElapsedTask = nil
            flushCapturedDictationFrames()
            guard dictationRequestId != nil else { return }
            dictationStopRequested = true
            dictationStatus = .stopping
            if let dictationId { sendDictationStop(dictationId) }
        #endif
    }

    /// Cancel dictation and leave the composer text unchanged.
    public func cancelDictation() {
        #if os(iOS)
            guard dictationStatus != .idle else { return }
            let requestId = dictationRequestId
            let activeDictationId = dictationId
            let shouldRememberRequest = dictationStartSent && activeDictationId == nil
            finishDictation(stopCapture: true)
            if let activeDictationId {
                try? sdk?.sendChatSpeechMessage(.dictationCancel(dictationId: activeDictationId))
            } else if shouldRememberRequest, let requestId {
                rememberOrphanDictationRequest(requestId)
            }
        #endif
    }

    public func dismissDictationNotice() {
        dictationNotice = nil
    }

    public func sendComposedText() {
        #if os(iOS)
            if dictationStatus != .idle {
                stopDictation()
                return
            }
        #endif
        guard canSend, let sdk else { return }
        let sentDraft = composeText
        let text = sentDraft.trimmingCharacters(in: .whitespacesAndNewlines)
        let attachments = pendingAttachments
        guard attachments.isEmpty || attachmentSessionId == sdk.getSessionId() else {
            resetAttachments()
            errorMessage = strings("The conversation changed. Please attach the files again.")
            return
        }
        isSending = true
        scrollToBottomRequest &+= 1
        forceScrollRequest &+= 1
        Task { [weak self] in
            guard let self else { return }
            defer { self.isSending = false }
            do {
                let metadata: [String: Any]? =
                    attachments.isEmpty
                    ? nil
                    : [
                        "attachmentIds": attachments.map(\.id),
                        "attachmentFilenames": attachments.map(\.filename),
                        "attachmentMimeTypes": attachments.map(\.mimeType),
                        "attachmentSizeBytes": attachments.map(\.sizeBytes),
                    ]
                let id = try await sdk.sendMessage(
                    text, metadata: metadata, attachmentIds: attachments.isEmpty ? nil : attachments.map(\.id)
                )
                guard self.sdk === sdk else { return }
                self.sentAttachments[id] = attachments
                self.emitUiEvent(.messageSent(messageId: id))
                if self.composeText == sentDraft {
                    self.composeText = ""
                }
                self.resetAttachments()
                self.messages = sdk.getMessages()
                if self.composeText.isEmpty {
                    try? sdk.sendUserPresence(isTyping: false)
                }
            } catch {
                self.errorMessage = strings(error.localizedDescription)
                self.emitUiEvent(.error(
                    code: "SEND_REJECTED", message: error.localizedDescription, recoverable: true))
            }
        }
    }

    #if os(iOS)
        private func startDictationFrameDrain(requestId: String) {
            dictationAudioDrainTask?.cancel()
            dictationAudioDrainTask = Task { @MainActor [weak self] in
                while !Task.isCancelled {
                    do { try await Task.sleep(nanoseconds: 100_000_000) } catch { return }
                    guard let self, self.dictationRequestId == requestId else { return }
                    self.flushCapturedDictationFrames()
                }
            }
        }

        private func flushCapturedDictationFrames() {
            guard let capture = dictationCapture else { return }
            let frames = capture.drainFrames()
            guard !frames.isEmpty else { return }
            if let guardUntil = dictationEchoGuardUntil {
                if Date() < guardUntil { return }
                dictationEchoGuardUntil = nil
            }
            for frame in frames {
                guard dictationStatus != .idle else { return }
                guard let dictationId else {
                    pendingDictationFrames.append(frame)
                    if pendingDictationFrames.count > 20 { pendingDictationFrames.removeFirst() }
                    continue
                }
                guard sendDictationAudio(frame, dictationId: dictationId) else { return }
            }
        }

        @discardableResult
        private func sendDictationAudio(_ audio: String, dictationId: String) -> Bool {
            guard let sdk else { return false }
            do {
                try sdk.sendChatSpeechMessage(
                    .dictationAudio(dictationId: dictationId, seq: dictationSequence, audio: audio))
                dictationSequence += 1
                return true
            } catch {
                failDictation(with: "The connection was lost. Voice input stopped.")
                return false
            }
        }

        private func sendDictationStop(_ dictationId: String) {
            guard let sdk else {
                failDictation(with: "The connection was lost. Voice input stopped.")
                return
            }
            do {
                try sdk.sendChatSpeechMessage(.dictationStop(dictationId: dictationId))
                dictationFinalTimeoutTask?.cancel()
                dictationFinalTimeoutTask = Task { @MainActor [weak self] in
                    do { try await Task.sleep(nanoseconds: 15_000_000_000) } catch { return }
                    guard let self, self.dictationId == dictationId else { return }
                    self.finishDictation(stopCapture: true)
                    self.dictationNotice = self.strings("The speech service took too long. Try again.")
                }
            } catch {
                failDictation(with: "The connection was lost. Voice input stopped.")
            }
        }

        private func handleChatSpeechEvent(_ event: ChatSpeechEvent) {
            switch event {
            case .started(let requestId, let dictationId, let maxDurationMs, let warnAtMs):
                guard self.dictationRequestId == requestId, self.dictationId == nil else {
                    if orphanDictationRequests.contains(requestId) {
                        orphanDictationRequests.removeAll { $0 == requestId }
                        try? sdk?.sendChatSpeechMessage(.dictationCancel(dictationId: dictationId))
                    }
                    return
                }
                self.dictationId = dictationId
                dictationStartTimeoutTask?.cancel()
                let frames = pendingDictationFrames
                pendingDictationFrames.removeAll()
                for frame in frames {
                    if !sendDictationAudio(frame, dictationId: dictationId) { return }
                }
                if dictationStopRequested {
                    sendDictationStop(dictationId)
                    return
                }
                dictationStatus = .listening
                dictationStartedAt = Date()
                dictationElapsedTask?.cancel()
                dictationElapsedTask = Task { @MainActor [weak self] in
                    while !Task.isCancelled {
                        do { try await Task.sleep(nanoseconds: 1_000_000_000) } catch { return }
                        guard let self, let startedAt = self.dictationStartedAt,
                            self.dictationId == dictationId
                        else { return }
                        self.dictationElapsedSeconds = max(0, Int(Date().timeIntervalSince(startedAt)))
                    }
                }
                let safeDuration = min(60_000, max(1_000, maxDurationMs))
                let safeWarningTime = min(max(0, warnAtMs), safeDuration)
                dictationWarningTask?.cancel()
                dictationWarningTask = Task { @MainActor [weak self] in
                    do { try await Task.sleep(nanoseconds: UInt64(safeWarningTime) * 1_000_000) } catch {
                        return
                    }
                    guard let self, self.dictationId == dictationId,
                        self.dictationStatus == .listening
                    else { return }
                    self.dictationWarning = true
                }
                dictationLimitTask?.cancel()
                dictationLimitTask = Task { @MainActor [weak self] in
                    do { try await Task.sleep(nanoseconds: UInt64(safeDuration + 2_000) * 1_000_000) } catch {
                        return
                    }
                    guard let self, self.dictationId == dictationId,
                        self.dictationStatus == .listening
                    else { return }
                    self.stopDictation()
                }

            case .partial(let dictationId, let sequence, let text, _):
                guard self.dictationId == dictationId, sequence > lastDictationPartialSequence else { return }
                lastDictationPartialSequence = sequence
                dictationPartialText = text

            case .final(let dictationId, let text, let reason):
                guard self.dictationId == dictationId else { return }
                finishDictation(stopCapture: true)
                composeText = Self.appendingDictationText(to: composeText, addition: text)
                if reason == "budget" {
                    dictationNotice = strings("Voice input is busy right now. Please type your message.")
                }

            case .error(let dictationId, let requestId, let code, _, _):
                let matches = (dictationId != nil && dictationId == self.dictationId)
                    || (requestId != nil && requestId == self.dictationRequestId)
                guard matches else { return }
                if code == "CHAT_SPEECH_UNAVAILABLE" {
                    dictationDisabledForSession = true
                    chatSpeechDictationAvailable = false
                }
                finishDictation(stopCapture: true)
                dictationNotice = dictationErrorText(code)

            case .speakAudioChunk, .speakEnd, .speakError:
                readAloud.handle(event)
            }
        }

        private func dictationErrorText(_ code: String) -> String {
            switch code {
            case "CHAT_SPEECH_UNAVAILABLE": return strings("Voice is not available in this chat right now.")
            case "CHAT_SPEECH_RATE_LIMITED": return strings("Too many voice requests. Try again in a moment.")
            case "CHAT_SPEECH_BUDGET_EXCEEDED": return strings("Voice input is busy right now. Please type your message.")
            case "CHAT_SPEECH_BUSY": return strings("Voice is busy with another request. Try again.")
            case "CHAT_SPEECH_TIMEOUT": return strings("The speech service took too long. Try again.")
            case "CHAT_SPEECH_INVALID_AUDIO": return strings("Your audio could not be used. Try again.")
            default: return strings("The speech service is not responding. Please type your message.")
            }
        }

        private func finishDictation(stopCapture: Bool) {
            dictationAudioDrainTask?.cancel()
            dictationAudioDrainTask = nil
            dictationStartTimeoutTask?.cancel()
            dictationStartTimeoutTask = nil
            dictationFinalTimeoutTask?.cancel()
            dictationFinalTimeoutTask = nil
            dictationWarningTask?.cancel()
            dictationWarningTask = nil
            dictationLimitTask?.cancel()
            dictationLimitTask = nil
            dictationElapsedTask?.cancel()
            dictationElapsedTask = nil
            dictationStartedAt = nil
            if stopCapture { dictationCapture?.stop() }
            dictationCapture = nil
            dictationRequestId = nil
            dictationId = nil
            dictationSequence = 0
            lastDictationPartialSequence = -1
            pendingDictationFrames.removeAll()
            dictationStartSent = false
            dictationStopRequested = false
            dictationWarning = false
            dictationElapsedSeconds = 0
            dictationPartialText = ""
            dictationStatus = .idle
            dictationEchoGuardUntil = nil
        }

        private func failDictation(with message: String) {
            finishDictation(stopCapture: true)
            dictationNotice = strings(message)
        }

        private func rememberOrphanDictationRequest(_ requestId: String) {
            orphanDictationRequests.append(requestId)
            if orphanDictationRequests.count > 10 { orphanDictationRequests.removeFirst() }
        }

        private static func appendingDictationText(to existing: String, addition: String) -> String {
            let added = addition.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !added.isEmpty else { return existing }
            guard !existing.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return added }
            return existing.replacingOccurrences(
                of: #"\s+$"#, with: "", options: .regularExpression) + " " + added
        }
    #endif
    private func handleChatSpeechAvailability(_ availability: ChatSpeechAvailability) {
        #if os(iOS)
            dictationDisabledForSession = false
            chatSpeechDictationAvailable = availability.dictation
            if !availability.dictation { cancelDictation() }
        #else
            chatSpeechDictationAvailable = false
        #endif
        readAloudDisabledForSession = false
        readAloudRuntimeAvailable = availability.readAloud
        if !availability.readAloud { readAloud.stop(.disconnected) }
        syncReadAloudState()
    }

    // MARK: Read-aloud (text-to-speech)

    /// Turn reading replies aloud on or off. Turning it on reads each new final
    /// assistant reply; it does nothing unless `readAloudAvailable` is true.
    public func setReadAloud(_ enabled: Bool) {
        if enabled {
            guard readAloudAvailable else { return }
            readAloud.enable()
        } else {
            readAloud.disable()
        }
        syncReadAloudState()
        if readAloudEnabled == enabled {
            announce(enabled ? "Replies will be read aloud." : "Replies will not be read aloud.")
        }
    }

    public func toggleReadAloud() {
        setReadAloud(!readAloudEnabled)
    }

    /// Stop the reply being read and drop any waiting replies. The toggle stays on.
    public func stopReadAloud() {
        readAloud.stop(.user)
    }

    /// Minimize, background, or an incoming call: stop reading, keep the toggle.
    func suspendReadAloud() {
        readAloud.stop(.close)
    }

    private func makeReadAloudPlayer() -> ChatReadAloudPlayer? {
        #if os(iOS)
            let player = ChatReadAloudAudioPlayer()
            player.onInterrupted = { [weak self] in self?.readAloud.stop(.user) }
            return player
        #else
            return nil
        #endif
    }

    private func syncReadAloudState() {
        #if os(iOS)
            let available = readAloudRuntimeAvailable && !readAloudDisabledForSession
        #else
            let available = false
        #endif
        if readAloudAvailable != available { readAloudAvailable = available }
        if readAloudEnabled != readAloud.isEnabled { readAloudEnabled = readAloud.isEnabled }
        if readAloudSpeakingMessageId != readAloud.speakingMessageId {
            readAloudSpeakingMessageId = readAloud.speakingMessageId
        }
    }

    /// A session without read-aloud turns the toggle off; one with it keeps the toggle as it was.
    private func refreshReadAloudAvailability() {
        readAloudDisabledForSession = false
        if !readAloudRuntimeAvailable { readAloud.disable() }
        syncReadAloudState()
    }

    private func handleReadAloudError(_ code: String) {
        if code == "CHAT_SPEECH_UNAVAILABLE" {
            readAloudDisabledForSession = true
            readAloud.disable()
        }
        #if os(iOS)
            dictationNotice = dictationErrorText(code)
        #endif
        syncReadAloudState()
    }

    /// Queue a live, final assistant reply that has text. Not while dictating:
    /// the Runtime refuses read-aloud during a dictation.
    private func noteAssistantMessageFinal(_ message: Message) {
        // A voice conversation speaks its own replies.
        guard readAloudAvailable, !voiceConversation.isActive, message.role == .assistant,
            !message.content.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
        else { return }
        #if os(iOS)
            guard dictationStatus == .idle else { return }
        #endif
        readAloud.enqueue(message.id)
    }

    private func announce(_ key: String) {
        #if os(iOS)
            UIAccessibility.post(notification: .announcement, argument: strings(key))
        #endif
    }

    public func composerChanged() {
        if !composeText.isEmpty { readAloud.stop(.typing) }
        sdk?.recordActivity()
        presenceTask?.cancel()
        try? sdk?.sendUserPresence(isTyping: !composeText.isEmpty)
        presenceTask = Task { [weak self] in
            do { try await Task.sleep(nanoseconds: 2_000_000_000) } catch { return }
            try? self?.sdk?.sendUserPresence(isTyping: false)
        }
    }
    public func submitAction(
        _ actionId: String, value: String? = nil, formData: [String: String]? = nil,
        renderId: String? = nil
    ) {
        Task { [weak self] in
            do {
                try await self?.performAction(
                    actionId, value: value, formData: formData, renderId: renderId)
            } catch {
                self?.errorMessage = self?.strings(error.localizedDescription) ?? error.localizedDescription
            }
        }
    }
    public func performAction(
        _ actionId: String, value: String? = nil, formData: [String: String]? = nil,
        renderId: String? = nil,
        displayText: String? = nil
    ) async throws {
        guard let sdk else { throw AgentSDKError.notConnected }
        do {
            try await sdk.performAction(
                actionId, value: value, formData: formData, renderId: renderId, displayText: displayText)
        } catch {
            emitUiEvent(.error(code: "SEND_REJECTED", message: error.localizedDescription, recoverable: true))
            throw error
        }
        messages = sdk.getMessages()
        scrollToBottomRequest &+= 1
    }
    public func submitFeedback(
        _ messageId: String, ratingType: String, ratingValue: Int, actionRenderId: String? = nil
    ) {
        Task { [weak self] in
            do {
                try await self?.sendFeedback(
                    messageId, ratingType: ratingType, ratingValue: ratingValue,
                    actionRenderId: actionRenderId)
            } catch { self?.errorMessage = self?.strings(error.localizedDescription) ?? error.localizedDescription }
        }
    }
    public func sendMessageFeedback(_ messageId: String, rating: Int, comment: String?) async throws {
        try await sendFeedback(
            messageId, ratingType: "thumbs", ratingValue: rating, actionRenderId: nil,
            feedbackText: comment)
    }
    public func sendFeedback(
        _ messageId: String, ratingType: String, ratingValue: Int, actionRenderId: String?,
        feedbackText: String? = nil, followUpRating: Int? = nil, followUpText: String? = nil
    )
        async throws
    {
        guard let sdk else { throw AgentSDKError.notConnected }
        do {
            _ = try await sdk.submitFeedback(
                messageId: messageId, ratingType: ratingType, ratingValue: ratingValue,
                feedbackText: feedbackText, actionRenderId: actionRenderId,
                followUpRating: followUpRating, followUpText: followUpText)
        } catch {
            let feedbackError = error as? FeedbackSubmitError
            emitUiEvent(.error(
                code: feedbackError?.code ?? "FEEDBACK_REJECTED",
                message: feedbackError?.message ?? error.localizedDescription, recoverable: true))
            throw error
        }
    }
    func surveyPresentation(for message: Message) -> SurveyPresentation {
        if let existing = surveys[message.id] { return existing }
        let state = SurveyPresentation()
        surveys[message.id] = state
        if surveys.count > 500, let first = surveys.keys.first { surveys.removeValue(forKey: first) }
        return state
    }
    func submitSurvey(_ survey: AgentTransferSurvey, state: SurveyPresentation) {
        guard let score = state.score, state.status != .pending, state.status != .submitted else {
            return
        }
        state.status = .pending
        let session = sdk?.getSessionId()
        Task { [weak self, weak state] in
            guard let self, let state else { return }
            do {
                guard let sdk = self.sdk else { throw AgentSDKError.notConnected }
                _ = try await sdk.submitAgentTransferSurvey(survey, score: score, comments: state.comments)
                guard self.sdk === sdk, sdk.getSessionId() == session else { return }
                state.status = .submitted
            } catch {
                state.status = .failed
                let feedbackError = error as? FeedbackSubmitError
                self.emitUiEvent(.error(
                    code: feedbackError?.code ?? "SURVEY_REJECTED",
                    message: feedbackError?.message ?? error.localizedDescription, recoverable: true))
            }
        }
    }
    public func reconnect() {
        guard connectionTask == nil else { return }
        errorMessage = nil
        #if os(iOS)
            cancelDictation()
        #endif
        if let sdk {
            sdk.disconnect()
            connect(sdk)
        } else {
            start()
        }
    }
    public func stop() { stop(endingSession: false) }
    func stop(endingSession: Bool) {
        #if os(iOS)
            cancelDictation()
        #endif
        readAloud.dispose()
        voiceConversation.stop()
        connectionTask?.cancel()
        connectionTask = nil
        presenceTask?.cancel()
        presenceTask = nil
        resetAttachments()
        #if os(iOS)
            networkPathMonitor?.cancel()
            networkPathMonitor = nil
            finishContactCenterCallBeforeStopping()
        #endif
        if let sdk, endingSession || sdk.configuration.session.endSessionOnClose {
            sdk.endSession()
            Task {
                try? await Task.sleep(nanoseconds: 5_100_000_000)
                sdk.dispose()
            }
        } else {
            sdk?.dispose()
        }
        sdk = nil
        sdkCancellable = nil
        chatCancellable = nil
        chatSpeechCancellable = nil
        chatSpeechAvailabilityCancellable = nil
        voiceFrameCancellable = nil
        #if os(iOS)
            contactCenterCancellable = nil
        #endif
        status = .notConnected
        isTyping = false
        surveys.removeAll()
        presentation.clear()
        messages.removeAll()
        sentAttachments.removeAll()
        composeText = ""
    }
    #if os(iOS)
        private func startInternetMonitoring() {
            guard networkPathMonitor == nil else { return }
            let monitor = NWPathMonitor()
            networkPathMonitor = monitor
            monitor.pathUpdateHandler = { [weak self] path in
                let isAvailable = path.status == .satisfied
                Task { @MainActor [weak self] in
                    self?.isInternetAvailable = isAvailable
                }
            }
            monitor.start(queue: networkPathMonitorQueue)
        }
    #endif
    private func updatePolicy() {
        guard let sdk else { return }
        theme = ChatTheme(
            configuration: sdk.configuration, widgetConfig: sdk.getWidgetConfig(),
            systemDarkMode: systemDarkMode, appearance: appearance)
        updateAttachmentPolicy(sdk.getSessionScope())
    }
    func emitUiEvent(_ event: ArtemisUiEvent) {
        uiEventHandler?(event)
    }
    private func handle(_ event: SDKEvent) {
        switch event {
        case .connected(let id):
            if let previous = attachmentSessionId, previous != id {
                resetAttachments()
                surveys.removeAll()
                sentAttachments.removeAll()
                presentation.clear()
                attachmentsUnavailable = false
            }
            attachmentSessionId = id
            status = .connected
            errorMessage = nil
            refreshReadAloudAvailability()
            updatePolicy()
            emitUiEvent(.connectionChanged(status: "CONNECTED"))
            emitUiEvent(.sessionStarted(sessionId: id, scope: sdk?.getSessionScope()))
        case .sessionScopeChanged: updatePolicy()
        case .reconnecting(let attempt, let maxAttempts):
            status = .connecting
            cancelAllUploads()
            emitUiEvent(.connectionChanged(
                status: "CONNECTING", detail: "Reconnecting (\(attempt)/\(maxAttempts))"))
        case .disconnected(let reason):
            status = .notConnected
            isTyping = false
            readAloud.stop(.disconnected)
            voiceConversation.connectionLost()
            emitTypingUiEvent(false)
            cancelAllUploads()
            #if os(iOS)
                contactCenterCapabilities = nil
                contactCenterSbcDetails = nil
                contactCenterSbcRequestId = nil
                resetContactCenterCall(status: .idle)
                emitUiEvent(.contactCenterStateChanged(state: "disabled", reason: reason))
            #endif
            emitUiEvent(.connectionChanged(status: "DISCONNECTED", detail: reason))
        case .error(let error, let code):
            if code != .historyFetch { errorMessage = strings(error.localizedDescription) }
            if sdk?.isConnected() != true { status = .notConnected }
            guard code != .sendFailed else { return }
            emitUiEvent(.error(
                code: code.rawValue.uppercased(), message: error.localizedDescription, recoverable: true))
        default: break
        }
    }
    private func handle(_ event: ChatEvent) {
        messages = sdk?.getMessages() ?? messages
        switch event {
        case .messageReceived(let message):
            guard message.status != .streaming else { break }
            emitUiEvent(.message(message))
            emitUiEvent(.messageChanged(messageId: message.id, role: message.role.rawValue))
        case .historyLoaded(let messages):
            emitUiEvent(.messagesReplaced(messages))
        case .messageChunk(let id, let chunk):
            scrollToBottomRequest &+= 1
            emitUiEvent(.messageChunk(messageId: id, chunk: chunk))
        case .typingIndicator(let value):
            isTyping = value
            emitTypingUiEvent(value)
        case .activity(let text):
            activityText = text
            if text == nil {
                emitUiEvent(.statusClear)
            }
        case .statusUpdate(let text, let operation, let fillerId, let turnId):
            activityText = text
            emitUiEvent(.statusUpdate(
                text: text, operation: operation, fillerId: fillerId, turnId: turnId))
        case .idleTimeout(let timeoutMs, let behavior):
            emitUiEvent(.idleTimeout(timeoutMs: timeoutMs, behavior: behavior))
        case .thought(let content):
            emitUiEvent(.statusUpdate(text: content, operation: "thought"))
        case .agentTransferChanged(let state):
            transferStatus = state
            emitUiEvent(.agentTransferChanged(status: state.rawValue.uppercased()))
        case .agentTransferLifecycle(let lifecycle):
            emitAgentLifecycle(lifecycle)
        case .messageEnd(_, let message):
            // Final metadata can add a tall form/table after the last text chunk.
            scrollToBottomRequest &+= 1
            activityText = nil
            noteAssistantMessageFinal(message)
        case .responseCancelled(let id, let reason):
            activityText = nil
            emitUiEvent(.responseCancelled(messageId: id, reason: reason))
        case .agentPresence(let sessionId, let type, let payload, let timestamp):
            emitAgentPresence(sessionId: sessionId, type: type, payload: payload, timestamp: timestamp)
        case .initialAssistantMessageStatus(let source, let expected, let pending, let rendered, let failed):
            emitUiEvent(.initialAssistantMessageStatus(
                source: source, expected: expected, pending: pending, rendered: rendered, failed: failed))
        case .authorizationEvent(let payload):
            emitAuthorizationEvent(payload)
        case .hostSignal(let payload):
            emitHostSignal(payload)
        case .feedbackAcknowledgement(let payload):
            emitFeedbackAcknowledgement(payload, survey: false)
        case .agentTransferSurveyAcknowledgement(let payload):
            emitFeedbackAcknowledgement(payload, survey: true)
        case .sessionEnded(let reason):
            emitUiEvent(.sessionEnded(reason: reason))
        case .error(let error):
            errorMessage = strings(error.localizedDescription)
            emitUiEvent(.error(code: "RUNTIME", message: error.localizedDescription, recoverable: true))
        default: break
        }
    }

    private func emitTypingUiEvent(_ value: Bool) {
        let visibleTyping = value && activityText == nil
        guard lastUiTypingState != visibleTyping else { return }
        lastUiTypingState = visibleTyping
        emitUiEvent(.typing(isTyping: visibleTyping))
    }

    private func emitAgentLifecycle(_ lifecycle: AgentTransferLifecycleEvent) {
        let fractionalFormatter = ISO8601DateFormatter()
        fractionalFormatter.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        let date = fractionalFormatter.date(from: lifecycle.timestamp)
            ?? ISO8601DateFormatter().date(from: lifecycle.timestamp)
            ?? .distantPast
        let timestamp = Int64(date.timeIntervalSince1970 * 1000)
        switch lifecycle.kind {
        case .connected:
            emitUiEvent(.agentConnected(
                sessionId: lifecycle.sessionId, timestamp: timestamp, transferred: lifecycle.transferred,
                agentName: lifecycle.agent?.name,
                agentAvatarUrl: lifecycle.agent?.avatarURL?.absoluteString))
        case .transferred:
            emitUiEvent(.agentTransferred(
                sessionId: lifecycle.sessionId, timestamp: timestamp,
                initiatedBy: lifecycle.initiatedBy ?? "unknown"))
        case .disconnected:
            emitUiEvent(.agentDisconnected(
                sessionId: lifecycle.sessionId, timestamp: timestamp,
                reason: lifecycle.reason ?? "unknown"))
        }
    }

    private func emitAgentPresence(
        sessionId: String, type: String, payload: ArtemisUiEventPayload, timestamp: Date
    ) {
        let timestampMs = Int64(timestamp.timeIntervalSince1970 * 1000)
        switch type {
        case "agent:joined":
            emitUiEvent(.agentJoined(sessionId: sessionId, payload: payload, timestamp: timestampMs))
        case "agent:exited":
            emitUiEvent(.agentExited(sessionId: sessionId, payload: payload, timestamp: timestampMs))
        case "agent:notice":
            emitUiEvent(.agentNotice(sessionId: sessionId, payload: payload, timestamp: timestampMs))
        default: break
        }
    }

    private func emitAuthorizationEvent(_ payload: ArtemisUiEventPayload) {
        let type = payload["type"]?.value as? String ?? ""
        let sessionId = payload["sessionId"]?.value as? String
        switch type {
        case "auth_required", "auth_gate_updated":
            guard let sessionId else { return }
            let pending = (payload["pending"]?.value as? [[String: Any]] ?? [])
                .map { $0.mapValues(AnySendable.init) }
            let satisfied = (payload["satisfied"]?.value as? [[String: Any]] ?? [])
                .map { $0.mapValues(AnySendable.init) }
            emitUiEvent(.authRequired(
                sessionId: sessionId, pending: pending, satisfied: satisfied, payload: payload))
        case "auth_challenge":
            emitUiEvent(.authChallenge(payload: payload))
        case "auth_gate_satisfied":
            guard let sessionId else { return }
            emitUiEvent(.authGateSatisfied(sessionId: sessionId, payload: payload))
        case "auth_challenge_resolved":
            guard let sessionId, let toolCallId = payload["toolCallId"]?.value as? String else { return }
            emitUiEvent(.authChallengeResolved(
                sessionId: sessionId, toolCallId: toolCallId,
                outcome: payload["outcome"]?.value as? String, payload: payload))
        case "message_queued":
            emitUiEvent(.messageQueued(
                sessionId: sessionId, reason: payload["reason"]?.value as? String ?? "queued",
                payload: payload))
        default: break
        }
    }

    private func emitHostSignal(_ payload: ArtemisUiEventPayload) {
        let event = payload["event"]?.value as? [String: Any] ?? [:]
        switch payload["type"]?.value as? String {
        case "auth_token_refreshed":
            guard let profile = event["profile"] as? String,
                let reason = event["reason"] as? String,
                let issuedAt = event["issuedAt"] as? String,
                let refreshAfter = event["refreshAfter"] as? String
            else { return }
            emitUiEvent(.authTokenRefreshed(
                sessionId: payload["sessionId"]?.value as? String, profile: profile, reason: reason,
                issuedAt: issuedAt, refreshAfter: refreshAfter))
        case "auth_context_refresh_requested":
            guard let profile = event["profile"] as? String,
                let ticket = event["refreshTicket"] as? String,
                let expiresAt = event["expiresAt"] as? String
            else { return }
            emitUiEvent(.authContextRefreshRequested(
                sessionId: payload["sessionId"]?.value as? String, profile: profile,
                refreshTicket: ticket, expiresAt: expiresAt))
        default: break
        }
    }

    private func emitFeedbackAcknowledgement(_ payload: ArtemisUiEventPayload, survey: Bool) {
        let raw = payload.mapValues(\.value)
        let error = raw["error"] as? [String: Any] ?? [:]
        if survey {
            emitUiEvent(.agentTransferSurveyAck(
                artemisSessionId: raw["artemisSessionId"] as? String ?? "",
                success: raw["success"] as? Bool == true,
                feedbackId: raw["feedbackId"] as? String,
                errorCode: error["code"] as? String, errorMessage: error["message"] as? String,
                payload: payload))
        } else {
            emitUiEvent(.feedbackAck(
                messageId: raw["messageId"] as? String ?? "", success: raw["success"] as? Bool == true,
                feedbackId: raw["feedbackId"] as? String,
                actionRenderId: raw["actionRenderId"] as? String,
                errorCode: error["code"] as? String, errorMessage: error["message"] as? String,
                payload: payload))
        }
    }
}

@MainActor public final class ChatPresentationState {
    private var forms: [String: [String: String]] = [:]
    private var feedbackStates: [String: MessageFeedbackState] = [:]
    private(set) var isVideoFullscreenPresented = false
    func feedback(for id: String) -> MessageFeedbackState {
        if let state = feedbackStates[id] { return state }
        let state = MessageFeedbackState()
        if feedbackStates.count >= 500, let first = feedbackStates.keys.first {
            feedbackStates.removeValue(forKey: first)
        }
        feedbackStates[id] = state
        return state
    }
    public init() {}
    func values(for id: String) -> [String: String] { forms[id] ?? [:] }
    func save(_ values: [String: String], for id: String) {
        forms[id] = values
        if forms.count > 500, let first = forms.keys.first { forms.removeValue(forKey: first) }
    }
    func setVideoFullscreenPresented(_ presented: Bool) {
        isVideoFullscreenPresented = presented
    }
    func clear() {
        forms.removeAll()
        feedbackStates.removeAll()
        isVideoFullscreenPresented = false
    }
}

@MainActor final class SurveyPresentation: ObservableObject {
    enum Status { case ready, pending, submitted, failed }
    @Published var score: Int?
    @Published var comments = ""
    @Published var status: Status = .ready
}

extension SDKConfiguration {
    fileprivate func copyForUI(context: SDKUserContext) -> SDKConfiguration {
        SDKConfiguration(
            environment: environment, connection: connection, channel: channel,
            userContext: UserContextConfig(
                userId: context.userId, customAttributes: context.customAttributes),
            websocket: websocket, voice: voice, chat: chat, storage: storage, performance: performance,
            accessibility: accessibility, theme: theme, debug: debug, features: features,
            localization: localization,
            security: security, analytics: analytics, session: session, attachments: attachments)
    }
}
