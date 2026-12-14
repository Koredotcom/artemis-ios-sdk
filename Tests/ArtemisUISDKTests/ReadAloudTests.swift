import XCTest

@testable import ArtemisSocketSDK
@testable import ArtemisUISDK

/// Text-to-speech (read-aloud) parity with the Web SDK's `chat-speech` module.
final class ReadAloudTests: XCTestCase {
    // MARK: Host configuration

    func testTextToSpeechIsOffByDefaultAndEnabledOnlyByTheHost() {
        XCTAssertFalse(FeaturesConfig().enableTextToSpeech)
        XCTAssertFalse(FeaturesConfig.default.enableTextToSpeech)
        XCTAssertTrue(FeaturesConfig(enableTextToSpeech: true).enableTextToSpeech)

        XCTAssertFalse(SDKConfigurationParser.parse(from: ["features": [:]]).features.enableTextToSpeech)
        XCTAssertTrue(
            SDKConfigurationParser.parse(from: ["features": ["enable_text_to_speech": true]])
                .features.enableTextToSpeech)
        XCTAssertTrue(
            SDKConfigurationParser.parse(from: ["features": ["enableTextToSpeech": true]])
                .features.enableTextToSpeech)
        XCTAssertFalse(
            SDKConfigurationParser.parse(from: ["features": ["enable_text_to_speech": false]])
                .features.enableTextToSpeech)
    }

    func testMinimizeButtonIsShownByDefaultAndTheParentCanHideIt() {
        XCTAssertTrue(ChatUIOptions().showMinimizeButton)
        XCTAssertFalse(ChatUIOptions(showMinimizeButton: false).showMinimizeButton)
    }

    // MARK: Chat client gating

    @MainActor func testReadAloudAvailabilityNeedsTheHostFlagAndTheRuntimeCapability() {
        for (hostFlag, runtime, expected) in [
            (false, true, false), (true, true, true), (true, false, false), (false, false, false),
        ] {
            let (client, recorder, _) = makeClient(enableTextToSpeech: hostFlag)
            client.handleServerMessage(sessionStart(dictation: true, readAloud: runtime))
            XCTAssertEqual(client.getChatSpeechAvailability().readAloud, expected)
            XCTAssertTrue(client.getChatSpeechAvailability().dictation)
            XCTAssertEqual(recorder.availability.last?.readAloud, expected)
        }
    }

    @MainActor func testSpeakFramesAreDroppedAndRefusedWhenTheHostDidNotOptIn() {
        let (client, recorder, session) = makeClient(enableTextToSpeech: false)
        client.handleServerMessage(chunk("m1", seq: 0))
        XCTAssertTrue(recorder.events.isEmpty)
        XCTAssertThrowsError(try client.sendChatSpeechMessage(.speakRequest(messageId: "m1")))
        XCTAssertThrowsError(try client.sendChatSpeechMessage(.speakStop(messageId: nil)))
        XCTAssertTrue(session.sent.isEmpty)
        // Dictation does not depend on the text-to-speech flag.
        XCTAssertNoThrow(try client.sendChatSpeechMessage(.dictationStart(requestId: "r1")))
        XCTAssertEqual(session.sent.count, 1)
    }

    @MainActor func testSpeakFramesFlowWhenTheHostOptedIn() throws {
        let (client, recorder, session) = makeClient(enableTextToSpeech: true)
        try client.sendChatSpeechMessage(.speakRequest(messageId: "m1"))
        try client.sendChatSpeechMessage(.speakStop(messageId: "m1"))
        try client.sendChatSpeechMessage(.speakStop(messageId: nil))
        XCTAssertEqual(session.sent[0]["type"] as? String, "speak_request")
        XCTAssertEqual(session.sent[0]["messageId"] as? String, "m1")
        XCTAssertEqual(session.sent[1]["type"] as? String, "speak_stop")
        XCTAssertEqual(session.sent[1]["messageId"] as? String, "m1")
        XCTAssertNil(session.sent[2]["messageId"])

        client.handleServerMessage(chunk("m1", seq: 0))
        client.handleServerMessage(frame("speak_end", ["messageId": "m1", "reason": "completed"]))
        XCTAssertEqual(recorder.events.count, 2)
    }

    // MARK: Protocol parsing

    func testSpeakFramesAreValidatedLikeTheWebSDK() {
        guard case .speakAudioChunk(let id, let seq, let audio)? = ChatSpeechNormalizer.event(chunk("m1", seq: 3))
        else { return XCTFail("chunk not parsed") }
        XCTAssertEqual(id, "m1")
        XCTAssertEqual(seq, 3)
        XCTAssertFalse(audio.isEmpty)

        XCTAssertNil(ChatSpeechNormalizer.event(
            frame("speak_audio_chunk", ["messageId": "m1", "seq": 0, "audio": "AAAA", "format": "mp3"])))
        XCTAssertNil(ChatSpeechNormalizer.event(
            frame("speak_audio_chunk", ["messageId": "", "seq": 0, "audio": "AAAA", "format": "pcm_24000"])))
        XCTAssertNil(ChatSpeechNormalizer.event(
            frame("speak_audio_chunk", ["messageId": "m1", "seq": -1, "audio": "AAAA", "format": "pcm_24000"])))

        guard case .speakEnd(_, let reason)? = ChatSpeechNormalizer.event(
            frame("speak_end", ["messageId": "m1", "reason": "stopped"]))
        else { return XCTFail("end not parsed") }
        XCTAssertEqual(reason, "stopped")
        XCTAssertNil(ChatSpeechNormalizer.event(frame("speak_end", ["messageId": "m1", "reason": "other"])))

        guard case .speakError(let errorId, let code, _, let retry)? = ChatSpeechNormalizer.event(
            frame("speak_error", ["code": "CHAT_SPEECH_RATE_LIMITED", "message": "slow", "retryAfterMs": 1500]))
        else { return XCTFail("error not parsed") }
        XCTAssertNil(errorId)
        XCTAssertEqual(code, "CHAT_SPEECH_RATE_LIMITED")
        XCTAssertEqual(retry, 1500)
        XCTAssertNil(ChatSpeechNormalizer.event(frame("speak_error", ["code": "NOPE"])))
    }

    func testPCMDecodingDropsAnOddTrailingByte() {
        XCTAssertEqual(ChatReadAloudQueue.decodePCM(Data([1, 2, 3]).base64EncodedString())?.count, 2)
        XCTAssertNil(ChatReadAloudQueue.decodePCM(Data([1]).base64EncodedString()))
        XCTAssertNil(ChatReadAloudQueue.decodePCM("not base64!"))
    }

    // MARK: Queue

    @MainActor func testQueueIsOffUntilEnabledAndReadsOneReplyAtATime() {
        let harness = QueueHarness()
        XCTAssertFalse(harness.queue.isEnabled)
        XCTAssertFalse(harness.queue.enqueue("ignored"))
        XCTAssertTrue(harness.sent.isEmpty)

        harness.queue.enable()
        XCTAssertTrue(harness.queue.enqueue("m1"))
        XCTAssertTrue(harness.queue.enqueue("m2"))
        XCTAssertFalse(harness.queue.enqueue("m1"), "a reply is never read twice")
        XCTAssertEqual(harness.sent, ["speak_request:m1"])
        XCTAssertEqual(harness.queue.speakingMessageId, "m1")

        harness.queue.handle(.speakAudioChunk(messageId: "m1", seq: 0, audio: pcm))
        harness.queue.handle(.speakAudioChunk(messageId: "m1", seq: 0, audio: pcm))  // repeated seq
        harness.queue.handle(.speakAudioChunk(messageId: "other", seq: 1, audio: pcm))
        XCTAssertEqual(harness.player.chunks, 1)

        // The server is done, but audio is still playing: wait for it.
        harness.queue.handle(.speakEnd(messageId: "m1", reason: "completed"))
        XCTAssertEqual(harness.sent, ["speak_request:m1"])
        harness.player.finishPlaying()
        XCTAssertEqual(harness.sent, ["speak_request:m1", "speak_request:m2"])

        harness.queue.handle(.speakEnd(messageId: "m2", reason: "completed"))
        XCTAssertNil(harness.queue.speakingMessageId)
        XCTAssertGreaterThan(harness.player.releases, 0, "audio session is returned when idle")
    }

    @MainActor func testStopSendsSpeakStopAndWaitsForTheServerBeforeTheNextRequest() {
        let harness = QueueHarness(stopAckTimeout: 60)
        harness.queue.enable()
        harness.queue.enqueue("m1")
        harness.queue.enqueue("m2")
        harness.queue.handle(.speakAudioChunk(messageId: "m1", seq: 0, audio: pcm))

        XCTAssertTrue(harness.queue.stop(.user))
        XCTAssertEqual(harness.sent, ["speak_request:m1", "speak_stop:m1"])
        XCTAssertEqual(harness.queue.queuedCount, 0, "a stop drops waiting replies")
        XCTAssertFalse(harness.player.isSpeaking)
        XCTAssertTrue(harness.queue.isEnabled, "stopping does not turn the toggle off")

        harness.queue.enqueue("m3")
        XCTAssertEqual(harness.sent.last, "speak_stop:m1", "waits for the stop to be confirmed")
        harness.queue.handle(.speakEnd(messageId: "m1", reason: "stopped"))
        XCTAssertEqual(harness.sent.last, "speak_request:m3")
    }

    @MainActor func testStopAckTimeoutLetsTheNextReplyStart() async throws {
        let harness = QueueHarness(stopAckTimeout: 0.05)
        harness.queue.enable()
        harness.queue.enqueue("m1")
        harness.queue.stop(.typing)
        harness.queue.enqueue("m2")
        XCTAssertEqual(harness.sent, ["speak_request:m1", "speak_stop:m1"])
        try await Task.sleep(nanoseconds: 300_000_000)
        XCTAssertEqual(harness.sent.last, "speak_request:m2")
    }

    @MainActor func testDisconnectStopsWithoutSendingAndToggleOffDisables() {
        let harness = QueueHarness()
        harness.queue.enable()
        harness.queue.enqueue("m1")
        harness.queue.stop(.disconnected)
        XCTAssertEqual(harness.sent, ["speak_request:m1"])
        XCTAssertTrue(harness.queue.isEnabled)

        harness.queue.disable()
        XCTAssertFalse(harness.queue.isEnabled)
        XCTAssertFalse(harness.queue.enqueue("m2"))
    }

    @MainActor func testNotFoundSkipsQuietlyAndOtherErrorsReportAndDropTheQueue() {
        let harness = QueueHarness()
        harness.queue.enable()
        harness.queue.enqueue("m1")
        harness.queue.enqueue("m2")
        harness.queue.enqueue("m3")
        harness.queue.handle(
            .speakError(messageId: "m1", code: "CHAT_SPEECH_NOT_FOUND", message: "", retryAfterMs: nil))
        XCTAssertTrue(harness.errors.isEmpty)
        XCTAssertEqual(harness.sent.last, "speak_request:m2")

        harness.queue.handle(
            .speakError(messageId: "m2", code: "CHAT_SPEECH_BUSY", message: "", retryAfterMs: nil))
        XCTAssertEqual(harness.errors, ["CHAT_SPEECH_BUSY"])
        XCTAssertEqual(harness.queue.queuedCount, 0)
        XCTAssertNil(harness.queue.speakingMessageId)
        XCTAssertEqual(harness.sent.last, "speak_request:m2")
    }

    @MainActor func testAtMostTwentyRepliesWaitAndAFailedSendDropsTheQueue() {
        let harness = QueueHarness()
        harness.queue.enable()
        for index in 0...25 { harness.queue.enqueue("m\(index)") }
        XCTAssertEqual(harness.queue.queuedCount, ChatReadAloudQueue.maxQueued)

        let offline = QueueHarness()
        offline.accept = false
        offline.queue.enable()
        offline.queue.enqueue("m1")
        offline.queue.enqueue("m2")
        XCTAssertNil(offline.queue.speakingMessageId)
        XCTAssertEqual(offline.queue.queuedCount, 0)
    }

    @MainActor func testDisposeTurnsTheToggleOffAndForgetsReadReplies() {
        let harness = QueueHarness()
        harness.queue.enable()
        harness.queue.enqueue("m1")
        harness.queue.dispose()
        XCTAssertFalse(harness.queue.isEnabled)
        XCTAssertEqual(harness.sent.last, "speak_stop:m1")
        harness.queue.enable()
        XCTAssertTrue(harness.queue.enqueue("m1"), "a reopened chat starts fresh")
    }

    // MARK: Helpers

    private let pcm = Data([0, 0, 255, 127]).base64EncodedString()

    @MainActor private func makeClient(enableTextToSpeech: Bool)
        -> (ChatClient, SpeechRecorder, SpeechFixtureSession)
    {
        let session = SpeechFixtureSession()
        let config = SDKConfiguration(
            environment: "dev",
            connection: ConnectionConfig(projectId: "p", endpoint: "https://fixture.invalid", apiKey: "fixture"),
            features: FeaturesConfig(enableTextToSpeech: enableTextToSpeech))
        let client = ChatClient(sessionManager: session, config: config)
        let recorder = SpeechRecorder()
        client.delegate = recorder
        return (client, recorder, session)
    }

    private func sessionStart(dictation: Bool, readAloud: Bool) -> TransportServerMessage {
        frame(
            "session_start",
            ["sessionId": "s1", "capabilities": ["chatSpeech": ["dictation": dictation, "readAloud": readAloud]]])
    }

    private func chunk(_ messageId: String, seq: Int) -> TransportServerMessage {
        frame("speak_audio_chunk", ["messageId": messageId, "seq": seq, "audio": pcm, "format": "pcm_24000"])
    }

    private func frame(_ type: String, _ raw: [String: Any]) -> TransportServerMessage {
        var raw = raw
        raw["type"] = type
        return TransportServerMessage(type: type, raw: raw)
    }
}

@MainActor private final class QueueHarness {
    let player = FakeReadAloudPlayer()
    var sent: [String] = []
    var errors: [String] = []
    var accept = true
    private(set) var queue: ChatReadAloudQueue!

    init(stopAckTimeout: TimeInterval = 2) {
        queue = ChatReadAloudQueue(
            send: { [unowned self] frame in
                guard self.accept else { return false }
                switch frame {
                case .speakRequest(let id): self.sent.append("speak_request:\(id)")
                case .speakStop(let id): self.sent.append("speak_stop:\(id ?? "")")
                default: self.sent.append("other")
                }
                return true
            },
            makePlayer: { [unowned self] in self.player },
            onChange: {},
            onError: { [unowned self] code, _ in self.errors.append(code) },
            stopAckTimeout: stopAckTimeout)
    }
}

@MainActor private final class FakeReadAloudPlayer: ChatReadAloudPlayer {
    var onSpeakingChange: ((Bool) -> Void)?
    private(set) var isSpeaking = false
    private(set) var chunks = 0
    private(set) var releases = 0
    func enqueue(_ pcm16: Data) {
        chunks += 1
        if !isSpeaking {
            isSpeaking = true
            onSpeakingChange?(true)
        }
    }
    func interrupt() {
        guard isSpeaking else { return }
        isSpeaking = false
        onSpeakingChange?(false)
    }
    func release() { releases += 1 }
    func finishPlaying() { interrupt() }
}

@MainActor private final class SpeechRecorder: ChatClientDelegate {
    var events: [ChatSpeechEvent] = []
    var availability: [ChatSpeechAvailability] = []
    func chatClient(_ client: ChatClient, didReceive event: ChatEvent) {}
    func chatClient(_ client: ChatClient, didReceive chatSpeechEvent: ChatSpeechEvent) {
        events.append(chatSpeechEvent)
    }
    func chatClient(_ client: ChatClient, didReceive chatSpeechAvailability: ChatSpeechAvailability) {
        availability.append(chatSpeechAvailability)
    }
    func chatClient(_ client: ChatClient, didFailHistoryHydration error: Error) {}
}

@MainActor private final class SpeechFixtureSession: ChatSession {
    var sent: [[String: Any]] = []
    func isConnected() -> Bool { true }
    func getSessionId() -> String? { "s1" }
    func getProjectId() -> String { "p" }
    func getEndpoint() -> String { "https://fixture.invalid" }
    func getScope() -> SDKSessionScope? { nil }
    func getAuthToken() async throws -> String { "fixture-token" }
    func send(_ message: TransportClientMessage) throws { sent.append(message.toDictionary()) }
    func sendAsync(_ message: TransportClientMessage) async throws { try send(message) }
}
