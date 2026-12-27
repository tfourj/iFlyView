import Combine
import Foundation

/// What the stats overlay shows.
struct VideoStats {
    static let historyLength = 60

    var size = ""
    var profile = ""
    var decoder = ""
    var fps = 0.0
    var megabits = 0.0
    /// The longest wait between two frames, in milliseconds.
    var gap = 0.0
    /// Average, in milliseconds. Only known with VideoToolbox.
    var decodeTime: Double?
    var keyframeAge: Double?
    var frames = 0
    var dropped: Int?
    /// Share of Wi-Fi packets that were lost, and that arrived twice, in percent.
    var packets: (lost: Double, repeated: Double)?
    var errors = 0
    var megabitsHistory: [Double] = []
    var gapHistory: [Double] = []
    var decodeHistory: [Double] = []
}

/// Published apart from VideoSink, so that only the overlay redraws.
final class StatsFeed: ObservableObject {
    @Published var stats = VideoStats()
}

/// Measures the stream. Use from one queue only. Times are in seconds.
struct StatsMeter {
    static let period = 0.5

    private(set) var stats = VideoStats()
    private var periodStart: Double?
    private var lastFrame: Double?
    private var lastKeyframe: Double?
    private var bytes = 0
    private var frames = 0
    private var longestGap = 0.0
    private var decodeTimes: [Double] = []

    mutating func setFormat(width: Int32, height: Int32, sps: [UInt8]) {
        stats.size = "\(width)x\(height)"
        guard sps.count > 3 else { return }
        let names: [UInt8: String] = [66: "Baseline", 77: "Main", 100: "High"]
        stats.profile = "H.264 \(names[sps[1]] ?? "profile \(sps[1])") \(Double(sps[3]) / 10)"
    }

    mutating func setDecoder(_ name: String) {
        stats.decoder = name
        stats.decodeTime = nil
        stats.decodeHistory = []
        decodeTimes = []
    }

    mutating func decoded(in time: Double) { decodeTimes.append(time * 1000) }
    mutating func failed() { stats.errors += 1 }
    mutating func setPackets(lost: Double, repeated: Double) { stats.packets = (lost, repeated) }
    mutating func setDropped(_ count: Int) { stats.dropped = count }

    /// Returns true when a period has ended and the stats are new.
    mutating func arrived(size: Int, isKeyframe: Bool, at time: Double) -> Bool {
        if let lastFrame { longestGap = max(longestGap, (time - lastFrame) * 1000) }
        lastFrame = time
        if isKeyframe { lastKeyframe = time }
        stats.frames += 1
        frames += 1
        bytes += size

        guard let start = periodStart else {
            periodStart = time
            frames = 0
            bytes = 0
            return false
        }
        let elapsed = time - start
        guard elapsed >= Self.period else { return false }

        stats.fps = Double(frames) / elapsed
        stats.megabits = Double(bytes) * 8 / elapsed / 1_000_000
        stats.gap = longestGap
        stats.keyframeAge = lastKeyframe.map { time - $0 }
        Self.add(stats.megabits, to: &stats.megabitsHistory)
        Self.add(longestGap, to: &stats.gapHistory)
        if !decodeTimes.isEmpty {
            let average = decodeTimes.reduce(0, +) / Double(decodeTimes.count)
            stats.decodeTime = average
            Self.add(average, to: &stats.decodeHistory)
        }
        periodStart = time
        frames = 0
        bytes = 0
        longestGap = 0
        decodeTimes = []
        return true
    }

    private static func add(_ value: Double, to history: inout [Double]) {
        history.append(value)
        if history.count > VideoStats.historyLength { history.removeFirst() }
    }
}
