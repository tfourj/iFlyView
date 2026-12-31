import Foundation

/// Measures how much the USB connection takes: sends messages at rising rates and compares what the mod counted.
enum CableTest {
    static func run(on display: GogglesDisplay, progress: (String) -> Void) async throws -> String {
        var lines: [String] = []
        for megabits in [2, 4, 8, 12, 16, 24] {
            try display.open()
            progress((lines + ["\(megabits) Mbit/s: testing"]).joined(separator: "\n"))
            let probe = [UInt8](repeating: 0xA5, count: RelayFormat.chunkSize)
            let total = megabits * 1_000_000 / 8 / probe.count * 3      // 3 seconds
            let clock = ContinuousClock(), start = clock.now
            for tick in 0..<300 {
                try await clock.sleep(until: start + .milliseconds(tick * 10), tolerance: .zero)
                try display.check()
                if tick == 100 { try display.checkAnswered() }
                for _ in (total * tick / 300)..<(total * (tick + 1) / 300) { display.sendProbe(probe) }
            }
            while display.backlog > 0, clock.now - start < .seconds(10) {
                try await Task.sleep(for: .milliseconds(10))
                try display.check()
            }
            let isStuck = display.backlog > 0
            let elapsed = clock.now - start
            try await Task.sleep(for: .milliseconds(1200))              // for the last count
            let arrived = display.stats.records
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
