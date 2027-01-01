import Foundation

/// Measures how much the USB connection takes: sends messages at rising rates and compares what the mod counted. Then
/// does the same with larger messages, if those get through.
enum CableTest {
    private static let seconds = 3

    static func run(on display: GogglesDisplay, progress: (String) -> Void) async throws -> String {
        var lines: [String] = []
        for (size, rates) in [(RelayFormat.chunkSize, [8, 12, 16, 24]), (3700, [16, 32, 64, 96]),
                              (RelayFormat.largeChunkSize, [16, 32, 64, 96])] {
            for megabits in rates {
                let name = String(format: "%.0f KB at %d Mbit/s", Double(size) / 1000, megabits)
                progress((lines + ["\(name): testing"]).joined(separator: "\n"))
                let (result, isLimit) = try await measure(display, size: size, megabits: megabits)
                lines.append("\(name): \(result)")
                AppLog.write("Speed test: \(lines.last!)")
                if isLimit { break }
            }
            if !display.stats.takesLargeMessages {
                lines.append("Larger messages don't get through")
                AppLog.write("Speed test: \(lines.last!)")
                break
            }
        }
        return lines.joined(separator: "\n")
    }

    /// The result as text, and whether a higher rate makes no sense.
    private static func measure(_ display: GogglesDisplay, size: Int, megabits: Int) async throws -> (String, Bool) {
        try display.open()
        let probe = [UInt8](repeating: 0xA5, count: size)
        let total = megabits * 1_000_000 / 8 / size * seconds
        let ticks = seconds * 100
        let clock = ContinuousClock(), start = clock.now
        for tick in 0..<ticks {
            try await clock.sleep(until: start + .milliseconds(tick * 10), tolerance: .zero)
            try display.check()
            if tick == 100 { try display.checkAnswered() }
            for _ in (total * tick / ticks)..<(total * (tick + 1) / ticks) { display.sendProbe(probe) }
        }
        while display.backlog > 0, clock.now - start < .seconds(10) {
            try await Task.sleep(for: .milliseconds(10))
            try display.check()
        }
        if display.backlog > 0 { return ("too fast for the cable", true) }
        let elapsed = (clock.now - start).components
        try await Task.sleep(for: .milliseconds(1200))              // for the last count
        let arrived = display.stats.records
        let took = Double(elapsed.seconds) + Double(elapsed.attoseconds) / 1e18
        let rate = Double(total * size) * 8 / 1_000_000 / took
        let text = String(format: "%d of %d lost, sent at %.1f", total - arrived, total, rate)
        return (text, arrived < total / 2 || rate < Double(megabits) * 0.9)
    }
}
