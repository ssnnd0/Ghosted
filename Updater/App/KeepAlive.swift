import AVFoundation
import UIKit

/// Plays silence so iOS keeps the app running while the user turns the WireGuard tunnel on in the
/// WireGuard app and comes back. Needs `UIBackgroundModes: audio`. Sideload-only.
@MainActor
final class KeepAlive {
    private let engine = AVAudioEngine()
    private let player = AVAudioPlayerNode()
    private var running = false

    func start() {
        guard !running else { return }
        do {
            try AVAudioSession.sharedInstance().setCategory(.playback, options: [.mixWithOthers])
            try AVAudioSession.sharedInstance().setActive(true)
            let format = AVAudioFormat(standardFormatWithSampleRate: 44100, channels: 1)!
            engine.attach(player)
            engine.connect(player, to: engine.mainMixerNode, format: format)
            let buffer = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: 44100)!
            buffer.frameLength = 44100   // zeroed memory is silence
            try engine.start()
            player.scheduleBuffer(buffer, at: nil, options: .loops)
            player.play()
            running = true
        } catch {
            running = false
        }
        UIApplication.shared.isIdleTimerDisabled = true
    }

    func stop() {
        guard running else { return }
        player.stop()
        engine.stop()
        running = false
        UIApplication.shared.isIdleTimerDisabled = false
    }
}
