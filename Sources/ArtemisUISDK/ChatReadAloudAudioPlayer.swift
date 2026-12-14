#if os(iOS)
    import AVFoundation
    import Foundation

    /// Plays Runtime read-aloud audio (PCM16, 24 kHz, mono) without gaps between chunks.
    ///
    /// The audio session is taken only while a reply is being read and is
    /// returned, with its previous category, when reading ends or is stopped.
    @MainActor final class ChatReadAloudAudioPlayer: ChatReadAloudPlayer {
        static let sampleRate = 24_000.0

        var onSpeakingChange: ((Bool) -> Void)?
        /// The system interrupted playback (a call, Siri, or an audio route change).
        var onInterrupted: (() -> Void)?
        private(set) var isSpeaking = false

        private let engine = AVAudioEngine()
        private let node = AVAudioPlayerNode()
        private let format = AVAudioFormat(
            commonFormat: .pcmFormatFloat32, sampleRate: ChatReadAloudAudioPlayer.sampleRate,
            channels: 1, interleaved: false)
        private var attached = false
        private var pendingBuffers = 0
        private var generation = 0
        private var sessionActivated = false
        private var categoryChanged = false
        private var originalCategory: AVAudioSession.Category?
        private var originalMode: AVAudioSession.Mode?
        private var originalOptions: AVAudioSession.CategoryOptions = []
        private var observers: [NSObjectProtocol] = []

        func enqueue(_ pcm16: Data) {
            let sampleCount = pcm16.count / 2
            guard sampleCount > 0, let format, startIfNeeded(),
                let buffer = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: AVAudioFrameCount(sampleCount)),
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
            node.scheduleBuffer(buffer, completionCallbackType: .dataPlayedBack) { [weak self] _ in
                Task { @MainActor [weak self] in self?.bufferFinished(scheduledGeneration) }
            }
            if !node.isPlaying { node.play() }
            setSpeaking(true)
        }

        func interrupt() {
            generation += 1
            pendingBuffers = 0
            if attached { node.stop() }
            setSpeaking(false)
        }

        func release() {
            interrupt()
            if engine.isRunning { engine.stop() }
            for observer in observers { NotificationCenter.default.removeObserver(observer) }
            observers.removeAll()
            guard sessionActivated || categoryChanged else { return }
            let session = AVAudioSession.sharedInstance()
            if sessionActivated { try? session.setActive(false, options: .notifyOthersOnDeactivation) }
            if categoryChanged, let originalCategory, let originalMode {
                try? session.setCategory(originalCategory, mode: originalMode, options: originalOptions)
            }
            sessionActivated = false
            categoryChanged = false
        }

        private func startIfNeeded() -> Bool {
            if !attached, let format {
                engine.attach(node)
                engine.connect(node, to: engine.mainMixerNode, format: format)
                attached = true
            }
            if !sessionActivated {
                let session = AVAudioSession.sharedInstance()
                do {
                    // Leave a recording category alone (for example, a call in progress).
                    if session.category != .playAndRecord {
                        originalCategory = session.category
                        originalMode = session.mode
                        originalOptions = session.categoryOptions
                        try session.setCategory(.playback, mode: .spokenAudio, options: [.duckOthers])
                        categoryChanged = true
                    }
                    try session.setActive(true)
                    sessionActivated = true
                } catch {
                    release()
                    return false
                }
            }
            if !engine.isRunning {
                engine.prepare()
                do { try engine.start() } catch {
                    release()
                    return false
                }
            }
            // Observe only once playback is set up, so start-up changes are not mistaken for interruptions.
            observeInterruptions()
            return true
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
                    Task { @MainActor [weak self] in self?.onInterrupted?() }
                })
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
    }
#endif
