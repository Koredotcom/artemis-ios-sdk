#if os(iOS)
import AVFoundation
import Foundation

enum ChatSpeechCaptureError: LocalizedError {
    case microphoneDenied
    case unsupportedInput
    case captureFailed(String)

    var errorDescription: String? {
        switch self {
        case .microphoneDenied: return "Microphone access was denied."
        case .unsupportedInput: return "This device cannot capture audio for dictation."
        case .captureFailed(let message): return message
        }
    }
}

/// Captures microphone audio and queues 100 ms PCM16 mono frames at 16 kHz.
/// Frames are drained by the chat model so the final audio always precedes
/// `dictation_stop` on the WebSocket.
final class ChatSpeechAudioCapture: @unchecked Sendable {
    private static let sampleRate = 16_000.0
    private static let frameSampleCount = 1_600

    private let engine = AVAudioEngine()
    private let lock = NSLock()
    private var inputNode: AVAudioInputNode?
    private var originalCategory: AVAudioSession.Category?
    private var originalMode: AVAudioSession.Mode?
    private var originalOptions: AVAudioSession.CategoryOptions = []
    private var audioSessionConfigured = false
    private var sessionActivated = false
    private var generation = 0
    private var running = false
    private var sourceRate = 0.0
    private var resampleStep = 1.0
    private var resamplePosition = 0.0
    private var previousSample: Float = 0
    private var currentFrame: [Int16] = []
    private var queuedFrames: [String] = []

    func start() async throws {
        let startGeneration = try currentGenerationForStart()

        let session = AVAudioSession.sharedInstance()
        let granted: Bool
        switch session.recordPermission {
        case .granted:
            granted = true
        case .denied:
            granted = false
        case .undetermined:
            granted = await withCheckedContinuation { continuation in
                session.requestRecordPermission { continuation.resume(returning: $0) }
            }
        @unknown default:
            granted = false
        }
        guard granted else { throw ChatSpeechCaptureError.microphoneDenied }

        guard !wasCancelled(since: startGeneration) else {
            throw ChatSpeechCaptureError.captureFailed("Dictation was cancelled.")
        }

        originalCategory = session.category
        originalMode = session.mode
        originalOptions = session.categoryOptions
        do {
            try session.setCategory(
                .playAndRecord, mode: .measurement,
                options: [.defaultToSpeaker, .allowBluetooth, .duckOthers])
            audioSessionConfigured = true
            try session.setActive(true)
            sessionActivated = true

            let input = engine.inputNode
            let format = input.outputFormat(forBus: 0)
            guard format.sampleRate > 0, format.channelCount > 0,
                format.commonFormat == .pcmFormatFloat32
            else { throw ChatSpeechCaptureError.unsupportedInput }

            lock.lock()
            sourceRate = format.sampleRate
            resampleStep = format.sampleRate / Self.sampleRate
            resamplePosition = 0
            previousSample = 0
            currentFrame.removeAll(keepingCapacity: true)
            queuedFrames.removeAll(keepingCapacity: true)
            currentFrame.reserveCapacity(Self.frameSampleCount)
            inputNode = input
            running = true
            lock.unlock()

            input.installTap(onBus: 0, bufferSize: 1_024, format: format) { [weak self] buffer, _ in
                self?.append(buffer)
            }
            engine.prepare()
            try engine.start()
        } catch {
            stop()
            if let captureError = error as? ChatSpeechCaptureError { throw captureError }
            throw ChatSpeechCaptureError.captureFailed(error.localizedDescription)
        }
    }

    /// Stops capture and queues the final short frame, if present.
    func stop() {
        lock.lock()
        generation += 1
        let node = inputNode
        inputNode = nil
        let wasRunning = running
        running = false
        if wasRunning, !currentFrame.isEmpty {
            queuedFrames.append(Self.encode(currentFrame))
        }
        currentFrame.removeAll(keepingCapacity: true)
        lock.unlock()

        if wasRunning {
            node?.removeTap(onBus: 0)
            engine.stop()
        }
        restoreAudioSession()
    }

    func drainFrames() -> [String] {
        lock.lock()
        defer { lock.unlock() }
        let frames = queuedFrames
        queuedFrames.removeAll(keepingCapacity: true)
        return frames
    }

    private func append(_ buffer: AVAudioPCMBuffer) {
        guard let channels = buffer.floatChannelData else { return }
        let length = Int(buffer.frameLength)
        guard length > 0 else { return }

        lock.lock()
        defer { lock.unlock() }
        guard running, sourceRate > 0 else { return }

        let channelCount = Int(buffer.format.channelCount)
        var mono = [Float](repeating: 0, count: length)
        for index in 0..<length {
            var total: Float = 0
            for channel in 0..<channelCount { total += channels[channel][index] }
            mono[index] = total / Float(channelCount)
        }

        var position = resamplePosition
        while position < Double(length - 1) {
            let index = Int(floor(position))
            let fraction = Float(position - Double(index))
            let start = index < 0 ? previousSample : mono[index]
            let end = mono[index + 1]
            let sample = start + (end - start) * fraction
            appendResampled(sample)
            position += resampleStep
        }
        resamplePosition = position - Double(length)
        previousSample = mono[length - 1]
    }

    private func appendResampled(_ sample: Float) {
        let bounded = max(-1, min(1, sample.isFinite ? sample : 0))
        let value = bounded < 0 ? bounded * 32_768 : bounded * 32_767
        currentFrame.append(Int16(value))
        if currentFrame.count == Self.frameSampleCount {
            queuedFrames.append(Self.encode(currentFrame))
            currentFrame.removeAll(keepingCapacity: true)
        }
    }

    private static func encode(_ samples: [Int16]) -> String {
        var bytes = Data(capacity: samples.count * MemoryLayout<Int16>.size)
        for sample in samples {
            let bits = UInt16(bitPattern: sample)
            bytes.append(UInt8(truncatingIfNeeded: bits))
            bytes.append(UInt8(truncatingIfNeeded: bits >> 8))
        }
        return bytes.base64EncodedString()
    }

    private func restoreAudioSession() {
        guard audioSessionConfigured || sessionActivated else { return }
        let session = AVAudioSession.sharedInstance()
        if sessionActivated { try? session.setActive(false, options: .notifyOthersOnDeactivation) }
        if let originalCategory, let originalMode {
            try? session.setCategory(originalCategory, mode: originalMode, options: originalOptions)
        }
        audioSessionConfigured = false
        sessionActivated = false
    }

    private func currentGenerationForStart() throws -> Int {
        lock.lock()
        defer { lock.unlock() }
        guard !running else {
            throw ChatSpeechCaptureError.captureFailed("Microphone capture is already active.")
        }
        return generation
    }

    private func wasCancelled(since startGeneration: Int) -> Bool {
        lock.lock()
        defer { lock.unlock() }
        return generation != startGeneration
    }
}
#endif
