import XCTest

@testable import ArtemisSocketSDK
@testable import ArtemisUISDK

/// Realtime speech-to-speech voice parity with the Web SDK's `VoiceClient`.
final class SpeechToSpeechTests: XCTestCase {
    // MARK: Host configuration

    func testSpeechToSpeechIsOffByDefaultAndEnabledOnlyByTheHost() {
        XCTAssertFalse(FeaturesConfig().enableSpeechToSpeech)
        XCTAssertFalse(FeaturesConfig.default.enableSpeechToSpeech)
        XCTAssertTrue(FeaturesConfig(enableSpeechToSpeech: true).enableSpeechToSpeech)
        // The older `enableVoice` flag does not turn voice conversations on.
        XCTAssertTrue(FeaturesConfig().enableVoice)

        XCTAssertFalse(SDKConfigurationParser.parse(from: ["features": [:]]).features.enableSpeechToSpeech)
        XCTAssertFalse(
            SDKConfigurationParser.parse(from: ["features": ["enable_voice": true]]).features.enableSpeechToSpeech)
        XCTAssertTrue(
            SDKConfigurationParser.parse(from: ["features": ["enable_speech_to_speech": true]])
                .features.enableSpeechToSpeech)
        XCTAssertTrue(
            SDKConfigurationParser.parse(from: ["features": ["enableSpeechToSpeech": true]])
                .features.enableSpeechToSpeech)
        XCTAssertEqual(ChatUIOptions().mode, .unified)
        XCTAssertEqual(ChatUIOptions(mode: .voice).mode, .voice)
    }

    // MARK: Chat client gating

    @MainActor func testVoiceFramesAreDroppedAndRefusedWhenTheHostDidNotOptIn() {
        let (client, recorder, session) = makeClient(enabled: false)
        client.handleServerMessage(frame("voice_started", ["sessionId": "s1", "voiceMode": "realtime"]))
        XCTAssertTrue(recorder.frames.isEmpty)
        XCTAssertThrowsError(try client.sendVoiceMessage(.start(sessionId: "s1", attemptId: "a1")))
        XCTAssertTrue(session.sent.isEmpty)
    }

    @MainActor func testVoiceFramesFlowWhenTheHostOptedIn() throws {
        let (client, recorder, session) = makeClient(enabled: true)
        XCTAssertFalse(client.supportsVoiceAttemptIds())
        client.handleServerMessage(frame("session_start", ["sessionId": "s1", "capabilities": ["voiceAttemptIds": true]]))
        XCTAssertTrue(client.supportsVoiceAttemptIds())

        try client.sendVoiceMessage(.start(sessionId: "s1", attemptId: "a1"))
        try client.sendVoiceMessage(.audio(sessionId: "s1", audio: "AAA=", attemptId: "a1"))
        try client.sendVoiceMessage(.stop(sessionId: "s1", attemptId: nil))
        XCTAssertEqual(session.sent[0]["type"] as? String, "voice_start")
        XCTAssertEqual(session.sent[0]["voiceAttemptId"] as? String, "a1")
        XCTAssertEqual(session.sent[1]["type"] as? String, "voice_audio")
        XCTAssertEqual(session.sent[1]["audio"] as? String, "AAA=")
        XCTAssertEqual(session.sent[2]["type"] as? String, "voice_stop")
        XCTAssertNil(session.sent[2]["voiceAttemptId"])

        client.handleServerMessage(
            frame("voice_started", ["sessionId": "s1", "voiceMode": "realtime", "voiceAttemptId": "a1"]))
        XCTAssertEqual(
            recorder.frames.last,
            VoiceServerFrame(
                event: .started(mode: .realtime, capabilities: nil), sessionId: "s1", voiceAttemptId: "a1"))
    }

    // MARK: Protocol parsing

    func testVoiceFramesAreNormalized() {
        let started = VoiceFrameNormalizer.frame(frame("voice_started", [
            "sessionId": "s1", "voiceMode": "realtime", "voiceAttemptId": "a1",
            "capabilities": ["localBargeIn": true, "remoteTypedInterrupt": true, "returnToParent": true],
        ]))
        XCTAssertEqual(
            started?.event,
            .started(
                mode: .realtime,
                capabilities: VoiceSessionCapabilities(
                    localBargeIn: true, remoteTypedInterrupt: true, dtmf: false, returnToParent: true,
                    activeAgentSync: false)))
        XCTAssertEqual(
            VoiceFrameNormalizer.frame(frame("voice_started", [:]))?.event,
            .started(mode: .pipeline, capabilities: nil))
        XCTAssertEqual(
            VoiceFrameNormalizer.frame(frame("voice_realtime_audio", ["audio": pcm]))?.event,
            .realtimeAudio(Data([0, 0, 255, 127])))
        XCTAssertNil(VoiceFrameNormalizer.frame(frame("voice_realtime_audio", ["audio": ""])))
        XCTAssertNil(VoiceFrameNormalizer.frame(frame("voice_realtime_audio", ["audio": "not base64!"])))
        XCTAssertEqual(
            VoiceFrameNormalizer.frame(
                frame("voice_realtime_transcript", ["text": "hi", "role": "user", "isFinal": true]))?.event,
            .realtimeTranscript(text: "hi", role: .user, isFinal: true))
        XCTAssertNil(VoiceFrameNormalizer.frame(frame("voice_realtime_transcript", ["text": "hi", "role": "tool"])))
        XCTAssertEqual(VoiceFrameNormalizer.frame(frame("voice_error", [:]))?.event, .error(message: "Voice error"))
        XCTAssertEqual(
            VoiceFrameNormalizer.frame(frame("voice_error", ["error": "No key"]))?.event, .error(message: "No key"))
        XCTAssertEqual(VoiceFrameNormalizer.frame(frame("voice_barge_in_ack", [:]))?.event, .bargeInAck)
    }

    // MARK: Conversation

    @MainActor func testRealtimeConversationStartsStreamsAndStops() async throws {
        let harness = VoiceHarness()
        let start = Task { try await harness.client.start() }
        try await harness.waitForSent("voice_start")
        XCTAssertEqual(harness.client.state, .connecting)
        let attemptId = try XCTUnwrap(harness.sent[0]["voiceAttemptId"] as? String)
        XCTAssertTrue(attemptId.hasPrefix("voice-"))

        // Audio is not created or sent before the Runtime acknowledges the start.
        XCTAssertNil(harness.audio)
        harness.receive(.started(mode: .realtime, capabilities: nil), attemptId: attemptId)
        try await start.value
        XCTAssertEqual(harness.client.state, .ready)
        XCTAssertEqual(harness.client.mode, .realtime)
        let audio = try XCTUnwrap(harness.audio)
        XCTAssertTrue(audio.started)

        audio.capture("frame-1")
        XCTAssertEqual(harness.sent.last?["type"] as? String, "voice_audio")
        XCTAssertEqual(harness.sent.last?["audio"] as? String, "frame-1")
        XCTAssertEqual(harness.sent.last?["voiceAttemptId"] as? String, attemptId)

        harness.client.setMuted(true)
        let sentBeforeMute = harness.sent.count
        audio.capture("frame-2")
        XCTAssertEqual(harness.sent.count, sentBeforeMute, "a muted microphone sends nothing")
        harness.client.setMuted(false)

        harness.receive(.realtimeAudio(Data([1, 0])), attemptId: attemptId)
        XCTAssertEqual(audio.enqueued, [Data([1, 0])])
        audio.onSpeakingChange?(true)
        XCTAssertEqual(harness.client.state, .speaking)
        audio.onSpeakingChange?(false)
        XCTAssertEqual(harness.client.state, .ready)

        harness.receive(.realtimeTranscript(text: "Book a table", role: .user, isFinal: false), attemptId: attemptId)
        XCTAssertEqual(harness.client.currentTranscript, "Book a table")
        harness.receive(.realtimeTranscript(text: "Sure", role: .assistant, isFinal: true), attemptId: attemptId)
        XCTAssertEqual(harness.client.currentTranscript, "Book a table")

        harness.client.stop()
        XCTAssertEqual(harness.client.state, .idle)
        XCTAssertEqual(harness.client.currentTranscript, "")
        XCTAssertTrue(audio.stopped)
        XCTAssertEqual(harness.sent.last?["type"] as? String, "voice_stop")
        XCTAssertEqual(harness.sent.last?["voiceAttemptId"] as? String, attemptId)

        let sentAfterStop = harness.sent.count
        audio.capture("late")
        XCTAssertEqual(harness.sent.count, sentAfterStop)
    }

    @MainActor func testFramesForAnotherAttemptOrSessionAreIgnored() async throws {
        let harness = VoiceHarness()
        let attemptId = try await harness.startRealtime()
        harness.receive(.realtimeAudio(Data([1, 0])), attemptId: "voice-old")
        harness.receive(.realtimeAudio(Data([2, 0])), attemptId: nil)
        harness.client.handle(
            VoiceServerFrame(event: .realtimeAudio(Data([3, 0])), sessionId: "other", voiceAttemptId: attemptId))
        XCTAssertEqual(harness.audio?.enqueued, [])
    }

    @MainActor func testBargeInAcknowledgementDropsQueuedReplyAudio() async throws {
        let harness = VoiceHarness()
        let attemptId = try await harness.startRealtime()
        harness.receive(.realtimeAudio(Data([1, 0])), attemptId: attemptId)
        harness.audio?.onSpeakingChange?(true)
        harness.receive(.bargeInAck, attemptId: attemptId)
        XCTAssertEqual(harness.audio?.interrupts, 1)
        XCTAssertEqual(harness.client.state, .ready)
    }

    @MainActor func testMidCallErrorIsReportedWithoutEndingTheCall() async throws {
        let harness = VoiceHarness()
        let attemptId = try await harness.startRealtime()
        harness.receive(.error(message: "Realtime voice error: provider"), attemptId: attemptId)
        XCTAssertEqual(harness.client.lastError, .server("Realtime voice error: provider"))
        XCTAssertEqual(harness.client.state, .ready)
    }

    @MainActor func testLostConnectionEndsTheCallWithoutVoiceStop() async throws {
        let harness = VoiceHarness()
        _ = try await harness.startRealtime()
        let sent = harness.sent.count
        harness.connected = false
        harness.client.connectionLost()
        XCTAssertEqual(harness.client.state, .idle)
        XCTAssertTrue(harness.audio?.stopped == true)
        XCTAssertEqual(harness.sent.count, sent)
    }

    @MainActor func testRuntimeRejectionFailsTheStart() async throws {
        let harness = VoiceHarness()
        let start = Task { try await harness.client.start() }
        try await harness.waitForSent("voice_start")
        let attemptId = harness.sent[0]["voiceAttemptId"] as? String
        harness.receive(.error(message: "Voice not enabled for this key"), attemptId: attemptId)
        do {
            try await start.value
            XCTFail("start should fail")
        } catch {
            XCTAssertEqual(error as? VoiceConversationError, .server("Voice not enabled for this key"))
        }
        XCTAssertEqual(harness.client.state, .error)
        XCTAssertNil(harness.audio)
        // A correlated attempt is always released, as in the Web SDK.
        XCTAssertEqual(harness.sent.last?["type"] as? String, "voice_stop")

        harness.client.stop()
        XCTAssertEqual(harness.client.state, .idle)
        XCTAssertNil(harness.client.lastError)
    }

    @MainActor func testStartTimesOutWithoutAnAcknowledgement() async throws {
        let harness = VoiceHarness(startTimeout: 0.05)
        do {
            try await harness.client.start()
            XCTFail("start should time out")
        } catch {
            XCTAssertEqual(error as? VoiceConversationError, .startTimedOut)
        }
        XCTAssertEqual(harness.client.state, .error)
        XCTAssertEqual(harness.sent.map { $0["type"] as? String }, ["voice_start", "voice_stop"])
    }

    @MainActor func testMicrophoneDenialSendsNothing() async {
        let harness = VoiceHarness(permission: false)
        do {
            try await harness.client.start()
            XCTFail("start should fail")
        } catch {
            XCTAssertEqual(error as? VoiceConversationError, .microphoneDenied)
        }
        XCTAssertEqual(harness.client.state, .error)
        XCTAssertTrue(harness.sent.isEmpty)
    }

    @MainActor func testPipelineModeIsRefusedOnIOS() async throws {
        let harness = VoiceHarness()
        let start = Task { try await harness.client.start() }
        try await harness.waitForSent("voice_start")
        harness.receive(
            .started(mode: .pipeline, capabilities: nil), attemptId: harness.sent[0]["voiceAttemptId"] as? String)
        do {
            try await start.value
            XCTFail("pipeline should be refused")
        } catch {
            XCTAssertEqual(error as? VoiceConversationError, .unsupportedMode("pipeline"))
        }
        XCTAssertNil(harness.audio)
        XCTAssertEqual(harness.sent.last?["type"] as? String, "voice_stop")
    }

    @MainActor func testStopDuringStartEndsQuietly() async throws {
        let harness = VoiceHarness()
        let start = Task { try await harness.client.start() }
        try await harness.waitForSent("voice_start")
        harness.client.stop()
        try await start.value
        XCTAssertEqual(harness.client.state, .idle)
        XCTAssertNil(harness.client.lastError)
        XCTAssertEqual(harness.sent.last?["type"] as? String, "voice_stop")
    }

    @MainActor func testOlderRuntimeWaitsForTheStopConfirmationBeforeRestarting() async throws {
        let harness = VoiceHarness(attemptIds: false)
        let attemptId = try await harness.startRealtime()
        XCTAssertNil(attemptId)
        XCTAssertNil(harness.sent[0]["voiceAttemptId"])
        harness.client.stop()

        let restart = Task { try await harness.client.start() }
        try await Task.sleep(nanoseconds: 50_000_000)
        XCTAssertEqual(
            harness.sent.filter { $0["type"] as? String == "voice_start" }.count, 1,
            "the new start waits for voice_stopped")
        harness.client.handle(VoiceServerFrame(event: .stopped, sessionId: "s1", voiceAttemptId: nil))
        try await harness.waitForSent("voice_start", count: 2)
        harness.receive(.started(mode: .realtime, capabilities: nil), attemptId: nil)
        try await restart.value
        XCTAssertEqual(harness.client.state, .ready)
    }

    @MainActor func testOlderRuntimeCannotRestartAfterAnUnacknowledgedStart() async throws {
        let harness = VoiceHarness(attemptIds: false)
        let start = Task { try await harness.client.start() }
        try await harness.waitForSent("voice_start")
        harness.client.stop()
        try await start.value

        do {
            try await harness.client.start()
            XCTFail("restart should be refused")
        } catch {
            XCTAssertEqual(error as? VoiceConversationError, .retryUnavailable)
        }
        // A new connection clears it.
        harness.client.connectionLost()
        let retry = Task { try await harness.client.start() }
        try await harness.waitForSent("voice_start", count: 2)
        harness.receive(.started(mode: .realtime, capabilities: nil), attemptId: nil)
        try await retry.value
        XCTAssertEqual(harness.client.state, .ready)
    }

    // MARK: Audio encoding

    func testMicrophoneAudioIsResampledTo24kHzFramesOf2048Samples() throws {
        let encoder = VoicePCM16FrameEncoder(targetRate: 24_000, frameSampleCount: 2_048)
        encoder.reset(sourceRate: 48_000)
        let left = [Float](repeating: 0.5, count: 4_100)
        let right = [Float](repeating: 0.5, count: 4_100)
        left.withUnsafeBufferPointer { l in
            right.withUnsafeBufferPointer { r in
                encoder.append(channels: [l.baseAddress!, r.baseAddress!], length: 4_100)
            }
        }
        let frames = encoder.drain()
        XCTAssertEqual(frames.count, 1)
        let bytes = try XCTUnwrap(Data(base64Encoded: frames[0]))
        XCTAssertEqual(bytes.count, 4_096)
        let first = Int16(bitPattern: UInt16(bytes[0]) | UInt16(bytes[1]) << 8)
        XCTAssertEqual(first, Int16(0.5 * 32_767))
        XCTAssertTrue(encoder.drain().isEmpty)
    }

    // MARK: Helpers

    private let pcm = Data([0, 0, 255, 127]).base64EncodedString()

    @MainActor private func makeClient(enabled: Bool) -> (ChatClient, VoiceRecorder, VoiceFixtureSession) {
        let session = VoiceFixtureSession()
        let config = SDKConfiguration(
            environment: "dev",
            connection: ConnectionConfig(projectId: "p", endpoint: "https://fixture.invalid", apiKey: "fixture"),
            features: FeaturesConfig(enableSpeechToSpeech: enabled))
        let client = ChatClient(sessionManager: session, config: config)
        let recorder = VoiceRecorder()
        client.delegate = recorder
        return (client, recorder, session)
    }

    private func frame(_ type: String, _ raw: [String: Any]) -> TransportServerMessage {
        var raw = raw
        raw["type"] = type
        return TransportServerMessage(type: type, raw: raw)
    }
}

@MainActor private final class VoiceHarness {
    var sent: [[String: Any]] = []
    var connected = true
    var audio: FakeVoiceAudio?
    let client: VoiceConversationClient

    init(attemptIds: Bool = true, permission: Bool = true, startTimeout: TimeInterval = 5) {
        var harness: VoiceHarness?
        client = VoiceConversationClient(
            send: { message in harness?.sent.append(message.payload) },
            sessionId: { "s1" },
            isConnected: { harness?.connected == true },
            supportsAttemptIds: { attemptIds },
            requestPermission: { permission },
            makeAudio: {
                let audio = FakeVoiceAudio()
                harness?.audio = audio
                return audio
            },
            startTimeout: startTimeout, legacyStopTimeout: 1)
        harness = self
    }

    func receive(_ event: VoiceServerEvent, attemptId: String?) {
        client.handle(VoiceServerFrame(event: event, sessionId: "s1", voiceAttemptId: attemptId))
    }

    func waitForSent(_ type: String, count: Int = 1) async throws {
        for _ in 0..<200 {
            if sent.filter({ $0["type"] as? String == type }).count >= count { return }
            try await Task.sleep(nanoseconds: 5_000_000)
        }
        XCTFail("\(type) was not sent")
    }

    /// Starts a realtime conversation and returns its attempt ID.
    func startRealtime() async throws -> String? {
        let previous = sent.filter { $0["type"] as? String == "voice_start" }.count
        let start = Task { try await client.start() }
        try await waitForSent("voice_start", count: previous + 1)
        let attemptId = sent.last { $0["type"] as? String == "voice_start" }?["voiceAttemptId"] as? String
        receive(.started(mode: .realtime, capabilities: nil), attemptId: attemptId)
        try await start.value
        return attemptId
    }
}

@MainActor private final class FakeVoiceAudio: VoiceConversationAudio {
    var onSpeakingChange: ((Bool) -> Void)?
    var onInterrupted: (() -> Void)?
    var started = false
    var stopped = false
    var interrupts = 0
    var enqueued: [Data] = []
    private var onFrame: (@MainActor (String) -> Void)?

    func start(onFrame: @escaping @MainActor (String) -> Void) async throws {
        started = true
        self.onFrame = onFrame
    }
    func enqueue(_ pcm16: Data) { enqueued.append(pcm16) }
    func interrupt() {
        interrupts += 1
        onSpeakingChange?(false)
    }
    func stop() { stopped = true }
    func capture(_ frame: String) { onFrame?(frame) }
}

@MainActor private final class VoiceRecorder: ChatClientDelegate {
    var frames: [VoiceServerFrame] = []
    func chatClient(_ client: ChatClient, didReceive event: ChatEvent) {}
    func chatClient(_ client: ChatClient, didReceive voiceFrame: VoiceServerFrame) { frames.append(voiceFrame) }
    func chatClient(_ client: ChatClient, didFailHistoryHydration error: Error) {}
}

@MainActor private final class VoiceFixtureSession: ChatSession {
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
