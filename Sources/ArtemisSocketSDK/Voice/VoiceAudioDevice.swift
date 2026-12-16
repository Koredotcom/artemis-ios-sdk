import Foundation

/// Microphone and speaker for a voice call.
///
/// The Socket SDK carries the voice protocol; the host app (for example ArtemisUISDK) supplies the
/// device audio. Capture and playback run at the same time, so implementations should cancel the
/// speaker's echo from the microphone signal (on iOS, `.voiceChat` mode with voice processing).
///
/// `VoiceClient` calls `startPlayback` and then `startCapture`. Reply audio can be passed to
/// `enqueuePlayback` as soon as `startPlayback` is called, so queue it if playback is not ready yet.
@MainActor public protocol VoiceAudioDevice: AnyObject {
    /// Ask for microphone access. Returns false when it is denied.
    func requestMicrophonePermission() async -> Bool

    /// Start the microphone. `onAudio` receives raw PCM16 little-endian mono frames at
    /// `sampleRate` Hz, about 85 to 100 ms each, on the main actor.
    func startCapture(sampleRate: Int, onAudio: @escaping @MainActor (Data) -> Void) async throws

    func stopCapture() throws

    /// Prepare playback of PCM16 little-endian mono audio at `sampleRate` Hz.
    /// `onSpeakingChange` reports when queued audio starts and finishes playing.
    /// `onInterrupted` reports that the system stopped playback (for example a phone call took the audio).
    func startPlayback(
        sampleRate: Int, onSpeakingChange: @escaping @MainActor (Bool) -> Void,
        onInterrupted: (@MainActor () -> Void)?
    ) async throws

    func enqueuePlayback(_ pcm16: Data)

    /// Drop queued audio and stop playing now (barge-in).
    func interruptPlayback()

    func stopPlayback() throws
}
