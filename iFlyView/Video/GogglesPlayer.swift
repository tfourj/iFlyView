import AVFoundation
import Combine

/// Plays videos on the goggles over USB, with the sound on the phone. Needs the iFlyView mod on the goggles.
/// The phone plays the file too, and its clock says when each picture goes out. Call from the main thread.
final class GogglesPlayer: ObservableObject {
    enum Phase: Equatable { case connecting, ready, failed(String) }

    @Published private(set) var isOpen = false
    @Published private(set) var phase = Phase.connecting
    @Published private(set) var isPlaying = false
    /// Seconds.
    @Published private(set) var position = 0.0
    @Published private(set) var duration = 0.0
    @Published private(set) var stats = ""

    @Published private(set) var isTesting = false
    @Published private(set) var testResult = ""

    /// Mbit/s. The cable takes about 15.
    static let bitrates = [4, 8, 12]

    /// Has the sound, and the picture for the phone's screen.
    let phone = AVPlayer()
    /// Called after a playback, when the audio session is free again.
    var onClose: () -> Void = {}

    private let display: GogglesDisplay
    private var task: Task<Void, Never>?
    private var url: URL?
    private var bitrate = 0
    private var observers: Set<AnyCancellable> = []
    private var seeks = 0

    // Set on the main thread, read by the task.
    private let lock = NSLock()
    private var seekTarget: Double?
    private var isPhoneSeeking = false

    init(relay: GogglesRelay) {
        display = GogglesDisplay(relay: relay)
        phone.allowsExternalPlayback = false
        phone.publisher(for: \.timeControlStatus)
            .receive(on: DispatchQueue.main)
            .sink { [weak self] in self?.isPlaying = $0 != .paused }
            .store(in: &observers)
        phone.addPeriodicTimeObserver(forInterval: CMTime(value: 1, timescale: 4), queue: .main) { [weak self] time in
            guard let self, isOpen, !lock.withLock({ self.isPhoneSeeking }) else { return }
            position = min(max(0, time.seconds), duration)
        }
    }

    // MARK: Controls

    func open(_ url: URL, megabits: Int) {
        self.url = url
        bitrate = min(megabits, Self.bitrates.last!) * 1_000_000
        position = 0
        duration = 0
        isOpen = true
        PlaybackAudio.start()
        phone.replaceCurrentItem(with: AVPlayerItem(url: url))
        start()
    }

    /// Goes on where a failed playback stopped.
    func retry() {
        guard isOpen, case .failed = phase else { return }
        start()
    }

    func close() {
        guard isOpen else { return }
        isOpen = false
        task?.cancel()
        phone.pause()
        phone.replaceCurrentItem(with: nil)
        PlaybackAudio.stop { [weak self] in self?.onClose() }
    }

    func pause() { phone.pause() }

    func togglePlaying() {
        guard phase == .ready else { return }
        if isPlaying { return phone.pause() }
        if position >= duration - 0.2 { return seek(to: 0, thenPlays: true) }
        phone.play()
    }

    func skip(by seconds: Double) { seek(to: position + seconds) }

    func seek(to seconds: Double, thenPlays: Bool = false) {
        guard isOpen, duration > 0 else { return }
        let target = max(0, min(seconds, duration))
        position = target
        seeks += 1
        let number = seeks
        lock.withLock {
            seekTarget = target
            isPhoneSeeking = true
        }
        Task { @MainActor in
            await phone.seek(to: CMTime(seconds: target, preferredTimescale: 90_000), toleranceBefore: .zero,
                             toleranceAfter: .zero)
            guard number == seeks else { return }
            lock.withLock { isPhoneSeeking = false }
            if thenPlays { phone.play() }
        }
    }

    // MARK: Speed test

    func testSpeed() {
        guard !isTesting, !isOpen else { return }
        isTesting = true
        testResult = ""
        run { display in
            try await CableTest.run(on: display, progress: self.showTest)
        } finished: { text in
            self.isTesting = false
            self.testResult = text
        }
    }

    private func showTest(_ text: String) {
        DispatchQueue.main.async { if self.isTesting { self.testResult = text } }
    }

    func stopTest() { if isTesting { task?.cancel() } }

    // MARK: Playback

    private func start() {
        guard let url, let item = phone.currentItem else { return }
        phase = .connecting
        stats = ""
        let bitrate = bitrate, position = position
        run { display in
            let size = CGSize(width: GogglesDisplay.width, height: GogglesDisplay.height)
            let file = try await VideoFile(url: url, size: size)
            try display.open()
            try await display.prepareForVideo()
            await MainActor.run {
                guard self.isOpen, self.phone.currentItem === item else { return }
                self.duration = file.duration
                self.phase = .ready
                self.seek(to: position, thenPlays: true)
            }
            return try await self.stream(file, clock: item, bitrate: bitrate)
        } finished: { text in
            self.phone.pause()
            self.phase = .failed(text)
        }
    }

    /// Does one thing at a time with the goggles. `finished` isn't called for a playback that was closed.
    private func run(_ work: @escaping (GogglesDisplay) async throws -> String,
                     finished: @escaping (String) -> Void) {
        let previous = task, display = display
        previous?.cancel()
        task = Task.detached(priority: .userInitiated) {
            await previous?.value
            var isCancelled = false
            let text: String
            do { text = try await work(display) } catch {
                isCancelled = error is CancellationError || Task.isCancelled
                text = isCancelled ? "Stopped" : error.localizedDescription
            }
            display.close()
            AppLog.write("Player: \(text.replacingOccurrences(of: "\n", with: ", "))")
            let ended = isCancelled
            await MainActor.run { if !ended || self.isTesting { finished(text) } }
        }
    }

    /// Sends pictures until the task is cancelled or the connection ends.
    private func stream(_ file: VideoFile, clock item: AVPlayerItem, bitrate: Int) async throws -> String {
        let display = display
        guard let encoder = FrameEncoder(width: GogglesDisplay.width, height: GogglesDisplay.height, bitrate: bitrate,
                                         emit: { display.send($0, pts: $1, isKeyframe: $2) })
        else { throw GogglesDisplay.Failure("No video encoder") }

        // What the cable takes in a quarter of a second. More means it can't keep up.
        let backlogLimit = max(150_000, bitrate / 32)
        var reader: VideoFileReader?
        var next: VideoFileReader.Frame?
        var held: CVPixelBuffer?            // on the goggles now
        var isFresh = false                 // `held` was sent once, after seeking
        var lastSent: UInt64 = 0
        var log = Progress()

        func send(_ picture: CVPixelBuffer, isKeyframe: Bool = false) {
            let isRequested = display.takeKeyframeRequest()
            lastSent = max(lastSent + 1, display.now)
            encoder.encode(picture, time: CMTime(value: Int64(lastSent), timescale: 1_000_000),
                           forcesKeyframe: isKeyframe || isRequested)
            held = picture
        }
        func jump(to target: Double) throws {
            next = nil
            reader = try file.reader(from: target)
            next = try reader?.next()
        }

        while true {
            try display.check()
            if let target = takeSeek() {
                try jump(to: target)
                if let frame = next { send(frame.picture, isKeyframe: true) }
                next = try reader?.next()
                isFresh = true
                continue
            }
            if let text = log.update(display) { await MainActor.run { stats = text } }

            guard let frame = next, let clock = runningTime(of: item) else {
                // Paused or at the end. The picture goes out again, in case it or the request for it was lost.
                let wait: UInt64 = isFresh ? 60_000 : 1_000_000
                if let picture = held, display.now - lastSent > wait {
                    isFresh = false
                    send(picture)
                }
                try await Task.sleep(for: .milliseconds(10))
                continue
            }
            let early = frame.time - clock - display.latency
            if early > 0.001 {
                try await Task.sleep(for: .seconds(min(early, 0.02)), tolerance: .zero)
                continue
            }
            if early < -1 {                 // too slow a file to catch up picture by picture
                try jump(to: clock + 0.3)
                log.skipped += 1
                continue
            }
            // A phone that is always late still shows some pictures.
            let isLate = early < -0.1 && display.now - lastSent < 250_000
            if isLate || display.backlog > backlogLimit { log.skipped += 1 } else { send(frame.picture) }
            next = try reader?.next()
        }
    }

    private func takeSeek() -> Double? {
        lock.withLock {
            defer { seekTarget = nil }
            return seekTarget
        }
    }

    /// Where the sound is, nil while it is paused.
    private func runningTime(of item: AVPlayerItem) -> Double? {
        guard !lock.withLock({ isPhoneSeeking }), let timebase = item.timebase, timebase.rate > 0 else { return nil }
        return timebase.time.seconds
    }

    /// Once a second, what the goggles got.
    private struct Progress {
        var skipped = 0
        private var second: UInt64 = 0
        private var last = (time: UInt64(0), shown: 0, bytes: 0)

        mutating func update(_ display: GogglesDisplay) -> String? {
            let now = display.now
            guard now / 1_000_000 > second else { return nil }
            second = now / 1_000_000
            let shown = display.framesShown, counts = display.stats
            let seconds = Double(now - last.time) / 1_000_000
            let rate = Double(max(0, counts.bytes - last.bytes)) * 8 / 1_000_000 / seconds
            let text = String(format: "%.0f fps, %.1f Mbit/s, %.0f ms\n%d skipped, %d lost, %d KB waiting",
                              Double(shown - last.shown) / seconds, rate, display.latency * 1000, skipped, counts.lost,
                              display.backlog / 1000)
            last = (now, shown, counts.bytes)
            if second % 5 == 0 { AppLog.write("Player: \(text.replacingOccurrences(of: "\n", with: ", "))") }
            return text
        }
    }
}
