import Foundation

/// The bitrate of what is sent to the goggles, in Mbit/s. The cable takes about 15 with small messages, and more than 60
/// with large ones.
enum StreamBitrate {
    static let key = "playerMegabits"
    static let choices = [4, 8, 12, 20, 30, 50]
    /// The most with small messages.
    static let smallLimit = 12
    static let standard = 20

    static var current: Int {
        let stored = UserDefaults.standard.integer(forKey: key)
        return stored == 0 ? standard : min(stored, choices.last!)
    }
}

/// The phone's side of a connection to PC Display on the goggles, through the iFlyView mod. For any thread.
final class GogglesDisplay {
    static let width = 1920, height = 1080
    /// Pictures a second that all goggles show.
    static let standardRate = 60

    struct Failure: LocalizedError {
        let errorDescription: String?
        init(_ text: String) { errorDescription = text }
    }

    private let relay: GogglesRelay
    private let lock = NSLock()
    private var counts = RelayStats()
    private var hasAnswered = false
    private var answeredAt: ContinuousClock.Instant?
    private var isReady = false
    private var failure: String?
    private var needsKeyframe = false
    private var shown = 0
    private var delay = 0.05
    private let clock = ContinuousClock()
    private var openedAt = ContinuousClock.now
    private var task: Task<Void, Never>?       // only used on the main thread
    private var running = 0                    // this too

    init(relay: GogglesRelay) {
        self.relay = relay
        relay.onRecord = { [weak self] in self?.handle($0, $1) }
        // A playback doesn't go on in another USB session.
        relay.onOpen = { [weak self] _ in self?.fail("The USB connection was interrupted") }
    }

    /// What the mod has counted.
    var stats: RelayStats { lock.withLock { counts } }
    var framesShown: Int { lock.withLock { shown } }
    /// Seconds from encoding a picture until the goggles have it on screen.
    var latency: Double { lock.withLock { delay } }
    /// When the mod last sent something.
    var lastAnswer: ContinuousClock.Instant? { lock.withLock { answeredAt } }
    /// Whether something is being sent to the goggles. Use from the main thread.
    var isBusy: Bool { running > 0 }
    /// Bytes that wait for the cable.
    var backlog: Int { relay.backlog }
    /// Microseconds since the connection started.
    var now: UInt64 {
        let (seconds, attoseconds) = (clock.now - lock.withLock { openedAt }).components
        return UInt64(seconds) * 1_000_000 + UInt64(attoseconds / 1_000_000_000_000)
    }

    /// What the cable takes in a quarter of a second. More than that waiting means it can't keep up.
    static func backlogLimit(_ bitrate: Int) -> Int { max(150_000, bitrate / 32) }

    /// Does one thing at a time with the goggles: ends the one before. Call from the main thread, where `finished` gets
    /// the result or the error as text, nil if it was cancelled.
    func run(_ work: @escaping (GogglesDisplay) async throws -> String,
             finished: @escaping (String?) -> Void) -> Task<Void, Never> {
        let previous = task
        previous?.cancel()
        running += 1
        let new = Task.detached(priority: .userInitiated) {
            await previous?.value
            let text = await self.result(of: work)
            self.close()
            AppLog.write("Goggles: \((text ?? "Stopped").replacingOccurrences(of: "\n", with: ", "))")
            await MainActor.run {
                self.running -= 1
                finished(text)
            }
        }
        task = new
        return new
    }

    private func result(of work: (GogglesDisplay) async throws -> String) async -> String? {
        do { return try await work(self) } catch {
            return error is CancellationError || Task.isCancelled ? nil : error.localizedDescription
        }
    }

    // MARK: Connection

    /// Starts over with the mod.
    func open() throws {
        guard relay.isOpen else { throw Failure("Connect the goggles over USB first") }
        relay.restart()
        lock.withLock {
            counts = RelayStats()
            hasAnswered = false
            isReady = false
            failure = nil
            needsKeyframe = false
            shown = 0
            openedAt = clock.now
        }
    }

    /// Gets PC Display ready for video.
    func prepareForVideo() async throws {
        try await wait(for: { hasAnswered }, asking: ping, otherwise: Self.noAnswer)
        try await wait(for: { isReady }, asking: { relay.send(PlayerMessages.configure(id: 1)) },
                       otherwise: "PC Display did not answer")
    }

    /// The bitrate to use, in bit/s: lower than `wanted` if that needs large messages and they don't get through.
    func usableBitrate(_ wanted: Int) async throws -> Int {
        let limit = StreamBitrate.smallLimit * 1_000_000
        guard wanted > limit else { return wanted }
        if try await waitForLargeMessages() { return wanted }
        AppLog.write("Large messages don't get through, using \(StreamBitrate.smallLimit) Mbit/s")
        return limit
    }

    /// The most pictures a second to send: 100 to the Goggles 3, 60 to others or with small messages.
    func usableFrameRate() async throws -> Int {
        try await waitForLargeMessages() ? max(Self.standardRate, stats.refreshRate) : Self.standardRate
    }

    private func waitForLargeMessages() async throws -> Bool {
        for attempt in 0..<20 {
            if stats.takesLargeMessages { return true }
            if attempt % 6 == 0 { ping() }          // the mod only sends its counts when they changed
            try await Task.sleep(for: .milliseconds(100))
            try check()
        }
        return false
    }

    /// Drops what is still queued. The mod ends PC Display's connection when it hears of a new session.
    func close() {
        relay.restart()
        relay.send([], .probe)
    }

    func check() throws {
        try Task.checkCancellation()
        if let failure = lock.withLock({ failure }) { throw Failure(failure) }
    }

    func checkAnswered() throws {
        if !lock.withLock({ hasAnswered }) { throw Failure(Self.noAnswer) }
    }

    private static let noAnswer = "No answer. Start iFlyView on the goggles, under Mods."

    /// Asks until `isDone`, and fails after a while.
    private func wait(for isDone: () -> Bool, asking: () -> Void, otherwise text: String) async throws {
        for attempt in 0..<50 {
            if attempt % 10 == 0 { asking() }
            try await Task.sleep(for: .milliseconds(100))
            try check()
            if lock.withLock(isDone) { return }
        }
        throw Failure(text)
    }

    // MARK: Messages

    /// PC Display ends a connection after 5 s of silence.
    func ping() { relay.send(PlayerMessages.ping(max(1, now))) }

    /// `pts` is the time of `now` when the picture was encoded.
    func send(_ unit: [UInt8], pts: UInt64, isKeyframe: Bool) {
        relay.send(PlayerMessages.video(unit, pts: pts, isKeyframe: isKeyframe),
                   isKeyframe ? [.video, .keyframe] : .video)
    }

    /// Sends the data as one message.
    func sendProbe(_ data: [UInt8]) { relay.send(data, .probe, chunkSize: data.count) }

    /// Has the mod send its counts, which shows that it runs. Leaves PC Display alone. Call from the main thread.
    func askMod() { if !isBusy { relay.send([], .probe) } }

    func forgetAnswer() { lock.withLock { answeredAt = nil } }

    /// Whether the goggles asked for a keyframe since the last call.
    func takeKeyframeRequest() -> Bool {
        lock.withLock {
            defer { needsKeyframe = false }
            return needsKeyframe
        }
    }

    private func fail(_ text: String) {
        lock.withLock { if failure == nil { failure = text } }
    }

    private func handle(_ flags: RelayFormat.Flags, _ data: [UInt8]) {
        lock.withLock {
            hasAnswered = true
            answeredAt = .now
        }
        if flags.contains(.stats) {
            guard let new = RelayStats(data) else { return }
            let isFirst = lock.withLock {
                defer { counts = new }
                return new.takesLargeMessages && !counts.takesLargeMessages
            }
            if isFirst {
                relay.useLargeMessages()
                AppLog.write("Large messages get through")
            }
        } else if flags.contains(.needsKeyframe) {
            lock.withLock { needsKeyframe = true }
        } else if flags.contains(.closed) {
            fail("The goggles ended the playback")
        } else {
            handle(PlayerMessages.answer(data))
        }
    }

    private func handle(_ answer: PlayerMessages.Answer?) {
        switch answer {
        case .info(let version, let width, let height):
            AppLog.write("PC Display protocol \(version), panel \(width)x\(height)")
            if version != PlayerMessages.version || width != Self.width || height != Self.height {
                fail("This version of PC Display is not supported")
            }
        case .configured(let status):
            if status == 0 { lock.withLock { isReady = true } } else { fail("PC Display refused the video (\(status))") }
        case .shown(let pts, _):
            let now = now
            lock.withLock {
                shown += 1
                guard now > pts else { return }
                delay += (min(0.25, Double(now - pts) / 1_000_000) - delay) * 0.05
            }
        case .needsKeyframe: lock.withLock { needsKeyframe = true }
        case .log(let line): AppLog.write("PC Display: \(line)")
        case .other, nil: break
        }
    }
}

/// Once a second, what the goggles got.
struct DisplayProgress {
    /// Pictures the sender left out itself, nil if it doesn't know.
    private var skipped: Int?
    private var second: UInt64 = 0
    private var last = (time: UInt64(0), shown: 0, bytes: 0)

    init(skipped: Int? = nil) { self.skipped = skipped }

    mutating func skip() { skipped = (skipped ?? 0) + 1 }

    mutating func update(_ display: GogglesDisplay) -> String? {
        let now = display.now
        guard now / 1_000_000 > second else { return nil }
        second = now / 1_000_000
        let shown = display.framesShown, counts = display.stats
        let seconds = Double(now - last.time) / 1_000_000
        let rate = Double(max(0, counts.bytes - last.bytes)) * 8 / 1_000_000 / seconds
        var text = String(format: "%.0f fps, %.1f Mbit/s, %.0f ms\n", Double(shown - last.shown) / seconds, rate,
                          display.latency * 1000)
        if let skipped { text += "\(skipped) skipped, " }
        text += "\(counts.lost) lost, \(display.backlog / 1000) KB waiting"
        last = (now, shown, counts.bytes)
        if second % 5 == 0 { AppLog.write("Goggles: \(text.replacingOccurrences(of: "\n", with: ", "))") }
        return text
    }
}
