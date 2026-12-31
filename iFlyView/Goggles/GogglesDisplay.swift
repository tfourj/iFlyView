import Foundation

/// The phone's side of a connection to PC Display on the goggles, through the iFlyView mod. For any thread.
final class GogglesDisplay {
    static let width = 1920, height = 1080

    struct Failure: LocalizedError {
        let errorDescription: String?
        init(_ text: String) { errorDescription = text }
    }

    private let relay: GogglesRelay
    private let lock = NSLock()
    private var counts = RelayStats()
    private var hasAnswered = false
    private var isReady = false
    private var failure: String?
    private var needsKeyframe = false
    private var shown = 0
    private var delay = 0.05
    private let clock = ContinuousClock()
    private var openedAt = ContinuousClock.now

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
    /// Bytes that wait for the cable.
    var backlog: Int { relay.backlog }
    /// Microseconds since the connection started.
    var now: UInt64 {
        let (seconds, attoseconds) = (clock.now - lock.withLock { openedAt }).components
        return UInt64(seconds) * 1_000_000 + UInt64(attoseconds / 1_000_000_000_000)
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

    func sendProbe(_ data: [UInt8]) { relay.send(data, .probe) }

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
        lock.withLock { hasAnswered = true }
        if flags.contains(.stats) {
            if let new = RelayStats(data) { lock.withLock { counts = new } }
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
