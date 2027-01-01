import AVFoundation

/// Plays silence, which lets the app go on in the background while the screen is shared. Doesn't disturb other sound.
final class SilentAudio {
    private var player: AVAudioPlayer?
    private var observer: NSObjectProtocol?

    func start() {
        guard player == nil else { return }
        player = try? AVAudioPlayer(data: Self.silence)
        player?.numberOfLoops = -1
        play()
        // A call stops it.
        observer = NotificationCenter.default.addObserver(
            forName: AVAudioSession.interruptionNotification, object: nil, queue: .main
        ) { [weak self] note in
            let type = note.userInfo?[AVAudioSessionInterruptionTypeKey] as? UInt
            if type == AVAudioSession.InterruptionType.ended.rawValue { self?.play() }
        }
    }

    func stop() {
        player?.stop()
        player = nil
        observer.map(NotificationCenter.default.removeObserver)
        observer = nil
    }

    /// Goes on after something else gave up the audio session.
    func resume() { if player != nil { play() } }

    private func play() {
        do {
            let session = AVAudioSession.sharedInstance()
            try session.setCategory(.playback, options: .mixWithOthers)
            try session.setActive(true)
        } catch {
            AppLog.write("Silent audio: \(error.localizedDescription)")
        }
        if player?.play() != true { AppLog.write("Silent audio doesn't play") }
    }

    /// One second as a WAV file: 8 kHz, 16 bits, mono.
    private static let silence: Data = {
        func number(_ value: UInt32, _ size: Int) -> [UInt8] {
            (0..<size).map { UInt8(truncatingIfNeeded: value >> (8 * UInt32($0))) }
        }
        var wav = Array("RIFF".utf8) + number(36 + 16_000, 4) + Array("WAVEfmt ".utf8)
        wav += number(16, 4) + number(1, 2) + number(1, 2) + number(8000, 4) + number(16_000, 4)
        wav += number(2, 2) + number(16, 2) + Array("data".utf8) + number(16_000, 4)
        return Data(wav + [UInt8](repeating: 0, count: 16_000))
    }()
}
