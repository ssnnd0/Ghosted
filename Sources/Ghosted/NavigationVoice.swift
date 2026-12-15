// Spoken turn instructions. iOS-only.

#if os(iOS)
import AVFoundation
import Foundation
import GhostedCore

/// Speaks navigation prompts over whatever is playing, then lets the other audio come back.
///
/// Camera alerts in `ProximityAlertManager` keep their own synthesizer; this one is for
/// directions, so a late camera warning never cuts a turn instruction off mid-sentence.
@MainActor
final class NavigationVoice: NSObject, AVSpeechSynthesizerDelegate {
    var enabled = true

    private let synthesizer = AVSpeechSynthesizer()
    private var pending = 0

    override init() {
        super.init()
        synthesizer.delegate = self
    }

    func speak(_ text: String) {
        guard enabled, !text.isEmpty else { return }
        if managesSession {
            let session = AVAudioSession.sharedInstance()
            // Lower music and podcasts while talking; failure here only means no ducking.
            try? session.setCategory(.playback, mode: .voicePrompt,
                                     options: [.duckOthers, .interruptSpokenAudioAndMixWithOthers])
            try? session.setActive(true)
        }
        pending += 1
        let utterance = AVSpeechUtterance(string: text)
        utterance.voice = AVSpeechSynthesisVoice(language: Locale.current.identifier.replacingOccurrences(of: "_", with: "-"))
        synthesizer.speak(utterance)
    }

    func stop() {
        synthesizer.stopSpeaking(at: .immediate)
        pending = 0
        release()
    }

    private func spoke() {
        pending = max(0, pending - 1)
        if pending == 0 { release() }
    }

    /// While a simulated drive runs, BackgroundKeepAlive owns the audio session (its silent
    /// audio keeps spoofing alive in the background). Changing or deactivating it from here
    /// would stop that, so speech then just plays through the session as it is.
    private var managesSession: Bool { !AppModel.shared.session.isStreaming }

    private func release() {
        guard managesSession else { return }
        // Fails harmlessly when the keep-alive engine is still using the session.
        try? AVAudioSession.sharedInstance().setActive(false, options: .notifyOthersOnDeactivation)
    }

    nonisolated func speechSynthesizer(_ synthesizer: AVSpeechSynthesizer, didFinish utterance: AVSpeechUtterance) {
        Task { @MainActor [weak self] in self?.spoke() }
    }

    nonisolated func speechSynthesizer(_ synthesizer: AVSpeechSynthesizer, didCancel utterance: AVSpeechUtterance) {
        Task { @MainActor [weak self] in self?.spoke() }
    }
}
#endif
