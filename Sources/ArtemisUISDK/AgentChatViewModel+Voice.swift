import Foundation

#if canImport(ArtemisSocketSDK)
    import ArtemisSocketSDK
#endif

/// Which panel the chat shows.
public enum ChatInteractionMode: String, Sendable, Equatable {
    case chat
    case voice
}

// Realtime speech-to-speech voice conversation, as the Web SDK widget's voice mode.
extension AgentChatViewModel {
    /// The Chat/Voice toggle is shown in `.unified` mode when voice is available.
    public var showsInteractionModeToggle: Bool {
        widgetMode == .unified && voiceConversationAvailable
    }

    /// Applies `ChatUIOptions.mode`. Voice-only opens in voice; chat-only ends any voice conversation.
    func configureWidgetMode(_ mode: ChatWidgetMode) {
        let changed = widgetMode != mode
        widgetMode = mode
        guard voiceConversationAvailable else {
            interactionMode = .chat
            return
        }
        switch mode {
        case .chat: setInteractionMode(.chat)
        case .voice: setInteractionMode(.voice)
        case .unified: if changed { setInteractionMode(.chat) }
        }
    }

    /// Switches between the chat and the voice panel. Leaving voice ends the conversation;
    /// leaving chat stops dictation and reading aloud, as the Web SDK does.
    public func setInteractionMode(_ mode: ChatInteractionMode) {
        guard mode != interactionMode else { return }
        if mode == .voice {
            guard voiceConversationAvailable else { return }
            #if os(iOS)
                cancelDictation()
            #endif
            suspendReadAloud()
        } else {
            stopVoiceConversation()
        }
        interactionMode = mode
    }

    /// Starts a voice conversation when idle; otherwise ends it (including after an error).
    public func toggleVoiceConversation() {
        guard voiceConversationAvailable, let client = voiceClient else { return }
        if client.state == .idle {
            #if os(iOS)
                cancelDictation()
            #endif
            suspendReadAloud()
            Task { [weak client] in
                // Failures are shown through the voice state and error.
                try? await client?.start()
            }
        } else {
            client.stop()
        }
    }

    public func toggleVoiceMute() {
        guard let client = voiceClient else { return }
        voiceMuted = client.toggleMute()
    }

    /// Ends the voice conversation, if any.
    public func stopVoiceConversation() {
        guard let client = voiceClient, client.state != .idle else { return }
        client.stop()
    }

    var isVoiceConversationActive: Bool { voiceClient?.isActive == true }

    func refreshVoiceConversationAvailability(_ sdk: AgentSDK) {
        #if os(iOS)
            voiceConversationAvailable = sdk.configuration.features.enableSpeechToSpeech
        #else
            voiceConversationAvailable = false
        #endif
        configureWidgetMode(widgetMode)
    }

    /// Creates the voice client for a new SDK with `AgentSDK.createVoiceClient(_:)`.
    func attachVoiceClient(to sdk: AgentSDK) {
        detachVoiceClient()
        #if os(iOS)
            guard sdk.configuration.features.enableSpeechToSpeech else { return }
            let audio = VoiceConversationAudioEngine()
            let client = sdk.createVoiceClient(audio)
            // A phone call or an unusable audio route ends the conversation.
            audio.onSystemInterruption = { [weak self] in self?.stopVoiceConversation() }
            voiceClient = client
            voiceEventCancellable = client.events.sink { [weak self, weak client] event in
                guard let self, let client else { return }
                self.handleVoiceEvent(event, from: client)
            }
        #endif
    }

    /// Ends any conversation (sending `voice_stop`) and releases the voice client.
    func detachVoiceClient() {
        voiceClient?.dispose()
        voiceClient = nil
        voiceEventCancellable = nil
        voiceState = .idle
        voiceTranscript = ""
        voiceError = nil
    }

    private func handleVoiceEvent(_ event: VoiceEvent, from client: VoiceClient) {
        switch event {
        case .stateChanged(let state, _):
            voiceState = state
            if state == .idle || state == .connecting { voiceError = nil }
            voiceTranscript = client.info.currentTranscript
        case .transcription, .transcriptionFinal:
            voiceTranscript = client.info.currentTranscript
        case .error(let error):
            // A mid-call error is kept for the status line; the call carries on, as in the Web SDK.
            voiceError = error
        default:
            break
        }
        if voiceMuted != client.isMuted { voiceMuted = client.isMuted }
    }
}
