import Foundation

@MainActor protocol ChatClientDelegate: AnyObject {
    func chatClient(_ client: ChatClient, didReceive event: ChatEvent)
    func chatClient(_ client: ChatClient, didReceive chatSpeechEvent: ChatSpeechEvent)
    func chatClient(_ client: ChatClient, didReceive chatSpeechAvailability: ChatSpeechAvailability)
    func chatClient(_ client: ChatClient, didReceive contactCenterEvent: ContactCenterEvent)
    func chatClient(_ client: ChatClient, didReceive voiceFrame: VoiceServerFrame)
    func chatClient(_ client: ChatClient, didFailHistoryHydration error: Error)
}

extension ChatClientDelegate {
    func chatClient(_ client: ChatClient, didReceive chatSpeechEvent: ChatSpeechEvent) {}
    func chatClient(_ client: ChatClient, didReceive chatSpeechAvailability: ChatSpeechAvailability) {}
    func chatClient(_ client: ChatClient, didReceive contactCenterEvent: ContactCenterEvent) {}
    func chatClient(_ client: ChatClient, didReceive voiceFrame: VoiceServerFrame) {}
}

/// Owns transcript state independently of its SwiftUI presentation.
@MainActor final class ChatClient {
    private let sessionManager: ChatSession
    private let config: SDKConfiguration
    private let httpSession: URLSession
    private var messages: [Message] = []
    private var customData: [String: Any] = [:]
    private var pendingFeedback: [String: PendingFeedback] = [:]
    private var pendingSurveys: [String: PendingFeedback] = [:]
    private var historyTask: Task<Void, Never>?
    private var historyRefreshRequested = false
    private var historyGeneration = 0
    private var currentSessionId: String?
    private var chatSpeechAvailability = ChatSpeechAvailability(dictation: false, readAloud: false)
    private var redaction = false
    private var voiceAttemptIds = false
    private var parkedRenders: [String: (String, Bool)] = [:]
    private var cancelled: [String] = []
    private var activeResponse: String?
    private var activeRequest: String?
    private var lastTerminalActivity = Date.distantPast
    private var transferStatus: AgentTransferStatus = .none
    private var transferSessionId: String?
    private var lastTransferTransition = Date.distantPast
    private var transferRevision = 0
    private var agentTransferDeliverySessionId: String?
    private var seenAgentTransferDeliveryIDs: [String] = []
    private var seenAgentTransferDeliveryIDSet = Set<String>()
    private var activityText: String?
    private var assistantIsTyping = false
    private var agentIsTyping = false
    private var agentTypingSessionId: String?
    private var pendingActionRenders = Set<String>()
    weak var delegate: ChatClientDelegate?

    init(sessionManager: ChatSession, config: SDKConfiguration, httpSession: URLSession = .shared) {
        self.sessionManager = sessionManager
        self.config = config
        self.httpSession = httpSession
    }
    var customDataSnapshot: [String: AnySendable] { customData.mapValues(AnySendable.init) }
    func updateCustomData(_ data: [String: Any]) { customData.merge(data) { _, new in new } }
    func clearCustomData() { customData.removeAll() }
    func getChatSpeechAvailability() -> ChatSpeechAvailability { chatSpeechAvailability }
    /// True when the Runtime echoes the voice attempt ID on voice frames (`capabilities.voiceAttemptIds`).
    func supportsVoiceAttemptIds() -> Bool { voiceAttemptIds }
    func getMessages() -> [Message] { messages }
    func clearPending() {}  // Never replay a potentially accepted turn after reconnect.
    func resendPending() {}

    func send(text: String, metadata: [String: Any]? = nil, attachmentIds: [String]? = nil)
        async throws -> String
    {
        guard sessionManager.isConnected() else { throw ChatClientError.notConnected }
        guard (attachmentIds?.count ?? 0) <= AttachmentConfig.maxFilesPerMessage,
            attachmentIds?.allSatisfy({ !$0.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty })
                ?? true
        else { throw AttachmentError("A message can contain at most five attachments") }
        guard
            !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
                || attachmentIds?.isEmpty == false
        else {
            throw AttachmentError("Enter a message or attach a file")
        }
        guard text.count <= 10_000 else {
            throw AttachmentError("Messages must be 10,000 characters or fewer")
        }
        let id = UUID().uuidString
        let acceptedAt = Date()
        try await sessionManager.sendAsync(
            .chatMessage(
                text: text, messageId: id, sessionId: sessionManager.getSessionId(),
                attachmentIds: attachmentIds, metadata: metadata,
                customData: customData.isEmpty ? nil : customData))
        acceptedUser(
            id: id, text: text, metadata: metadata, attachmentIds: attachmentIds, timestamp: acceptedAt)
        return id
    }

    private func acceptedUser(
        id: String, text: String, metadata: [String: Any]?, attachmentIds: [String]? = nil,
        timestamp: Date = Date()
    ) {
        var safeMetadata = redaction ? [:] : metadata ?? [:]
        if redaction { safeMetadata.removeValue(forKey: "display_label") }
        let message = Message(
            id: id, role: .user, content: redaction ? "••••" : text, timestamp: timestamp,
            metadata: safeMetadata.mapValues(AnySendable.init), attachmentIds: attachmentIds,
            pendingRender: redaction,
            status: .accepted)
        upsert(message)
        emit(.messageReceived(message))
        let completedEarly = lastTerminalActivity >= timestamp
        activeRequest = completedEarly ? nil : id
        if let early = parkedRenders.removeValue(forKey: id) {
            applyRender(id: id, text: early.0, withheld: early.1)
        }
        setTyping(!completedEarly && transferStatus != .queued && transferStatus != .connected)
    }

    func submitAction(
        actionId: String, value: String? = nil, formData: [String: String]? = nil,
        renderId: String? = nil
    ) throws {
        guard !actionId.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
            throw ChatClientError.emptyActionId
        }
        if alreadySubmitted(renderId, actionId: actionId) { return }
        try sessionManager.send(
            .actionSubmit(actionId: actionId, value: value, formData: formData, renderId: renderId))
        recordAction(actionId, value: value, renderId: renderId)
    }
    func performAction(
        actionId: String, value: String?, formData: [String: String]?, renderId: String?,
        displayText: String?
    ) async throws {
        guard !actionId.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
            throw ChatClientError.emptyActionId
        }
        if alreadySubmitted(renderId, actionId: actionId) { return }
        let pendingActionKey = renderId.map { "\($0)\u{1f}\(actionId)" }
        if let renderId {
            guard let pendingActionKey, pendingActionRenders.insert(pendingActionKey).inserted else {
                throw AttachmentError("This action is already pending")
            }
        }
        defer { if let pendingActionKey { pendingActionRenders.remove(pendingActionKey) } }
        var payload: [String: Any] = ["type": "action_submit", "actionId": actionId]
        payload["value"] = value
        payload["formData"] = formData
        payload["renderId"] = renderId
        let id = UUID().uuidString
        let acceptedAt = Date()
        if let displayText, !displayText.isEmpty {
            payload["messageId"] = id
            payload["displayText"] = String(displayText.prefix(500))
        }
        try await sessionManager.sendAsync(.raw(payload))
        recordAction(actionId, value: value, renderId: renderId)
        if let displayText, !displayText.isEmpty {
            acceptedUser(id: id, text: displayText, metadata: nil, timestamp: acceptedAt)
        }
    }
    private func alreadySubmitted(_ renderId: String?, actionId: String) -> Bool {
        guard let renderId else { return false }
        return messages.contains { message in
            let actions = message.metadata?["actions"]?.value as? [String: Any] ?? [:]
            guard (actions["renderId"] as? String ?? message.id) == renderId else { return false }
            let submitted = actions["submitted"] as? [String: Any]
            let submittedIds = actions["submittedActionIds"] as? [String] ?? []
            if submittedIds.contains(actionId) { return true }
            if let submittedActionId = submitted?["actionId"] as? String {
                return submittedActionId == actionId
            }
            return submitted != nil
        }
    }
    private func recordAction(_ action: String, value: String?, renderId: String?) {
        guard let renderId else { return }
        let selection: [String: Any] = [
            "actionId": action, "value": value ?? "", "status": "submitted",
        ]
        messages = messages.map { message in
            var metadata = message.metadata?.mapValues(\.value) ?? [:]
            var actions = metadata["actions"] as? [String: Any] ?? [:]
            guard (actions["renderId"] as? String ?? message.id) == renderId else { return message }
            var submittedIds = actions["submittedActionIds"] as? [String] ?? []
            if !submittedIds.contains(action) { submittedIds.append(action) }
            actions["submittedActionIds"] = submittedIds
            actions["submitted"] = selection
            metadata["actions"] = actions
            return message.replacing(metadata: metadata.mapValues(AnySendable.init))
        }
        emit(.historyLoaded(messages: messages))
    }

    func submitFeedback(
        messageId: String, ratingType: String, ratingValue: Int, feedbackText: String? = nil,
        actionRenderId: String? = nil, followUpRating: Int? = nil, followUpText: String? = nil,
        timeout: TimeInterval = 10
    ) async throws -> String {
        guard sessionManager.isConnected() else { throw ChatClientError.notConnected }
        guard !messageId.isEmpty else { throw ChatClientError.emptyMessageId }
        let key = messageId + "|" + (actionRenderId ?? "")
        guard pendingFeedback[key] == nil else { throw ChatClientError.feedbackAlreadyPending }
        return try await waitForAck(
            key: key, survey: false, timeout: timeout,
            frame: .feedbackSubmit(
                messageId: messageId, ratingType: ratingType, ratingValue: ratingValue,
                feedbackText: feedbackText,
                actionRenderId: actionRenderId, followUpRating: followUpRating,
                followUpText: followUpText))
    }
    func submitAgentTransferSurvey(_ survey: AgentTransferSurvey, score: Int, comments: String?)
        async throws -> String
    {
        guard config.features.enableContactCenter, sessionManager.isConnected() else {
            throw ChatClientError.notConnected
        }
        guard survey.validScore(score) else { throw AttachmentError("Invalid survey score") }
        guard pendingSurveys[survey.artemisSessionId] == nil else {
            throw ChatClientError.feedbackAlreadyPending
        }
        var payload: [String: Any] = [
            "type": "agent_transfer_survey.submit", "artemisSessionId": survey.artemisSessionId,
            "surveyType": survey.surveyType, "score": score,
        ]
        payload["smartAssistSessionId"] = survey.smartAssistSessionId
        if survey.showComment(for: score), let comments {
            payload["comments"] = String(comments.prefix(4000))
        }
        return try await waitForAck(
            key: survey.artemisSessionId, survey: true, timeout: 10, frame: .raw(payload))
    }
    private func waitForAck(
        key: String, survey: Bool, timeout: TimeInterval, frame: TransportClientMessage
    )
        async throws -> String
    {
        try await withCheckedThrowingContinuation { continuation in
            let timer = Task { [weak self] in
                do { try await Task.sleep(nanoseconds: UInt64(max(0.01, timeout) * 1_000_000_000)) } catch {
                    return
                }
                self?.finishAck(
                    key: key, survey: survey, result: .failure(ChatClientError.feedbackTimeout(timeout)))
            }
            let pending = PendingFeedback(continuation: continuation, timer: timer)
            if survey { pendingSurveys[key] = pending } else { pendingFeedback[key] = pending }
            Task { [weak self] in
                do { try await self?.sessionManager.sendAsync(frame) } catch {
                    self?.finishAck(key: key, survey: survey, result: .failure(error))
                }
            }
        }
    }
    private func finishAck(key: String, survey: Bool, result: Result<String, Error>) {
        let pending =
            survey ? pendingSurveys.removeValue(forKey: key) : pendingFeedback.removeValue(forKey: key)
        pending?.timer.cancel()
        pending?.continuation.resume(with: result)
    }
    func connectionLost() {
        historyGeneration += 1
        historyTask?.cancel()
        historyTask = nil
        historyRefreshRequested = false
        for key in Array(pendingFeedback.keys) {
            finishAck(key: key, survey: false, result: .failure(ChatClientError.notConnected))
        }
        for key in Array(pendingSurveys.keys) {
            finishAck(key: key, survey: true, result: .failure(ChatClientError.notConnected))
        }
        setTyping(false)
        setAgentTyping(false)
        chatSpeechAvailability = ChatSpeechAvailability(dictation: false, readAloud: false)
        delegate?.chatClient(self, didReceive: chatSpeechAvailability)
        activityText = nil
        emit(.activity(text: nil))
    }
    func clearMessages() {
        connectionLost()
        messages.removeAll()
        parkedRenders.removeAll()
        cancelled.removeAll()
        activeRequest = nil
        activeResponse = nil
        emit(.historyLoaded(messages: []))
    }

    func handleServerMessage(_ message: TransportServerMessage) {
        let raw = message.raw
        let id = raw["messageId"] as? String
        let isAgentTransferMedia = message.type == "agent_transfer_event"
            && (raw["event"] as? [String: Any])?["type"] as? String == "agent:media"
        if (config.features.enableContactCenter || isAgentTransferMedia),
            let event = ContactCenterEventNormalizer.normalize(message)
        {
            delegate?.chatClient(self, didReceive: event)
        }
        switch message.type {
        case "session_start":
            guard let session = raw["sessionId"] as? String, !session.isEmpty else { return }
            if let previous = currentSessionId, previous != session {
                clearMessages()
                transferStatus = .none
                transferSessionId = nil
                lastTransferTransition = .distantPast
                transferRevision = 0
                emit(.agentTransferChanged(.none))
            }
            currentSessionId = session
            let runtimeSpeech = ChatSpeechNormalizer.availability(
                (raw["capabilities"] as? [String: Any])?["chatSpeech"])
            // Read-aloud needs both the Runtime capability and the host's opt-in.
            chatSpeechAvailability = ChatSpeechAvailability(
                dictation: runtimeSpeech.dictation,
                readAloud: runtimeSpeech.readAloud && config.features.enableTextToSpeech)
            delegate?.chatClient(self, didReceive: chatSpeechAvailability)
            redaction =
                (raw["capabilities"] as? [String: Any])?["liveUserInputRedaction"] as? Bool == true
            voiceAttemptIds = (raw["capabilities"] as? [String: Any])?["voiceAttemptIds"] as? Bool == true
            activeResponse = nil
            activeRequest = nil
            if (raw["initialAssistantMessage"] as? [String: Any])?["expected"] as? Bool == true {
                setTyping(true)
            }
            let initial = raw["initialAssistantMessage"] as? [String: Any] ?? [:]
            let initialStatus = initial["status"] as? String
            emit(.initialAssistantMessageStatus(
                source: initial["source"] as? String,
                expected: initial["expected"] as? Bool == true,
                pending: initial["pending"] as? Bool ?? (initialStatus == "pending" || initial["expected"] as? Bool == true),
                rendered: initial["rendered"] as? Bool ?? (initialStatus == "rendered"),
                failed: initial["failed"] as? Bool ?? (initialStatus == "failed")))
        case "dictation_started", "dictation_partial", "dictation_final", "dictation_error":
            if let event = ChatSpeechNormalizer.event(message) {
                delegate?.chatClient(self, didReceive: event)
            }
        case _ where VoiceFrameNormalizer.serverMessageTypes.contains(message.type):
            guard config.features.enableSpeechToSpeech, let frame = VoiceFrameNormalizer.frame(message)
            else { return }
            delegate?.chatClient(self, didReceive: frame)
        case "speak_audio_chunk", "speak_end", "speak_error":
            guard config.features.enableTextToSpeech,
                let event = ChatSpeechNormalizer.event(message)
            else { return }
            delegate?.chatClient(self, didReceive: event)
        case "response_start":
            guard let id, !cancelled.contains(id) else { return }
            activeResponse = id
            if !messages.contains(where: { $0.id == id }) {
                let item = Message(id: id, role: .assistant, content: "", status: .streaming)
                upsert(item)
                emit(.messageReceived(item))
            }
            emit(.messageStart(messageId: id))
            setTyping(true)
        case "response_chunk":
            guard let id, !cancelled.contains(id),
                let chunk = MessageNormalizer.string(raw, ["chunk", "content", "text"])
            else { return }
            activeResponse = id
            let old = messages.first { $0.id == id } ?? Message(id: id, role: .assistant, content: "")
            let item = old.replacing(content: old.content + chunk, status: .streaming)
            upsert(item)
            emit(.messageReceived(item))
            setTyping(false)
            emit(.messageChunk(messageId: id, chunk: chunk))
        case "response_end":
            let responseID = id ?? UUID().uuidString
            guard !cancelled.contains(responseID) else { return }
            lastTerminalActivity = Date()
            var normalizedRaw = raw
            let old = messages.first { $0.id == responseID }
            if raw["timestamp"] == nil, let old {
                normalizedRaw["timestamp"] = old.timestamp.timeIntervalSince1970 * 1000
            }
            var item = MessageNormalizer.parse(normalizedRaw, id: responseID)
            if item.content.isEmpty, let old { item = item.replacing(content: old.content) }
            let hasPayload =
                !item.content.isEmpty || item.metadata?["richContent"] != nil
                || item.metadata?["actions"] != nil
                || !item.renderables.isEmpty || item.agentLink != nil || item.agentTransferSurvey != nil
                || item.metadata?["attachments"] != nil
            if hasPayload {
                upsert(item)
                emit(.messageEnd(messageId: responseID, message: item))
                emit(.messageReceived(item))
            } else {
                messages.removeAll { $0.id == responseID }
                emit(.historyLoaded(messages: messages))
            }
            if AgentTransfer.status(item) == .queued,
                transferStatus != .connected
            {
                setTransfer(.queued)
            }
            if activeResponse == nil || activeResponse == responseID {
                activeResponse = nil
                activeRequest = nil
                setTyping(false)
                emit(.activity(text: nil))
            }
        case "user_message_rendered":
            guard let id else { return }
            applyRender(
                id: id, text: MessageNormalizer.string(raw, ["content", "text"]) ?? "",
                withheld: raw["status"] as? String == "withheld")
        case "typing_update": setTyping(raw["isTyping"] as? Bool == true)
        case "execution_cancelled":
            let request = raw["requestMessageId"] as? String
            let reason = raw["reason"] as? String ?? "client_cancel"
            let owns =
                request != nil
                ? request == activeRequest || (activeRequest == nil && id == activeResponse)
                : id != nil ? id == activeResponse : reason != "preempted"
            if let id { cancelResponse(id) }
            if owns {
                lastTerminalActivity = Date()
                activeRequest = nil
                activeResponse = nil
                setTyping(false)
                emit(.activity(text: nil))
            }
            emit(.responseCancelled(messageId: id, reason: reason))
        case "agent_transfer_event": handleTransfer(raw)
        case "feedback.ack", "agent_transfer_survey.ack":
            let survey = message.type == "agent_transfer_survey.ack"
            if survey {
                emit(.agentTransferSurveyAcknowledgement(payload: raw.mapValues(AnySendable.init)))
            } else {
                emit(.feedbackAcknowledgement(payload: raw.mapValues(AnySendable.init)))
            }
            let key =
                survey
                ? raw["artemisSessionId"] as? String ?? ""
                : (raw["messageId"] as? String ?? "") + "|" + (raw["actionRenderId"] as? String ?? "")
            if raw["success"] as? Bool == true {
                finishAck(key: key, survey: survey, result: .success(raw["feedbackId"] as? String ?? key))
            } else {
                let error = raw["error"] as? [String: Any] ?? [:]
                finishAck(
                    key: key, survey: survey,
                    result: .failure(
                        FeedbackSubmitError(
                            code: error["code"] as? String ?? "REJECTED",
                            message: "Feedback could not be submitted. Please retry.")))
            }
        case "auth_required", "auth_gate_updated", "auth_gate_satisfied", "auth_challenge",
            "auth_challenge_resolved", "message_queued":
            emit(.authorizationEvent(payload: raw.mapValues(AnySendable.init)))
        case "auth_token_refreshed", "auth_context_refresh_requested":
            emit(.hostSignal(payload: raw.mapValues(AnySendable.init)))
        case "initial_assistant_message_status":
            let status = raw["status"] as? String
            emit(.initialAssistantMessageStatus(
                source: raw["source"] as? String,
                expected: raw["expected"] as? Bool ?? true,
                pending: raw["pending"] as? Bool ?? (status == "pending"),
                rendered: raw["rendered"] as? Bool ?? (status != "pending" && status != "failed"),
                failed: raw["failed"] as? Bool ?? (status == "failed")))
        case "session_end", "session_ended":
            emit(.sessionEnded(reason: raw["reason"] as? String))
        case "idle_timeout":
            let timeoutMs = (raw["timeoutMs"] as? NSNumber)?.int64Value ?? 0
            emit(.idleTimeout(timeoutMs: timeoutMs, behavior: raw["behavior"] as? String ?? "unknown"))
        case "trace_event":
            let event = raw["event"] as? [String: Any] ?? raw
            let type = MessageNormalizer.string(event, ["type", "eventType"]) ?? ""
            activity(
                type == "tool_thought" ? "thought" : type,
                raw: event["data"] as? [String: Any] ?? event["payload"] as? [String: Any] ?? event)
        case "status_update", "status_clear", "thought", "handoff", "tool_warnings", "session_health":
            activity(message.type, raw: raw)
        case "error":
            lastTerminalActivity = Date()
            setTyping(false)
            emit(.activity(text: nil))
            emit(
                .error(
                    error: ChatClientError.serverError(
                        MessageNormalizer.string(raw, ["message", "content"])
                            ?? "The assistant could not complete the response")))
        default: break
        }
    }

    func sendChatSpeechMessage(_ message: ChatSpeechClientMessage) throws {
        guard sessionManager.isConnected() else { throw ChatClientError.notConnected }
        if message.isReadAloud, !config.features.enableTextToSpeech {
            throw ChatClientError.textToSpeechDisabled
        }
        try sessionManager.send(.raw(message.payload))
    }

    func sendVoiceMessage(_ message: VoiceClientMessage) throws {
        guard config.features.enableSpeechToSpeech else { throw ChatClientError.speechToSpeechDisabled }
        guard sessionManager.isConnected() else { throw ChatClientError.notConnected }
        try sessionManager.send(.raw(message.payload))
    }

    private func applyRender(id: String, text: String, withheld: Bool) {
        guard let index = messages.firstIndex(where: { $0.id == id && $0.role == .user }) else {
            parkedRenders[id] = (text, withheld)
            if parkedRenders.count > 100, let first = parkedRenders.keys.first {
                parkedRenders.removeValue(forKey: first)
            }
            return
        }
        guard messages[index].pendingRender else { return }
        let item = messages[index].replacing(
            content: withheld ? "••••" : MessageNormalizer.displayText(text), pendingRender: false)
        messages[index] = item
        emit(.historyLoaded(messages: messages))
    }
    private func cancelResponse(_ id: String) {
        if !cancelled.contains(id) {
            cancelled.append(id)
            cancelled = Array(cancelled.suffix(100))
        }
        messages = messages.compactMap { message in
            guard message.id == id, message.status == .streaming else { return message }
            return message.content.isEmpty ? nil : message.replacing(status: .cancelled)
        }
        emit(.historyLoaded(messages: messages))
    }
    private func handleTransfer(_ raw: [String: Any]) {
        // Human-agent replies are part of the active transcript, as in the WebSDK.
        // Optional contact-center UI configuration must not discard delivered messages.
        guard let event = AgentTransfer.parse(raw) else { return }
        if agentTransferDeliverySessionId != event.sessionId {
            agentTransferDeliverySessionId = event.sessionId
            seenAgentTransferDeliveryIDs.removeAll(keepingCapacity: true)
            seenAgentTransferDeliveryIDSet.removeAll(keepingCapacity: true)
        }
        if let deliveryId = event.deliveryId,
            !deliveryId.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
        {
            guard seenAgentTransferDeliveryIDSet.insert(deliveryId).inserted else { return }
            seenAgentTransferDeliveryIDs.append(deliveryId)
            if seenAgentTransferDeliveryIDs.count > 200 {
                let evicted = seenAgentTransferDeliveryIDs.removeFirst()
                seenAgentTransferDeliveryIDSet.remove(evicted)
            }
        }
        // The Web SDK forwards agent media separately from transcript messages.
        if event.type == "agent:media" { return }
        // Typing can arrive before transfer state has been restored or connected.
        if event.type == "agent:typing" || event.type == "agent:typing_stop" {
            if event.type == "agent:typing" {
                activityText = nil
                emit(.activity(text: nil))
            }
            setAgentTyping(event.type == "agent:typing", sessionId: event.sessionId)
            if event.type == "agent:typing" { setTyping(false) }
            return
        }
        if ["agent:joined", "agent:exited", "agent:notice"].contains(event.type) {
            emit(.agentPresence(
                sessionId: event.sessionId, eventType: event.type,
                payload: event.data.mapValues(AnySendable.init), timestamp: event.timestamp))
        }
        for item in event.messages {
            guard
                !item.content.isEmpty || item.agentLink != nil || item.agentTransferSurvey != nil
                    || item.metadata?["attachments"] != nil
            else { continue }
            let identity = AgentTransfer.identity(item)
            let replayIdentity = AgentTransfer.replayIdentity(item)
            if let old = messages.first(where: { existing in
                existing.id == item.id
                    || (identity != nil && AgentTransfer.identity(existing) == identity)
                    || (replayIdentity != nil && AgentTransfer.replayIdentity(existing) == replayIdentity)
            }) {
                upsert(old.replacing(content: item.content, metadata: item.metadata))
            } else {
                upsert(item)
                emit(.messageReceived(item))
            }
        }
        var next: AgentTransferStatus?
        switch event.type {
        case "agent:queued": next = .queued
        case "agent:waiting_message":
            if transferStatus != .connected || transferSessionId != event.sessionId { next = .queued }
        case "agent:connected": next = .connected
        case "agent:message", "agent:form", "agent.attachment":
            if transferStatus != .disconnected { next = .connected }
        case "agent:disconnected": next = .disconnected
        default: break
        }
        if let next, event.timestamp >= lastTransferTransition {
            lastTransferTransition = event.timestamp
            transferRevision += 1
            transferSessionId = event.sessionId
            if let activeResponse { cancelResponse(activeResponse) }
            activeResponse = nil
            activeRequest = nil
            setTransfer(next)
            setTyping(false)
            if next != .connected || (agentTypingSessionId != nil && agentTypingSessionId != event.sessionId) {
                setAgentTyping(false)
            }
            emit(.activity(text: nil))
        }
        if ["agent:message", "agent:form", "agent.attachment"].contains(event.type),
            agentTypingSessionId == event.sessionId
        {
            setAgentTyping(false)
        }
        if ["agent:connected", "agent:transferred", "agent:disconnected"].contains(event.type),
            let currentSessionId,
            let lifecycle = AgentTransfer.lifecycleEvent(event, lifecycleSessionId: currentSessionId)
        {
            emit(.agentTransferLifecycle(lifecycle))
        }
        emit(.historyLoaded(messages: messages))
    }
    private func setTransfer(_ value: AgentTransferStatus) {
        transferStatus = value
        emit(.agentTransferChanged(value))
    }
    private func activity(_ type: String, raw: [String: Any]) {
        if type == "status_clear" {
            activityText = nil
            emit(.activity(text: nil))
            setTyping(false)
            return
        }
        // A delayed assistant status must not replace the human-agent typing bubble.
        if type == "status_update", agentIsTyping { return }
        guard config.features.enableActivityUpdates, let scope = sessionManager.getScope(),
            scope.showActivityUpdates
        else { return }
        let policy = scope.activityVisibilityPolicy.mapValues(\.value)
        guard policy["enabled"] as? Bool != false else { return }
        let category =
            type == "thought" ? "thoughtSummaries" : type == "status_update" ? "fillers" : "systemNotices"
        guard policy[category] as? Bool ?? (category != "thoughtSummaries") else { return }
        if type == "thought", !config.chat.enableThoughts { return }
        let value: String?
        switch type {
        case "thought":
            value =
                MessageNormalizer.string(raw, ["thought", "content"])
                ?? (policy["includeReasonFallback"] as? Bool == true
                    ? MessageNormalizer.string(raw, ["reasoning"]) : nil)
        case "status_update": value = MessageNormalizer.string(raw, ["text", "content"])
        case "handoff":
            value =
                policy["exposeAgentNames"] as? Bool == true
                ? "Transferring to \(MessageNormalizer.string(raw, ["toAgent", "to"]) ?? "another assistant")"
                : "Transferring to another assistant"
        case "tool_warnings": value = "Some tools could not complete their work"
        case "session_health": value = "The conversation needs attention"
        default: return
        }
        guard let value, !value.isEmpty else { return }
        let text = String(value.prefix(min(2000, max(1, policy["maxTextChars"] as? Int ?? 240))))
        if type == "status_update" {
            activityText = text
            emit(.activity(text: text))
            emit(.statusUpdate(
                text: text,
                operation: MessageNormalizer.string(raw, ["operation"]) ?? "general",
                fillerId: MessageNormalizer.string(raw, ["fillerId"]),
                turnId: MessageNormalizer.string(raw, ["turnId"])))
            setTyping(true)
        } else {
            var metadata: [String: AnySendable] = [:]
            if type == "thought", policy["exposeToolNames"] as? Bool == true,
                let name = MessageNormalizer.string(raw, ["toolName"])
            {
                metadata["toolName"] = AnySendable(name)
            }
            if type == "thought", policy["exposeAgentNames"] as? Bool == true,
                let name = MessageNormalizer.string(raw, ["agentName", "agent"])
            {
                metadata["agentName"] = AnySendable(name)
            }
            let message = Message(
                id: raw["messageId"] as? String ?? UUID().uuidString,
                role: type == "thought" ? .thought : .system,
                content: text, metadata: metadata.isEmpty ? nil : metadata)
            upsert(message)
            emit(.messageReceived(message))
        }
    }
    private func setTyping(_ value: Bool) {
        assistantIsTyping = value
        emitTyping()
    }
    private func setAgentTyping(_ value: Bool, sessionId: String? = nil) {
        agentIsTyping = value
        agentTypingSessionId = value ? sessionId : nil
        emitTyping()
    }
    private func emitTyping() {
        if config.chat.enableTypingIndicator {
            emit(.typingIndicator(isTyping: assistantIsTyping || agentIsTyping))
        }
    }
    private func upsert(_ item: Message) {
        if let i = messages.firstIndex(where: { $0.id == item.id }) {
            messages[i] = item
        } else if item.role == .user,
            let index = messages.firstIndex(where: { $0.timestamp > item.timestamp })
        {
            messages.insert(item, at: index)
        } else {
            messages.append(item)
        }
        messages = Array(messages.suffix(max(1, config.chat.maxMessagesLocal)))
    }
    private func emit(_ event: ChatEvent) { delegate?.chatClient(self, didReceive: event) }

    func hydratePersistedHistory() {
        guard config.features.enableHistory, let id = sessionManager.getSessionId() else { return }
        guard historyTask == nil else {
            historyRefreshRequested = true
            return
        }
        let epoch = historyGeneration
        let transferAtRequest = transferRevision
        historyTask = Task { [weak self] in
            guard let self else { return }
            defer {
                if epoch == self.historyGeneration {
                    self.historyTask = nil
                    if self.historyRefreshRequested {
                        self.historyRefreshRequested = false
                        self.hydratePersistedHistory()
                    }
                }
            }
            do {
                let fetched = try await self.fetchHistory(sessionId: id)
                guard !Task.isCancelled, epoch == self.historyGeneration,
                    id == self.sessionManager.getSessionId()
                else { return }
                self.mergeHistory(fetched, transferAtRequest: transferAtRequest)
            } catch {
                if !Task.isCancelled { self.delegate?.chatClient(self, didFailHistoryHydration: error) }
            }
        }
    }
    private func fetchHistory(sessionId: String) async throws -> [Message] {
        let token = try await sessionManager.getAuthToken()
        var result: [Message] = []
        var cursor: String?
        for _ in 0..<max(1, config.chat.maxHistoryPages) {
            var url = URLComponents(string: sessionManager.getEndpoint())!
            url.path += "/api/projects/\(sessionManager.getProjectId())/sessions/\(sessionId)/messages"
            url.queryItems = [
                URLQueryItem(name: "direction", value: "asc"),
                URLQueryItem(name: "limit", value: String(max(1, config.chat.historyPageSize))),
            ]
            if let cursor { url.queryItems?.append(URLQueryItem(name: "cursor", value: cursor)) }
            var request = URLRequest(url: url.url!)
            request.timeoutInterval = 20
            request.setValue(token, forHTTPHeaderField: "X-SDK-Token")
            let (data, response) = try await httpSession.data(for: request)
            guard let http = response as? HTTPURLResponse, (200...299).contains(http.statusCode) else {
                throw ChatClientError.historyRequestFailed(
                    status: (response as? HTTPURLResponse)?.statusCode ?? 0)
            }
            let body = try JSONSerialization.jsonObject(with: data) as? [String: Any] ?? [:]
            let records = body["messages"] as? [[String: Any]] ?? []
            let richContentOrders = RichContentKeyOrderScanner.orders(in: data)
            result += records.compactMap { raw in
                guard let id = raw["id"] as? String, let roleString = raw["role"] as? String,
                    let role = MessageRole(rawValue: roleString)
                else { return nil }
                var orderedRaw = raw
                if let richContentOrder = richContentOrders[id] {
                    orderedRaw["_sdkRichContentOrder"] = richContentOrder
                }
                return MessageNormalizer.parse(orderedRaw, role: role, id: id)
            }
            guard body["hasMore"] as? Bool == true, let next = body["nextCursor"] as? String,
                !next.isEmpty,
                next != cursor
            else { break }
            cursor = next
        }
        return result
    }
    func mergeHistory(_ incoming: [Message], transferAtRequest: Int? = nil) {
        var unique = Set<String>()
        var uniqueTransferIdentities = Set<String>()
        var uniqueTransferReplayIdentities = Set<String>()
        let expanded = incoming.flatMap { message -> [Message] in
            guard config.features.enableContactCenter,
                let raw = message.metadata?["restoredAgentTransferSurvey"]?.value as? [String: Any],
                let survey = AgentTransferSurvey.parse(raw, wire: true)
            else { return [message] }
            return [
                message,
                Message(
                    id: "agent-transfer-survey-\(survey.artemisSessionId)", role: .assistant,
                    content: survey.prompt, timestamp: message.timestamp,
                    metadata: ["agentTransferSurvey": AnySendable(raw)]),
            ]
        }
        let history = expanded.filter { message in
            guard unique.insert(message.id).inserted else { return false }
            if let identity = AgentTransfer.identity(message),
                !uniqueTransferIdentities.insert(identity).inserted
            { return false }
            if let replayIdentity = AgentTransfer.replayIdentity(message),
                !uniqueTransferReplayIdentities.insert(replayIdentity).inserted
            { return false }
            return true
        }
        let ids = Set(history.map(\.id))
        let identities = Set(history.compactMap(AgentTransfer.identity))
        let replayIdentities = Set(history.compactMap(AgentTransfer.replayIdentity))
        let localIDs = Set(messages.map(\.id))
        var pool: [String: Int] = [:]
        for item in history where !localIDs.contains(item.id) {
            pool[fingerprint(item), default: 0] += 1
        }
        let locals = messages.filter { item in
            if ids.contains(item.id)
                || AgentTransfer.identity(item).map({ identities.contains($0) }) == true
                || AgentTransfer.replayIdentity(item).map({ replayIdentities.contains($0) }) == true
            {
                return false
            }
            if item.status == .streaming || item.pendingRender { return true }
            let key = fingerprint(item)
            let count = pool[key] ?? 0
            if count > 0 {
                pool[key] = count - 1
                return false
            }
            return true
        }
        if !history.isEmpty && history.allSatisfy({ $0.sequence != nil }) {
            let orderedHistory = history.enumerated().sorted { lhs, rhs in
                if lhs.element.sequence == rhs.element.sequence { return lhs.offset < rhs.offset }
                return lhs.element.sequence! < rhs.element.sequence!
            }.map { $0.element }
            var merged = orderedHistory
            for local in locals {
                let insertionIndex = merged.firstIndex { $0.timestamp > local.timestamp } ?? merged.endIndex
                merged.insert(local, at: insertionIndex)
            }
            messages = merged
        } else {
            let combined = history + locals
            messages = combined.enumerated().sorted { lhs, rhs in
                if lhs.element.timestamp == rhs.element.timestamp { return lhs.offset < rhs.offset }
                return lhs.element.timestamp < rhs.element.timestamp
            }.map { $0.element }
        }
        let selections = messages.compactMap {
            ($0.metadata?["custom"]?.value as? [String: Any])?["actionSubmit"] as? [String: Any]
        }
        for selection in selections {
            if let render = selection["renderId"] as? String,
                let action = selection["actionId"] as? String
            {
                recordAction(action, value: selection["value"] as? String, renderId: render)
            }
        }
        messages = Array(messages.suffix(max(1, config.chat.maxMessagesLocal)))
        if transferAtRequest == nil || transferAtRequest == transferRevision,
            let latest = messages.last(where: { AgentTransfer.status($0) != nil }),
            latest.timestamp >= lastTransferTransition
        {
            lastTransferTransition = latest.timestamp
            transferSessionId = latest.metadata?["agentTransferSessionId"]?.value as? String
            setTransfer(AgentTransfer.status(latest)!)
        }
        emit(.historyLoaded(messages: messages))
    }
    private func fingerprint(_ message: Message) -> String {
        let raw = message.metadata?.mapValues(\.value) ?? [:]
        return MessageNormalizer.jsonString([
            "role": message.role.rawValue, "text": message.content,
            "richContent": raw["richContent"] ?? NSNull(),
            "actions": raw["actions"] ?? NSNull(), "attachments": raw["attachments"] ?? NSNull(),
        ])
    }
}

private struct PendingFeedback {
    let continuation: CheckedContinuation<String, Error>
    let timer: Task<Void, Never>
}

enum ChatClientError: Error, LocalizedError {
    case notConnected, emptyActionId, emptyMessageId, feedbackAlreadyPending, textToSpeechDisabled
    case speechToSpeechDisabled
    case feedbackTimeout(TimeInterval)
    case serverError(String)
    case historyRequestFailed(status: Int)
    var errorDescription: String? {
        switch self {
        case .notConnected: return "Not connected to the platform"
        case .emptyActionId: return "actionId must not be empty"
        case .emptyMessageId: return "messageId must not be empty"
        case .feedbackAlreadyPending: return "Feedback is already pending"
        case .textToSpeechDisabled: return "Text-to-speech is not enabled in SDK configuration"
        case .speechToSpeechDisabled: return "Speech-to-speech voice is not enabled in SDK configuration"
        case .feedbackTimeout: return "The server did not respond. Please retry."
        case .serverError(let text): return text
        case .historyRequestFailed(let status): return "History request failed (\(status))"
        }
    }
}
