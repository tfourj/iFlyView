import AVFoundation

/// The audio session of a playback. Sounds even when the phone is muted, and pauses other apps' music.
enum PlaybackAudio {
    private static let queue = DispatchQueue(label: "playback audio")   // it can block for a moment

    static func start() {
        change {
            try $0.setCategory(.playback, mode: .moviePlayback)
            try $0.setActive(true)
        }
    }

    /// Lets other apps go on, then calls `done` on the main thread.
    static func stop(done: @escaping () -> Void) {
        change { try $0.setActive(false, options: .notifyOthersOnDeactivation) }
        queue.async { DispatchQueue.main.async(execute: done) }
    }

    private static func change(_ work: @escaping (AVAudioSession) throws -> Void) {
        queue.async {
            do { try work(.sharedInstance()) } catch {
                AppLog.write("Playback audio session: \(error.localizedDescription)")
            }
        }
    }
}
