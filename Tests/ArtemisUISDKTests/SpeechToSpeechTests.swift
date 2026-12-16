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

    // MARK: Audio encoding

    func testMicrophoneAudioIsResampledTo24kHzFramesOf2048Samples() throws {
        let encoder = VoicePCM16FrameEncoder(targetRate: 24_000, frameSampleCount: 2_048)
        encoder.reset(sourceRate: 48_000)
        XCTAssertEqual(encoder.targetRate, 24_000)
        let left = [Float](repeating: 0.5, count: 4_100)
        let right = [Float](repeating: 0.5, count: 4_100)
        left.withUnsafeBufferPointer { l in
            right.withUnsafeBufferPointer { r in
                encoder.append(channels: [l.baseAddress!, r.baseAddress!], length: 4_100)
            }
        }
        let frames = encoder.drain()
        XCTAssertEqual(frames.count, 1)
        let bytes = frames[0]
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
