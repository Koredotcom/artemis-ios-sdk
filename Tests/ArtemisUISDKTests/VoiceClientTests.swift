import Combine
import XCTest

@testable import ArtemisSocketSDK

/// `AgentSDK.createVoiceClient` parity with the Web and Flutter SDK `VoiceClient`.
@MainActor final class VoiceClientTests: XCTestCase {
    private var transport: FakeVoiceTransport!
    private var audio: FakeVoiceDevice!
    private var voice: VoiceClient!
    private var events: [VoiceEvent] = []
    private var cancellables: Set<AnyCancellable> = []

    override func setUp() async throws {
        makeVoice()
    }

    override func tearDown() async throws {
        voice.dispose()
        cancellables.removeAll()
    }

    private func makeVoice(correlated: Bool = true, startTimeout: TimeInterval = VoiceClient.startTimeout) {
        transport = FakeVoiceTransport(correlated: correlated)
        audio = FakeVoiceDevice()
        voice = VoiceClient(transport: transport, audio: audio, options: .init(startTimeout: startTimeout))
        events = []
        cancellables.removeAll()
        voice.events.sink { [weak self] in self?.events.append($0) }.store(in: &cancellables)
    }

    // MARK: Starting

    func testStartSendsACorrelatedVoiceStartAndOpens24kHzAudio() async throws {
        try await startCall()

        let start = try XCTUnwrap(transport.sentOfType("voice_start").first)
        XCTAssertEqual(transport.sentOfType("voice_start").count, 1)
        XCTAssertEqual(start["sessionId"] as? String, "s1")
        XCTAssertTrue((start["voiceAttemptId"] as? String)?.hasPrefix("voice-") == true)
        XCTAssertEqual(audio.captureRate, 24_000)
        XCTAssertEqual(audio.playbackRate, 24_000)
        XCTAssertEqual(voice.state, .ready)
        XCTAssertEqual(voice.voiceMode, .realtime)
        XCTAssertEqual(voice.info.capabilities?.localBargeIn, true)
        XCTAssertEqual(voice.info.hasMicPermission, true)
        XCTAssertEqual(events.filter { $0 == .ready }.count, 1)
        XCTAssertEqual(states, [.connecting, .ready])
    }

    func testAudioIsNotOpenedBeforeTheRuntimeAcknowledgesTheStart() async throws {
        let start = Task { try await voice.start() }
        try await waitForSent("voice_start")
        XCTAssertEqual(voice.state, .connecting)
        XCTAssertNil(audio.captureRate)
        XCTAssertNil(audio.playbackRate)
        transport.receive(started())
        try await start.value
        XCTAssertNotNil(audio.onAudio)
    }

    func testStartFailsFastWhenDisabledDisconnectedOrAlreadyActive() async throws {
        let disabled = VoiceClient(transport: transport, audio: FakeVoiceDevice(), options: .init(enabled: false))
        await assertStartFails(disabled, .disabled)
        disabled.dispose()

        transport.connected = false
        await assertStartFails(voice, .notConnected)
        transport.connected = true
        try await startCall()
        await assertStartFails(voice, .invalidState)

        voice.dispose()
        await assertStartFails(voice, .clientDisposed)
        XCTAssertTrue(voice.isDisposed)
    }

    func testASecondClientCannotTakeABusyConnection() async throws {
        try await startCall()
        let other = VoiceClient(transport: transport, audio: FakeVoiceDevice())
        var otherEvents: [VoiceEvent] = []
        other.events.sink { otherEvents.append($0) }.store(in: &cancellables)
        await assertStartFails(other, .connectionBusy)
        XCTAssertEqual(otherEvents, [.error(.connectionBusy)])
        XCTAssertEqual(voice.state, .ready)

        // Once the first call stops, the connection is free.
        voice.stop()
        let start = Task { try await other.start() }
        try await waitForSent("voice_start", count: 2)
        transport.receive(started(attemptId: transport.attemptId))
        try await start.value
        XCTAssertEqual(other.state, .ready)
        other.dispose()
    }

    // MARK: Streaming

    func testMicrophoneFramesStreamAsVoiceAudioUnlessMuted() async throws {
        try await startCall()

        audio.capture(Data([1, 2, 3, 4]))
        let frame = try XCTUnwrap(transport.sentOfType("voice_audio").first)
        XCTAssertEqual(frame["audio"] as? String, Data([1, 2, 3, 4]).base64EncodedString())
        XCTAssertEqual(frame["voiceAttemptId"] as? String, transport.attemptId)
        XCTAssertEqual(frame["sessionId"] as? String, "s1")

        XCTAssertTrue(voice.toggleMute())
        audio.capture(Data([5, 6]))
        XCTAssertEqual(transport.sentOfType("voice_audio").count, 1, "a muted microphone sends nothing")

        voice.unmute()
        audio.capture(Data([7, 8]))
        XCTAssertEqual(transport.sentOfType("voice_audio").count, 2)
    }

    func testAssistantAudioPlaysAndDrivesTheSpeakingState() async throws {
        try await startCall()

        transport.receive([
            "type": "voice_realtime_audio", "audio": Data([1, 0, 2, 0]).base64EncodedString(), "format": "pcm16",
            "voiceAttemptId": transport.attemptId as Any,
        ])
        XCTAssertEqual(audio.played, [Data([1, 0, 2, 0])])
        XCTAssertTrue(events.contains(.realtimeAudio(Data([1, 0, 2, 0]))))

        audio.onSpeakingChange?(true)
        XCTAssertEqual(voice.state, .speaking)
        audio.onSpeakingChange?(false)
        XCTAssertEqual(voice.state, .ready)
        XCTAssertEqual(speaking, [true, false])
    }

    func testFramesForAnotherAttemptOrSessionAreIgnored() async throws {
        try await startCall()
        let pcm = Data([1, 0]).base64EncodedString()
        transport.receive(["type": "voice_realtime_audio", "audio": pcm, "voiceAttemptId": "voice-other"])
        transport.receive(["type": "voice_realtime_audio", "audio": pcm])
        transport.receive([
            "type": "voice_realtime_audio", "audio": pcm, "sessionId": "other",
            "voiceAttemptId": transport.attemptId as Any,
        ])
        XCTAssertEqual(audio.played, [])
    }

    func testUserTranscriptsReportTranscriptionEvents() async throws {
        try await startCall()
        for (text, role, isFinal) in [("book a", "user", false), ("book a table", "user", true), ("Sure.", "assistant", true)]
        {
            transport.receive([
                "type": "voice_realtime_transcript", "text": text, "role": role, "isFinal": isFinal,
                "voiceAttemptId": transport.attemptId as Any,
            ])
        }

        XCTAssertEqual(
            events.compactMap { if case .transcription(let text, _, _) = $0 { return text } else { return nil } },
            ["book a", "book a table"])
        XCTAssertEqual(
            events.compactMap { if case .transcriptionFinal(let text, _) = $0 { return text } else { return nil } },
            ["book a table"])
        XCTAssertEqual(events.filter { if case .realtimeTranscript = $0 { return true } else { return false } }.count, 3)
        XCTAssertEqual(voice.info.currentTranscript, "book a table")
    }

    func testABargeInAcknowledgementInterruptsPlayback() async throws {
        try await startCall()
        audio.onSpeakingChange?(true)
        transport.receive(["type": "voice_barge_in_ack", "voiceAttemptId": transport.attemptId as Any])
        XCTAssertEqual(audio.interrupts, 1)
        XCTAssertEqual(voice.state, .ready)
    }

    func testAMidCallErrorIsReportedWithoutEndingTheCall() async throws {
        try await startCall()
        transport.receive([
            "type": "voice_error", "message": "Realtime voice error: provider",
            "voiceAttemptId": transport.attemptId as Any,
        ])
        XCTAssertEqual(
            events.last, .error(VoiceError(code: .serverError, message: "Realtime voice error: provider")))
        XCTAssertEqual(voice.state, .ready)
    }

    func testStatusUpdatesFollowTheActivityPolicy() async throws {
        transport.scope = SDKSessionScope(
            tenantId: "t", projectId: "p", channelId: "c", deploymentId: nil, permissions: [],
            showActivityUpdates: true)
        try await startCall()

        transport.receive(["type": "trace_event", "event": ["type": "status_update", "data": ["text": "Checking availability"]]])
        transport.receive(["type": "trace_event", "event": ["type": "tool_thought", "data": ["thought": "hidden by default policy"]]])
        XCTAssertEqual(voice.statusMessage, "Checking availability")
        XCTAssertTrue(
            events.contains(
                .statusUpdate(text: "Checking availability", operation: "general", fillerId: nil, turnId: nil)))
        XCTAssertFalse(events.contains { if case .thought = $0 { return true } else { return false } })

        transport.receive(["type": "trace_event", "event": ["type": "status_clear"]])
        XCTAssertNil(voice.statusMessage)
        XCTAssertEqual(events.last, .statusClear)
    }

    func testThoughtsShowWhenThePolicyAllowsThem() async throws {
        var scope = SDKSessionScope(
            tenantId: "t", projectId: "p", channelId: "c", deploymentId: nil, permissions: [],
            showActivityUpdates: true)
        scope.activityVisibilityPolicy = [
            "thoughtSummaries": true, "exposeToolNames": true, "maxTextChars": 40,
        ].mapValues(AnySendable.init)
        transport.scope = scope
        try await startCall()

        let long = String(repeating: "a", count: 50)
        transport.receive([
            "type": "trace_event",
            "event": ["type": "tool_thought", "data": ["thought": long, "toolName": "calendar", "agentName": "Ava"]],
        ])
        let expected = VoiceThought(thought: String(repeating: "a", count: 37) + "...", toolName: "calendar")
        XCTAssertEqual(voice.lastThought, expected)
        XCTAssertEqual(events.last, .thought(expected))
    }

    func testActivityIsHiddenWhenTheSessionDoesNotShowIt() async throws {
        try await startCall()
        transport.receive(["type": "trace_event", "event": ["type": "status_update", "data": ["text": "Working"]]])
        XCTAssertNil(voice.statusMessage)
    }

    // MARK: Stopping

    func testStopSendsVoiceStopAndReleasesAudio() async throws {
        try await startCall()
        let attemptId = transport.attemptId

        voice.stop()

        let stop = try XCTUnwrap(transport.sentOfType("voice_stop").first)
        XCTAssertEqual(stop["voiceAttemptId"] as? String, attemptId)
        XCTAssertEqual(audio.captureStops, 1)
        XCTAssertEqual(audio.playbackStops, 1)
        XCTAssertEqual(voice.state, .idle)
        XCTAssertEqual(voice.voiceMode, .pipeline)

        let sent = transport.sent.count
        audio.capture(Data([9, 9]))
        XCTAssertEqual(transport.sent.count, sent, "a stopped microphone sends nothing")

        // The call can start again on the same connection.
        try await startCall()
        XCTAssertEqual(voice.state, .ready)
        XCTAssertEqual(transport.sentOfType("voice_start").count, 2)
    }

    func testStopDuringStartEndsQuietly() async throws {
        let start = Task { try await voice.start() }
        try await waitForSent("voice_start")
        voice.stop()
        try await start.value
        XCTAssertEqual(voice.state, .idle)
        XCTAssertFalse(events.contains { if case .error = $0 { return true } else { return false } })
        XCTAssertEqual(transport.sent.last?["type"] as? String, "voice_stop")
    }

    func testStopFromAStateNotificationIsSafe() async throws {
        voice.events.sink { [weak self] event in
            if case .stateChanged(.connecting, _) = event { self?.voice.stop() }
        }.store(in: &cancellables)
        try await voice.start()
        XCTAssertEqual(voice.state, .idle)
        XCTAssertTrue(transport.sentOfType("voice_start").isEmpty)
    }

    func testADroppedConnectionEndsTheCallWithoutVoiceStop() async throws {
        try await startCall()
        transport.dropConnection()
        XCTAssertEqual(voice.state, .idle)
        XCTAssertTrue(transport.sentOfType("voice_stop").isEmpty)
        XCTAssertEqual(audio.captureStops, 1)
    }

    func testAChangedSessionOnTheSameSocketEndsTheCall() async throws {
        try await startCall()
        transport.changeSession(to: "s2")
        XCTAssertEqual(voice.state, .idle)
        XCTAssertTrue(transport.sentOfType("voice_stop").isEmpty)
    }

    // MARK: Failures

    func testAServerErrorDuringStartFailsTheCall() async throws {
        let start = Task { try await voice.start() }
        try await waitForSent("voice_start")
        transport.receive([
            "type": "voice_error", "message": "Voice not enabled for this key",
            "voiceAttemptId": transport.attemptId as Any,
        ])
        do {
            try await start.value
            XCTFail("start should fail")
        } catch {
            XCTAssertEqual(error as? VoiceError, VoiceError(code: .serverError, message: "Voice not enabled for this key"))
        }
        XCTAssertEqual(voice.state, .error)
        // A correlated attempt is always released on the server.
        XCTAssertEqual(transport.sentOfType("voice_stop").count, 1)
        XCTAssertNil(audio.onAudio)

        // stop() clears the error so a new call can start.
        voice.stop()
        XCTAssertEqual(voice.state, .idle)
    }

    func testPipelineModeIsRefused() async throws {
        let start = Task { try await voice.start() }
        try await waitForSent("voice_start")
        transport.receive(["type": "voice_started", "voiceMode": "pipeline", "voiceAttemptId": transport.attemptId as Any])
        do {
            try await start.value
            XCTFail("pipeline should be refused")
        } catch {
            XCTAssertEqual((error as? VoiceError)?.code, .modeUnsupported)
        }
        XCTAssertEqual(voice.state, .error)
        XCTAssertNil(audio.captureRate)
        XCTAssertEqual(transport.sent.last?["type"] as? String, "voice_stop")
    }

    func testDeniedMicrophoneReportsAndFails() async {
        audio.permission = false
        await assertStartFails(voice, .micPermissionDenied)
        XCTAssertTrue(events.contains(.micPermissionDenied))
        XCTAssertEqual(voice.info.hasMicPermission, false)
        XCTAssertTrue(transport.sent.isEmpty)
        XCTAssertEqual(voice.state, .error)
    }

    func testNoAcknowledgementTimesOut() async throws {
        makeVoice(startTimeout: 0.05)
        await assertStartFails(voice, .startTimeout)
        XCTAssertEqual(voice.state, .error)
        XCTAssertEqual(transport.sent.map { $0["type"] as? String }, ["voice_start", "voice_stop"])
    }

    // MARK: Older Runtime without attempt ids

    func testOlderRuntimeSendsUncorrelatedFramesAndWaitsForVoiceStopped() async throws {
        makeVoice(correlated: false)
        let start = Task { try await voice.start() }
        try await waitForSent("voice_start")
        XCTAssertEqual(transport.sentOfType("voice_start").first?.keys.sorted(), ["sessionId", "type"])
        transport.receive(["type": "voice_started", "sessionId": "s1", "voiceMode": "realtime"])
        try await start.value
        voice.stop()
        XCTAssertEqual(transport.sentOfType("voice_stop").first?.keys.sorted(), ["sessionId", "type"])

        // The restart waits until Runtime confirms the old call stopped.
        let restart = Task { try await voice.start() }
        try await Task.sleep(nanoseconds: 50_000_000)
        XCTAssertEqual(transport.sentOfType("voice_start").count, 1)
        transport.receive(["type": "voice_stopped", "sessionId": "s1"])
        try await waitForSent("voice_start", count: 2)
        transport.receive(["type": "voice_started", "sessionId": "s1", "voiceMode": "realtime"])
        try await restart.value
        XCTAssertEqual(voice.state, .ready)
    }

    func testOlderRuntimeCannotRestartAfterAnUnacknowledgedStartUntilANewSocket() async throws {
        makeVoice(correlated: false)
        let start = Task { try await voice.start() }
        try await waitForSent("voice_start")
        voice.stop()
        try await start.value

        await assertStartFails(voice, .retryUnavailable)
        voice.stop()

        // A new connection retires the fence.
        transport.reconnect()
        let retry = Task { try await voice.start() }
        try await waitForSent("voice_start", count: 2)
        transport.receive(["type": "voice_started", "sessionId": "s1", "voiceMode": "realtime"])
        try await retry.value
        XCTAssertEqual(voice.state, .ready)
    }

    // MARK: SDK

    func testAgentSDKCreatesVoiceClientsThatFollowTheHostOptIn() async {
        let config = SDKConfiguration(
            environment: "dev",
            connection: ConnectionConfig(projectId: "p", endpoint: "https://fixture.invalid", apiKey: "fixture"))
        let sdk = AgentSDK.create(with: config)
        let client = sdk.createVoiceClient(FakeVoiceDevice())
        await assertStartFails(client, .disabled)

        let enabled = AgentSDK.create(
            with: SDKConfiguration(
                environment: "dev",
                connection: ConnectionConfig(projectId: "p", endpoint: "https://fixture.invalid", apiKey: "fixture"),
                features: FeaturesConfig(enableSpeechToSpeech: true)))
        let enabledClient = enabled.createVoiceClient(FakeVoiceDevice())
        await assertStartFails(enabledClient, .notConnected)

        enabled.dispose()
        XCTAssertTrue(enabledClient.isDisposed)
        sdk.dispose()
        XCTAssertTrue(client.isDisposed)
    }

    // MARK: Keeping the socket (Flutter merge rule: resume() keeps the socket during a call)

    func testAVoiceCallHoldsTheSocketWhileStartingAndLive() async throws {
        XCTAssertFalse(transport.isVoiceCallActive)
        let start = Task { try await voice.start() }
        try await waitForSent("voice_start")
        XCTAssertTrue(transport.isVoiceCallActive, "a starting call already uses the socket")
        transport.receive(started())
        try await start.value
        XCTAssertTrue(transport.isVoiceCallActive)

        voice.stop()
        XCTAssertFalse(transport.isVoiceCallActive, "a stopped call frees the socket")

        try await startCall()
        transport.dropConnection()
        XCTAssertFalse(transport.isVoiceCallActive, "a dropped socket holds no call")
    }

    func testAFailedStartFreesTheSocket() async {
        audio.permission = false
        await assertStartFails(voice, .micPermissionDenied)
        XCTAssertFalse(transport.isVoiceCallActive)
    }

    func testStaleSessionRefreshKeepsTheSocketWhileAVoiceCallUsesIt() {
        XCTAssertTrue(AgentSDK.shouldRefreshStaleSession(staleAfterMs: 1_000, idleMs: 5_000, voiceCallActive: false))
        XCTAssertFalse(
            AgentSDK.shouldRefreshStaleSession(staleAfterMs: 1_000, idleMs: 5_000, voiceCallActive: true),
            "replacing the socket would end the voice call")
        XCTAssertFalse(AgentSDK.shouldRefreshStaleSession(staleAfterMs: 1_000, idleMs: 500, voiceCallActive: false))
        XCTAssertFalse(AgentSDK.shouldRefreshStaleSession(staleAfterMs: 0, idleMs: 5_000, voiceCallActive: false))
    }

    // MARK: Helpers

    private var states: [VoiceState] {
        events.compactMap { if case .stateChanged(let state, _) = $0 { return state } else { return nil } }
    }

    private var speaking: [Bool] {
        events.compactMap { if case .speakingChanged(let value) = $0 { return value } else { return nil } }
    }

    private func started(attemptId: String? = nil) -> [String: Any] {
        var frame: [String: Any] = [
            "type": "voice_started", "sessionId": "s1", "voiceMode": "realtime",
            "capabilities": ["localBargeIn": true],
        ]
        if let id = attemptId ?? transport.attemptId { frame["voiceAttemptId"] = id }
        return frame
    }

    /// Starts a call and answers voice_start.
    private func startCall() async throws {
        let previous = transport.sentOfType("voice_start").count
        let start = Task { try await voice.start() }
        try await waitForSent("voice_start", count: previous + 1)
        transport.receive(started())
        try await start.value
    }

    private func waitForSent(_ type: String, count: Int = 1) async throws {
        for _ in 0..<200 {
            if transport.sentOfType(type).count >= count { return }
            try await Task.sleep(nanoseconds: 5_000_000)
        }
        XCTFail("\(type) was not sent")
    }

    private func assertStartFails(
        _ client: VoiceClient, _ code: VoiceError.Code, file: StaticString = #filePath, line: UInt = #line
    ) async {
        do {
            try await client.start()
            XCTFail("start should fail with \(code)", file: file, line: line)
        } catch {
            XCTAssertEqual((error as? VoiceError)?.code, code, file: file, line: line)
        }
    }
}

@MainActor private final class FakeVoiceTransport: VoiceSessionTransport {
    let correlated: Bool
    var sent: [[String: Any]] = []
    var connected = true
    var sessionId: String? = "s1"
    var generation = 1
    var scope: SDKSessionScope?
    private(set) var legacyVoiceFence = LegacyVoiceFence(stopConfirmationTimeout: 1)
    private let messages = PassthroughSubject<TransportServerMessage, Never>()
    private let invalidations = PassthroughSubject<VoiceConnectionInvalidated, Never>()
    private let ownership = VoiceConnectionOwnership()

    init(correlated: Bool) { self.correlated = correlated }

    func isConnected() -> Bool { connected }
    func getSessionId() -> String? { sessionId }
    func getScope() -> SDKSessionScope? { scope }
    var sessionCapabilities: [String: Any]? { correlated ? ["voiceAttemptIds": true] : [:] }
    var connectionGeneration: Int { generation }
    var voiceMessages: AnyPublisher<TransportServerMessage, Never> { messages.eraseToAnyPublisher() }
    var connectionInvalidated: AnyPublisher<VoiceConnectionInvalidated, Never> { invalidations.eraseToAnyPublisher() }

    func send(_ message: TransportClientMessage) throws {
        guard connected else { throw SessionManagerError.notConnected }
        sent.append(message.toDictionary())
    }

    func claimVoiceOwnership(generation: Int, sessionId: String?) -> VoiceReservation? {
        guard connected, generation == self.generation else { return nil }
        return ownership.claim(generation: generation, sessionId: sessionId)
    }

    func isVoiceOwnershipCurrent(_ reservation: VoiceReservation, generation: Int, sessionId: String?) -> Bool {
        connected && generation == self.generation && sessionId == self.sessionId
            && ownership.owns(reservation, generation: generation, sessionId: sessionId)
    }

    func releaseVoiceOwnership(_ reservation: VoiceReservation) { ownership.release(reservation) }

    /// As `SessionManager.isVoiceCallActive`.
    var isVoiceCallActive: Bool { connected && ownership.isHeld(generation: generation) }

    func receive(_ frame: [String: Any]) {
        let message = TransportServerMessage(type: frame["type"] as? String ?? "unknown", raw: frame)
        legacyVoiceFence.observe(message)
        messages.send(message)
    }

    func dropConnection() {
        connected = false
        ownership.invalidate(generation: generation)
        invalidations.send(.connection(generation))
    }

    func changeSession(to next: String) {
        let previous = sessionId
        sessionId = next
        ownership.invalidate(generation: generation, sessionScoped: true, sessionId: previous)
        invalidations.send(.session(generation, previous))
    }

    /// A new socket, as `SessionManager` opens one.
    func reconnect() {
        dropConnection()
        generation += 1
        connected = true
        legacyVoiceFence.retire()
        legacyVoiceFence = LegacyVoiceFence(stopConfirmationTimeout: 1)
    }

    func sentOfType(_ type: String) -> [[String: Any]] { sent.filter { $0["type"] as? String == type } }

    var attemptId: String? { sentOfType("voice_start").last?["voiceAttemptId"] as? String }
}

@MainActor private final class FakeVoiceDevice: VoiceAudioDevice {
    var permission = true
    var captureRate: Int?
    var playbackRate: Int?
    var onAudio: (@MainActor (Data) -> Void)?
    var onSpeakingChange: (@MainActor (Bool) -> Void)?
    var played: [Data] = []
    var interrupts = 0
    var captureStops = 0
    var playbackStops = 0

    func requestMicrophonePermission() async -> Bool { permission }

    func startCapture(sampleRate: Int, onAudio: @escaping @MainActor (Data) -> Void) async throws {
        captureRate = sampleRate
        self.onAudio = onAudio
    }

    func stopCapture() throws {
        captureStops += 1
        onAudio = nil
    }

    func startPlayback(
        sampleRate: Int, onSpeakingChange: @escaping @MainActor (Bool) -> Void,
        onInterrupted: (@MainActor () -> Void)?
    ) async throws {
        playbackRate = sampleRate
        self.onSpeakingChange = onSpeakingChange
    }

    func enqueuePlayback(_ pcm16: Data) { played.append(pcm16) }
    func interruptPlayback() { interrupts += 1 }
    func stopPlayback() throws { playbackStops += 1 }

    func capture(_ pcm16: Data) { onAudio?(pcm16) }
}
