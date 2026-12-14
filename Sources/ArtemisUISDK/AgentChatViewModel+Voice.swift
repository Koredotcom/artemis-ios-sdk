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
        guard voiceConversationAvailable else { return }
        if voiceConversation.state == .idle {
            #if os(iOS)
                cancelDictation()
            #endif
            suspendReadAloud()
            Task { [weak self] in
                // Failures are shown through the voice state and error.
                try? await self?.voiceConversation.start()
            }
        } else {
            voiceConversation.stop()
        }
    }

    public func toggleVoiceMute() {
        voiceConversation.toggleMute()
    }

    /// Ends the voice conversation, if any.
    public func stopVoiceConversation() {
        guard voiceConversation.state != .idle else { return }
        voiceConversation.stop()
    }

    func refreshVoiceConversationAvailability(_ sdk: AgentSDK) {
        #if os(iOS)
            voiceConversationAvailable = sdk.configuration.features.enableSpeechToSpeech
        #else
            voiceConversationAvailable = false
        #endif
        configureWidgetMode(widgetMode)
    }

    func makeVoiceConversation() -> VoiceConversationClient {
        let client = VoiceConversationClient(
            send: { [weak self] message in
                guard let sdk = self?.sdk else { throw AgentSDKError.notConnected }
                try sdk.sendVoiceMessage(message)
            },
            sessionId: { [weak self] in self?.sdk?.getSessionId() },
            isConnected: { [weak self] in self?.sdk?.isConnected() == true },
            supportsAttemptIds: { [weak self] in self?.sdk?.supportsVoiceAttemptIds() == true },
            requestPermission: {
                #if os(iOS)
                    return await VoiceConversationAudioEngine.requestMicrophonePermission()
                #else
                    return false
                #endif
            },
            makeAudio: {
                #if os(iOS)
                    return VoiceConversationAudioEngine()
                #else
                    return nil
                #endif
            })
        client.onChange = { [weak self, weak client] in
            guard let self, let client else { return }
            self.syncVoiceConversation(client)
        }
        return client
    }

    private func syncVoiceConversation(_ client: VoiceConversationClient) {
        if voiceState != client.state { voiceState = client.state }
        if voiceTranscript != client.currentTranscript { voiceTranscript = client.currentTranscript }
        if voiceMuted != client.isMuted { voiceMuted = client.isMuted }
        if voiceError != client.lastError { voiceError = client.lastError }
    }
}
