import AVFoundation
import Combine

/// Plays videos on the goggles over USB, and measures how much the cable takes. Needs the iFlyView mod there.
/// A proof of concept: no sound, no seeking. Call from the main thread.
final class GogglesPlayer: ObservableObject {
    @Published private(set) var isBusy = false
    @Published private(set) var status = ""

    static let bitrates = [4, 8, 12, 16]
    private static let size = CGSize(width: 1920, height: 1080)

    private let relay: GogglesRelay
    private var task: Task<Void, Never>?

    // Written on the session's thread, read by the task.
    private let lock = NSLock()
    private var stats = RelayStats()
    private var hasAnswered = false
    private var isReady = false
    private var isClosed = false
    private var needsKeyframe = false
    private var framesShown = 0
    private var problem: String?

    init(relay: GogglesRelay) {
        self.relay = relay
        relay.onRecord = { [weak self] in self?.handle($0, $1) }
        relay.onOpen = { [weak self] _ in
            guard let self else { return }
            lock.withLock { self.isClosed = true }      // a playback doesn't go on in another USB session
        }
    }

    func stop() { task?.cancel() }

    func play(_ url: URL, megabits: Int) {
        run { try await self.stream(url, bitrate: megabits * 1_000_000) }
    }

    func testSpeed() { run(measure) }

    private struct Failure: LocalizedError {
        let errorDescription: String?
        init(_ text: String) { errorDescription = text }
    }

    private func run(_ work: @escaping () async throws -> String) {
        guard task == nil else { return }
        isBusy = true
        task = Task.detached(priority: .userInitiated) {
            let text = await self.result(of: work)
            self.relay.restart()        // drops what is still queued
            AppLog.write("Player: \(text.replacingOccurrences(of: "\n", with: ", "))")
            await MainActor.run {
                self.status = text
                self.isBusy = false
                self.task = nil
            }
        }
    }

    private func result(of work: () async throws -> String) async -> String {
        do {
            guard relay.isOpen else { throw Failure("Connect the goggles over USB first") }
            return try await work()
        } catch is CancellationError {
            return "Stopped"
        } catch {
            return error.localizedDescription
        }
    }

    private func show(_ text: String) {
        DispatchQueue.main.async { if self.isBusy { self.status = text } }
    }

    private func reset() {
        relay.restart()
        lock.withLock {
            stats = RelayStats()
            hasAnswered = false
            isReady = false
            isClosed = false
            needsKeyframe = false
            framesShown = 0
            problem = nil
        }
    }

    private func handle(_ flags: RelayFormat.Flags, _ data: [UInt8]) {
        lock.withLock {
            hasAnswered = true
            if flags.contains(.stats) {
                if let new = RelayStats(data) { stats = new }
            } else if flags.contains(.needsKeyframe) {
                needsKeyframe = true
            } else if flags.contains(.closed) {
                isClosed = true
            } else {
                switch PlayerMessages.answer(data) {
                case .info(let version, let width, let height):
                    AppLog.write("PC Display protocol \(version), panel \(width)x\(height)")
                    if version != PlayerMessages.version || width != Int(Self.size.width) {
                        problem = "This version of PC Display is not supported"
                    }
                case .configured(let status):
                    if status == 0 { isReady = true } else { problem = "PC Display refused the video (\(status))" }
                case .shown: framesShown += 1
                case .needsKeyframe: needsKeyframe = true
                case .log(let line): AppLog.write("PC Display: \(line)")
                case .other, nil: break
                }
            }
        }
    }

    /// Asks until `isDone`, and fails after a while or when the goggles ended the connection.
    private func wait(for isDone: () -> Bool, asking: () -> Void, otherwise text: String) async throws {
        for attempt in 0..<50 {
            if attempt % 10 == 0 { asking() }
            try await Task.sleep(for: .milliseconds(100))
            try check()
            if lock.withLock(isDone) { return }
        }
        throw Failure(text)
    }

    private func check() throws {
        try Task.checkCancellation()
        let (problem, isClosed) = lock.withLock { (problem, isClosed) }
        if let problem { throw Failure(problem) }
        if isClosed { throw Failure("The goggles ended the playback") }
    }

    private static let noAnswer = "No answer. Start iFlyView on the goggles, under Mods."

    // MARK: Video

    private func stream(_ url: URL, bitrate: Int) async throws -> String {
        let isScoped = url.startAccessingSecurityScopedResource()
        defer { if isScoped { url.stopAccessingSecurityScopedResource() } }
        show("Opening the video")
        let reader = try await VideoFileReader(url: url, size: Self.size)
        reset()
        show("Connecting")
        let relay = relay
        try await wait(for: { hasAnswered }, asking: { relay.send(PlayerMessages.ping(1)) }, otherwise: Self.noAnswer)
        try await wait(for: { isReady }, asking: { relay.send(PlayerMessages.configure(id: 1)) },
                       otherwise: "PC Display did not answer")

        guard let encoder = FrameEncoder(width: Int(Self.size.width), height: Int(Self.size.height), bitrate: bitrate,
                                         emit: { unit, pts, isKeyframe in
            relay.send(PlayerMessages.video(unit, pts: pts, isKeyframe: isKeyframe),
                       isKeyframe ? [.video, .keyframe] : .video)
        }) else { throw Failure("No video encoder") }

        let clock = ContinuousClock(), start = clock.now
        var sent = 0, skipped = 0, seconds = 0, last = (shown: 0, bytes: 0)
        // What the cable takes in a quarter of a second. More means it can't keep up.
        let backlogLimit = max(150_000, bitrate / 32)
        while let (picture, time) = reader.next() {
            try await clock.sleep(until: start + .seconds(time.seconds), tolerance: .zero)
            try check()
            let isLate = clock.now - start - .seconds(time.seconds) > .milliseconds(100)
            if isLate || relay.backlog > backlogLimit {
                skipped += 1
            } else {
                let forcesKeyframe = lock.withLock {
                    defer { needsKeyframe = false }
                    return needsKeyframe
                }
                encoder.encode(picture, time: time, forcesKeyframe: forcesKeyframe)
                sent += 1
            }
            let elapsed = Int((clock.now - start).components.seconds)
            if elapsed > seconds {
                let (shown, stats) = lock.withLock { (framesShown, stats) }
                let rate = Double(stats.bytes - last.bytes) * 8 / 1_000_000 / Double(elapsed - seconds)
                let text = String(format: "%d fps, %.1f Mbit/s\n%d frames skipped, %d lost, %d KB waiting",
                                  (shown - last.shown) / (elapsed - seconds), rate, skipped, stats.lost,
                                  relay.backlog / 1000)
                show(text)
                if elapsed % 5 == 0 { AppLog.write("Player: \(text.replacingOccurrences(of: "\n", with: ", "))") }
                last = (shown, stats.bytes)
                seconds = elapsed
                relay.send(PlayerMessages.ping(UInt64(elapsed)))    // it gives up after 5 s of silence
            }
        }
        encoder.finish()
        try await Task.sleep(for: .milliseconds(700))
        let (shown, lost) = lock.withLock { (framesShown, stats.lost) }
        return "Finished: \(shown) of \(sent) frames shown\n\(skipped) skipped, \(lost) lost"
    }

    // MARK: Speed test

    /// Sends single messages at rising rates and compares what the mod counted.
    private func measure() async throws -> String {
        var lines: [String] = []
        for megabits in [2, 4, 8, 12, 16, 24] {
            reset()
            show((lines + ["\(megabits) Mbit/s: testing"]).joined(separator: "\n"))
            let probe = [UInt8](repeating: 0xA5, count: RelayFormat.chunkSize)
            let total = megabits * 1_000_000 / 8 / probe.count * 3      // 3 seconds
            let clock = ContinuousClock(), start = clock.now
            for tick in 0..<300 {
                try await clock.sleep(until: start + .milliseconds(tick * 10), tolerance: .zero)
                try check()
                if tick == 100, !lock.withLock({ hasAnswered }) { throw Failure(Self.noAnswer) }
                for _ in (total * tick / 300)..<(total * (tick + 1) / 300) { relay.send(probe, .probe) }
            }
            while relay.backlog > 0, clock.now - start < .seconds(10) {
                try await Task.sleep(for: .milliseconds(10))
                try check()
            }
            let isStuck = relay.backlog > 0
            let elapsed = clock.now - start
            try await Task.sleep(for: .milliseconds(1200))              // for the last count
            let arrived = lock.withLock { stats.records }
            let took = Double(elapsed.components.seconds) + Double(elapsed.components.attoseconds) / 1e18
            let line = String(format: "%d Mbit/s: %d of %d lost, sent at %.1f", megabits, total - arrived, total,
                              Double(total * probe.count) * 8 / 1_000_000 / took)
            lines.append(isStuck ? "\(megabits) Mbit/s: too fast for the cable" : line)
            AppLog.write("Speed test: \(lines.last!)")
            if isStuck || arrived < total / 2 { break }
        }
        return lines.joined(separator: "\n")
    }
}
