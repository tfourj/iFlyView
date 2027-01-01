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

    /// Has the sound, and the picture for the phone's screen.
    let phone = AVPlayer()
    /// Has the picture instead of `phone` while `showsPreview`.
    let preview = PicturePreview()
    @Published private(set) var showsPreview = false
    /// Called after a playback, when the audio session is free again.
    var onClose: () -> Void = {}

    private let display: GogglesDisplay
    private var task: Task<Void, Never>?
    private var url: URL?
    private var bitrate = 0
    private var observers: Set<AnyCancellable> = []
    private var seeks = 0
    private var openings = 0

    // Set on the main thread, read by the task.
    private let lock = NSLock()
    private var seekTarget: Double?
    private var isPhoneSeeking = false

    init(display: GogglesDisplay) {
        self.display = display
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
        bitrate = megabits * 1_000_000
        position = 0
        duration = 0
        isOpen = true
        openings += 1
        showsPreview = false
        preview.clear()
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
        task = display.run { display in
            try await CableTest.run(on: display, progress: self.showTest)
        } finished: { text in
            self.isTesting = false
            self.testResult = text ?? "Stopped"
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
        let wanted = bitrate, position = position, opening = openings
        task = display.run { display in
            let size = CGSize(width: GogglesDisplay.width, height: GogglesDisplay.height)
            let file = try await VideoFile(url: url, size: size)
            try display.open()
            try await display.prepareForVideo()
            let bitrate = try await display.usableBitrate(wanted)
            let standard = GogglesDisplay.standardRate
            let isFast = file.rate > Double(standard) + 1 && bitrate == wanted
            let maxRate = isFast ? try await display.usableFrameRate() : standard
            AppLog.write("Sending up to \(maxRate) fps at \(bitrate / 1_000_000) Mbit/s")
            let usesPreview = file.rate > Double(standard) + 1
            if usesPreview { try await self.waitUntilReady(item) }
            await MainActor.run {
                guard self.isOpen, self.phone.currentItem === item else { return }
                if usesPreview {
                    for track in item.tracks where track.assetTrack?.mediaType == .video { track.isEnabled = false }
                    self.showsPreview = true
                }
                self.duration = file.duration
                self.phase = .ready
                self.seek(to: position, thenPlays: true)
            }
            return try await self.stream(file, clock: item, bitrate: bitrate, maxRate: maxRate,
                                         preview: usesPreview ? self.preview : nil)
        } finished: { text in
            guard self.isOpen, opening == self.openings else { return }
            guard let text else { return self.close() }     // something else is on the goggles now
            self.phone.pause()
            self.phase = .failed(text)
        }
    }

    /// An item has no tracks before.
    private func waitUntilReady(_ item: AVPlayerItem) async throws {
        for _ in 0..<250 where item.status == .unknown { try await Task.sleep(for: .milliseconds(20)) }
    }

    /// Sends pictures until the task is cancelled or the connection ends.
    private func stream(_ file: VideoFile, clock item: AVPlayerItem, bitrate: Int,
                        maxRate: Int, preview: PicturePreview?) async throws -> String {
        let display = display, standardRate = GogglesDisplay.standardRate
        guard let encoder = FrameEncoder(width: GogglesDisplay.width, height: GogglesDisplay.height, bitrate: bitrate,
                                         frameRate: maxRate > standardRate ? maxRate : nil,
                                         emit: { display.send($0, pts: $1, isKeyframe: $2) })
        else { throw GogglesDisplay.Failure("No video encoder") }

        let backlogLimit = GogglesDisplay.backlogLimit(bitrate)
        var maxRate = maxRate
        var reader: VideoFileReader?
        var next: VideoFileReader.Frame?
        var held: CVPixelBuffer?            // on the goggles now
        var isFresh = false                 // `held` was sent once, after seeking
        var lastSent: UInt64 = 0
        var log = DisplayProgress(skipped: 0)

        func send(_ picture: CVPixelBuffer, isKeyframe: Bool = false) {
            let isRequested = display.takeKeyframeRequest()
            lastSent = max(lastSent + 1, display.now)
            encoder.encode(picture, time: CMTime(value: Int64(lastSent), timescale: 1_000_000),
                           forcesKeyframe: isKeyframe || isRequested)
            preview?.show(picture)
            held = picture
        }
        func jump(to target: Double) throws {
            next = nil
            reader = try file.reader(from: target, maxRate: maxRate)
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
            if early < -0.5, maxRate > standardRate {
                AppLog.write("The phone can't keep up with \(maxRate) fps, using \(standardRate)")
                maxRate = standardRate
                try jump(to: clock + 0.3)
                log.skip()
                continue
            }
            if early < -1 {                 // too slow a file to catch up picture by picture
                try jump(to: clock + 0.3)
                log.skip()
                continue
            }
            // A phone that is always late still shows some pictures.
            let isLate = early < -0.1 && display.now - lastSent < 250_000
            if isLate || display.backlog > backlogLimit { log.skip() } else { send(frame.picture) }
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
}
