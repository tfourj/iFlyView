import SwiftUI

/// Live numbers and graphs about the stream, over the video.
struct StatsOverlay: View {
    @ObservedObject var feed: StatsFeed

    private var stats: VideoStats { feed.stats }

    var body: some View {
        Grid(alignment: .leading, horizontalSpacing: 10, verticalSpacing: 4) {
            row("Video", "\(stats.size) @ \(Int(stats.fps.rounded()))")
            row("Codec", stats.profile)
            row("Decoder", stats.decoder)
            graph("Bitrate", stats.megabitsHistory, String(format: "%.1f Mb/s", stats.megabits))
            graph("Frame gap", stats.gapHistory, String(format: "%.0f ms", stats.gap))
            if let time = stats.decodeTime {
                graph("Decode", stats.decodeHistory, String(format: "%.1f ms", time))
            }
            row("Keyframe", stats.keyframeAge.map { String(format: "%.1f s ago", $0) } ?? "None")
            row("Dropped", "\(stats.dropped.map(String.init) ?? "-") of \(stats.frames)")
            if let packets = stats.packets {
                row("Packets", String(format: "%.0f%% lost, %.0f%% repeated", packets.lost, packets.repeated))
            }
            if stats.errors > 0 { row("Errors", "\(stats.errors)") }
        }
        .font(.caption2.monospacedDigit())
        .foregroundStyle(.white)
        .padding(10)
        .background(.black.opacity(0.6), in: RoundedRectangle(cornerRadius: 12, style: .continuous))
        .allowsHitTesting(false)
    }

    private func row(_ title: String, _ value: String) -> some View {
        GridRow {
            label(title)
            Text(value).lineLimit(1).gridCellColumns(2)
        }
        .accessibilityElement(children: .combine)
    }

    private func graph(_ title: String, _ values: [Double], _ value: String) -> some View {
        GridRow {
            label(title)
            Sparkline(values: values, capacity: VideoStats.historyLength)
                .frame(width: 110, height: 18)
                .accessibilityHidden(true)
            Text(value).lineLimit(1).frame(width: 62, alignment: .leading)
        }
        .accessibilityElement(children: .combine)
    }

    private func label(_ title: String) -> some View {
        Text(title).foregroundStyle(.white.opacity(0.65))
    }
}

/// The newest value is on the right. The scale runs from zero to the highest value shown.
private struct Sparkline: View {
    let values: [Double]
    let capacity: Int

    var body: some View {
        Canvas { context, size in
            var base = Path()
            base.move(to: CGPoint(x: 0, y: size.height - 0.5))
            base.addLine(to: CGPoint(x: size.width, y: size.height - 0.5))
            context.stroke(base, with: .color(.white.opacity(0.25)), lineWidth: 1)

            guard values.count > 1, let top = values.max(), top > 0 else { return }
            let step = size.width / CGFloat(capacity - 1)
            let points = values.enumerated().map { index, value in
                CGPoint(x: size.width - CGFloat(values.count - 1 - index) * step,
                        y: 1 + (size.height - 2) * (1 - value / top))
            }
            var line = Path()
            line.addLines(points)
            context.stroke(line, with: .color(.white), style: StrokeStyle(lineWidth: 1.5, lineJoin: .round))
        }
    }
}
