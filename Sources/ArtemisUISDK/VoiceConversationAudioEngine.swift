import Foundation

#if canImport(ArtemisSocketSDK)
    import ArtemisSocketSDK
#endif

/// Converts microphone buffers to PCM16 frames (mono, little-endian) at a target rate.
/// Thread-safe: the audio thread appends, the main actor drains.
final class VoicePCM16FrameEncoder: @unchecked Sendable {
    private(set) var targetRate: Double
    let frameSampleCount: Int

    private let lock = NSLock()
    private var step = 1.0
    private var position = 0.0
    private var previousSample: Float = 0
    private var currentFrame: [Int16] = []
    private var frames: [Data] = []

    init(targetRate: Double, frameSampleCount: Int) {
        self.targetRate = targetRate
        self.frameSampleCount = frameSampleCount
    }

    func reset(sourceRate: Double, targetRate: Double? = nil) {
        lock.lock()
        defer { lock.unlock() }
        if let targetRate { self.targetRate = targetRate }
        step = sourceRate / self.targetRate
        position = 0
        previousSample = 0
        currentFrame.removeAll(keepingCapacity: true)
        currentFrame.reserveCapacity(frameSampleCount)
        frames.removeAll()
    }

    /// Appends de-interleaved Float32 channels (`channels[c][i]`), mixed down to mono.
    func append(channels: [UnsafePointer<Float>], length: Int) {
        guard length > 0, !channels.isEmpty else { return }
        var mono = [Float](repeating: 0, count: length)
        for index in 0..<length {
            var total: Float = 0
            for channel in channels { total += channel[index] }
            mono[index] = total / Float(channels.count)
        }
        lock.lock()
        defer { lock.unlock() }
        var cursor = position
        while cursor < Double(length - 1) {
            let index = Int(floor(cursor))
            let fraction = Float(cursor - Double(index))
            let start = index < 0 ? previousSample : mono[index]
            let sample = start + (mono[index + 1] - start) * fraction
            let bounded = max(-1, min(1, sample.isFinite ? sample : 0))
            currentFrame.append(Int16(bounded < 0 ? bounded * 32_768 : bounded * 32_767))
            if currentFrame.count == frameSampleCount {
                frames.append(Self.encode(currentFrame))
                currentFrame.removeAll(keepingCapacity: true)
            }
            cursor += step
        }
        position = cursor - Double(length)
        previousSample = mono[length - 1]
    }

    func drain() -> [Data] {
        lock.lock()
        defer { lock.unlock() }
        let drained = frames
        frames.removeAll(keepingCapacity: true)
        return drained
    }

    static func encode(_ samples: [Int16]) -> Data {
        var bytes = Data(capacity: samples.count * 2)
        for sample in samples {
            let bits = UInt16(bitPattern: sample)
            bytes.append(UInt8(truncatingIfNeeded: bits))
            bytes.append(UInt8(truncatingIfNeeded: bits >> 8))
        }
        return bytes
    }
}

#if os(iOS)
    import AVFoundation

    /// Microphone capture and reply playback for a realtime voice conversation (`VoiceAudioDevice`).
    ///
    /// One engine with voice processing does both, so the device's echo cancellation removes the
    /// agent's voice from the microphone (the Web SDK asks the browser for `echoCancellation`).
    /// Capture is delivered as 2,048-sample PCM16 frames (about 85 ms at 24 kHz), as in the Web SDK.
    /// The audio session is configured when capture or playback starts and restored when both stop.
    @MainActor final class VoiceConversationAudioEngine: VoiceAudioDevice {
        static let frameSampleCount = 2_048

        /// The system took the audio session (a phone call, Siri, an alarm) or the new route could
        /// not be used, so the conversation cannot continue.
        var onSystemInterruption: (() -> Void)?

        private let engine = AVAudioEngine()
        private let player = AVAudioPlayerNode()
        private var playbackFormat: AVAudioFormat?
        private var captureSampleRate = Double(VoiceClient.realtimeSampleRate)
        private let encoder = VoicePCM16FrameEncoder(
            targetRate: Double(VoiceClient.realtimeSampleRate),
            frameSampleCount: VoiceConversationAudioEngine.frameSampleCount)
        private var onAudio: (@MainActor (Data) -> Void)?
        private var onSpeakingChange: (@MainActor (Bool) -> Void)?
        private var onInterrupted: (@MainActor () -> Void)?
        private var captureActive = false
        private var playbackActive = false
        private var running = false
        private var tapInstalled = false
        private var playerAttached = false
        private var pendingBuffers = 0
        private var generation = 0
        private var isSpeaking = false
        private var sessionActivated = false
        private var originalCategory: AVAudioSession.Category?
        private var originalMode: AVAudioSession.Mode?
        private var originalOptions: AVAudioSession.CategoryOptions = []
        private var observers: [NSObjectProtocol] = []

        // MARK: VoiceAudioDevice

        func requestMicrophonePermission() async -> Bool {
            let session = AVAudioSession.sharedInstance()
            switch session.recordPermission {
            case .granted: return true
            case .denied: return false
            case .undetermined:
                return await withCheckedContinuation { continuation in
                    session.requestRecordPermission { continuation.resume(returning: $0) }
                }
            @unknown default: return false
            }
        }

        func startPlayback(
            sampleRate: Int, onSpeakingChange: @escaping @MainActor (Bool) -> Void,
            onInterrupted: (@MainActor () -> Void)?
        ) async throws {
            playbackFormat = Self.playbackFormat(sampleRate: Double(sampleRate))
            self.onSpeakingChange = onSpeakingChange
            self.onInterrupted = onInterrupted
            playbackActive = true
            do {
                try activate()
            } catch {
                try? stopPlayback()
                throw error
            }
        }

        func startCapture(sampleRate: Int, onAudio: @escaping @MainActor (Data) -> Void) async throws {
            captureSampleRate = Double(sampleRate)
            self.onAudio = onAudio
            captureActive = true
            do {
                try activate()
            } catch {
                try? stopCapture()
                throw error
            }
            let format = engine.inputNode.outputFormat(forBus: 0)
            encoder.reset(sourceRate: format.sampleRate, targetRate: captureSampleRate)
        }

        func stopCapture() throws {
            captureActive = false
            onAudio = nil
            shutdownIfIdle()
        }

        func enqueuePlayback(_ pcm16: Data) {
            let sampleCount = pcm16.count / 2
            guard running, playbackActive, sampleCount > 0, let playbackFormat,
                let buffer = AVAudioPCMBuffer(
                    pcmFormat: playbackFormat, frameCapacity: AVAudioFrameCount(sampleCount)),
                let channel = buffer.floatChannelData?[0]
            else { return }
            buffer.frameLength = AVAudioFrameCount(sampleCount)
            pcm16.withUnsafeBytes { raw in
                for index in 0..<sampleCount {
                    let bits = UInt16(raw[index * 2]) | UInt16(raw[index * 2 + 1]) << 8
                    channel[index] = Float(Int16(bitPattern: bits)) / 32_768
                }
            }
            pendingBuffers += 1
            let scheduledGeneration = generation
            player.scheduleBuffer(buffer, completionCallbackType: .dataPlayedBack) { [weak self] _ in
                Task { @MainActor [weak self] in self?.bufferFinished(scheduledGeneration) }
            }
            if !player.isPlaying { player.play() }
            setSpeaking(true)
        }

        func interruptPlayback() {
            generation += 1
            pendingBuffers = 0
            if playerAttached { player.stop() }
            setSpeaking(false)
        }

        func stopPlayback() throws {
            interruptPlayback()
            playbackActive = false
            onSpeakingChange = nil
            onInterrupted = nil
            shutdownIfIdle()
        }

        // MARK: Engine

        /// Configures the audio session and starts the engine once for capture and playback.
        private func activate() throws {
            guard !running else { return }
            let session = AVAudioSession.sharedInstance()
            originalCategory = session.category
            originalMode = session.mode
            originalOptions = session.categoryOptions
            do {
                try session.setCategory(
                    .playAndRecord, mode: .voiceChat, options: [.defaultToSpeaker, .allowBluetoothHFP])
                try session.setActive(true)
                sessionActivated = true
                // Echo cancellation, noise suppression and gain control for a hands-free call.
                try? engine.inputNode.setVoiceProcessingEnabled(true)
                try startEngine()
                running = true
                observeInterruptions()
            } catch {
                shutdown()
                throw VoiceError(code: .audioFailed, message: error.localizedDescription)
            }
        }

        private func shutdownIfIdle() {
            guard !captureActive, !playbackActive else { return }
            shutdown()
        }

        private func shutdown() {
            let wasRunning = running
            running = false
            interruptPlayback()
            for observer in observers { NotificationCenter.default.removeObserver(observer) }
            observers.removeAll()
            if tapInstalled {
                engine.inputNode.removeTap(onBus: 0)
                tapInstalled = false
            }
            if engine.isRunning { engine.stop() }
            if wasRunning || sessionActivated {
                try? engine.inputNode.setVoiceProcessingEnabled(false)
            }
            let session = AVAudioSession.sharedInstance()
            if sessionActivated {
                try? session.setActive(false, options: .notifyOthersOnDeactivation)
                sessionActivated = false
            }
            if let originalCategory, let originalMode {
                try? session.setCategory(originalCategory, mode: originalMode, options: originalOptions)
            }
            originalCategory = nil
            originalMode = nil
        }

        private func startEngine() throws {
            let input = engine.inputNode
            let format = input.outputFormat(forBus: 0)
            let playbackFormat =
                playbackFormat ?? Self.playbackFormat(sampleRate: Double(VoiceClient.realtimeSampleRate))
            guard format.sampleRate > 0, format.channelCount > 0,
                format.commonFormat == .pcmFormatFloat32, let playbackFormat
            else { throw VoiceError(code: .audioFailed, message: "This device cannot capture audio for voice") }
            self.playbackFormat = playbackFormat
            encoder.reset(sourceRate: format.sampleRate, targetRate: captureSampleRate)
            if tapInstalled { input.removeTap(onBus: 0) }
            let encoder = encoder
            input.installTap(onBus: 0, bufferSize: 1_024, format: format) { [weak self] buffer, _ in
                guard let data = buffer.floatChannelData else { return }
                let channels = (0..<Int(buffer.format.channelCount)).map { UnsafePointer(data[$0]) }
                encoder.append(channels: channels, length: Int(buffer.frameLength))
                Task { @MainActor [weak self] in self?.deliverFrames() }
            }
            tapInstalled = true
            if !playerAttached {
                engine.attach(player)
                playerAttached = true
            }
            engine.connect(player, to: engine.mainMixerNode, format: playbackFormat)
            engine.prepare()
            try engine.start()
        }

        /// Frames are drained in order, whichever task runs first. Nothing is sent before capture starts.
        private func deliverFrames() {
            let frames = encoder.drain()
            guard running, captureActive, let onAudio else { return }
            for frame in frames { onAudio(frame) }
        }

        private func observeInterruptions() {
            guard observers.isEmpty else { return }
            let center = NotificationCenter.default
            observers.append(
                center.addObserver(
                    forName: AVAudioSession.interruptionNotification,
                    object: AVAudioSession.sharedInstance(), queue: .main
                ) { [weak self] notification in
                    let rawType = notification.userInfo?[AVAudioSessionInterruptionTypeKey] as? UInt
                    guard rawType == AVAudioSession.InterruptionType.began.rawValue else { return }
                    Task { @MainActor [weak self] in self?.systemInterrupted() }
                })
            observers.append(
                center.addObserver(
                    forName: .AVAudioEngineConfigurationChange, object: engine, queue: .main
                ) { [weak self] _ in
                    Task { @MainActor [weak self] in self?.restartAfterConfigurationChange() }
                })
        }

        private func systemInterrupted() {
            guard running else { return }
            onInterrupted?()
            onSystemInterruption?()
        }

        /// A route change (headphones, Bluetooth) stops the engine; keep the call going on the new route.
        private func restartAfterConfigurationChange() {
            guard running else { return }
            interruptPlayback()
            do {
                if engine.isRunning { engine.stop() }
                try startEngine()
            } catch {
                systemInterrupted()
            }
        }

        private func bufferFinished(_ scheduledGeneration: Int) {
            guard scheduledGeneration == generation, pendingBuffers > 0 else { return }
            pendingBuffers -= 1
            if pendingBuffers == 0 { setSpeaking(false) }
        }

        private func setSpeaking(_ value: Bool) {
            guard isSpeaking != value else { return }
            isSpeaking = value
            onSpeakingChange?(value)
        }

        private static func playbackFormat(sampleRate: Double) -> AVAudioFormat? {
            AVAudioFormat(commonFormat: .pcmFormatFloat32, sampleRate: sampleRate, channels: 1, interleaved: false)
        }
    }
#endif
