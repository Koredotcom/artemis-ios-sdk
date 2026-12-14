import Foundation

/// Converts microphone buffers to base64 PCM16 frames (mono, little-endian) at a target rate.
/// Thread-safe: the audio thread appends, the main actor drains.
final class VoicePCM16FrameEncoder: @unchecked Sendable {
    let targetRate: Double
    let frameSampleCount: Int

    private let lock = NSLock()
    private var step = 1.0
    private var position = 0.0
    private var previousSample: Float = 0
    private var currentFrame: [Int16] = []
    private var frames: [String] = []

    init(targetRate: Double, frameSampleCount: Int) {
        self.targetRate = targetRate
        self.frameSampleCount = frameSampleCount
    }

    func reset(sourceRate: Double) {
        lock.lock()
        defer { lock.unlock() }
        step = sourceRate / targetRate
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

    func drain() -> [String] {
        lock.lock()
        defer { lock.unlock() }
        let drained = frames
        frames.removeAll(keepingCapacity: true)
        return drained
    }

    static func encode(_ samples: [Int16]) -> String {
        var bytes = Data(capacity: samples.count * 2)
        for sample in samples {
            let bits = UInt16(bitPattern: sample)
            bytes.append(UInt8(truncatingIfNeeded: bits))
            bytes.append(UInt8(truncatingIfNeeded: bits >> 8))
        }
        return bytes.base64EncodedString()
    }
}

#if os(iOS)
    import AVFoundation

    /// Microphone capture and reply playback for a realtime voice conversation.
    ///
    /// One engine with voice processing does both, so the device's echo cancellation removes the
    /// agent's voice from the microphone (the Web SDK asks the browser for `echoCancellation`).
    /// Capture is sent as 2,048-sample PCM16 frames at 24 kHz (about 85 ms), as in the Web SDK;
    /// replies are PCM16 at 24 kHz.
    @MainActor final class VoiceConversationAudioEngine: VoiceConversationAudio {
        static let sampleRate = 24_000.0
        static let frameSampleCount = 2_048

        var onSpeakingChange: ((Bool) -> Void)?
        var onInterrupted: (() -> Void)?

        private let engine = AVAudioEngine()
        private let player = AVAudioPlayerNode()
        private let playbackFormat = AVAudioFormat(
            commonFormat: .pcmFormatFloat32, sampleRate: VoiceConversationAudioEngine.sampleRate,
            channels: 1, interleaved: false)
        private let encoder = VoicePCM16FrameEncoder(
            targetRate: VoiceConversationAudioEngine.sampleRate,
            frameSampleCount: VoiceConversationAudioEngine.frameSampleCount)
        private var onFrame: (@MainActor (String) -> Void)?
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

        func start(onFrame: @escaping @MainActor (String) -> Void) async throws {
            guard !running else { return }
            self.onFrame = onFrame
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
                stop()
                throw VoiceConversationError.audioFailed(error.localizedDescription)
            }
        }

        func enqueue(_ pcm16: Data) {
            let sampleCount = pcm16.count / 2
            guard running, sampleCount > 0, let playbackFormat,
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

        func interrupt() {
            generation += 1
            pendingBuffers = 0
            if playerAttached { player.stop() }
            setSpeaking(false)
        }

        func stop() {
            let wasRunning = running
            running = false
            onFrame = nil
            interrupt()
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
            guard format.sampleRate > 0, format.channelCount > 0,
                format.commonFormat == .pcmFormatFloat32, let playbackFormat
            else { throw VoiceConversationError.audioFailed("This device cannot capture audio for voice") }
            encoder.reset(sourceRate: format.sampleRate)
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

        /// Frames are drained in order, whichever task runs first.
        private func deliverFrames() {
            guard running, let onFrame else { return }
            for frame in encoder.drain() { onFrame(frame) }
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
                    Task { @MainActor [weak self] in self?.onInterrupted?() }
                })
            observers.append(
                center.addObserver(
                    forName: .AVAudioEngineConfigurationChange, object: engine, queue: .main
                ) { [weak self] _ in
                    Task { @MainActor [weak self] in self?.restartAfterConfigurationChange() }
                })
        }

        /// A route change (headphones, Bluetooth) stops the engine; keep the call going on the new route.
        private func restartAfterConfigurationChange() {
            guard running else { return }
            interrupt()
            do {
                if engine.isRunning { engine.stop() }
                try startEngine()
            } catch {
                onInterrupted?()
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

        static func requestMicrophonePermission() async -> Bool {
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
    }
#endif
