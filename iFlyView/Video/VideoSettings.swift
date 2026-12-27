import Foundation

enum VideoDecoder: String, CaseIterable, Identifiable {
    /// The display layer decodes, and iOS chooses how.
    case automatic
    /// The app decodes with VideoToolbox, so decode time and errors can be measured.
    case videoToolbox

    var id: Self { self }
    var title: String { self == .automatic ? "Automatic" : "VideoToolbox" }
}

/// The choices on the Advanced page.
struct VideoSettings: Equatable {
    static let decoderKey = "videoDecoder"
    static let smoothingKey = "smoothPlayback"
    static let statsKey = "showStats"

    var decoder = VideoDecoder.automatic
    var isSmooth = false
    var showsStats = false

    static var current: VideoSettings {
        let store = UserDefaults.standard
        return VideoSettings(decoder: store.string(forKey: decoderKey).flatMap(VideoDecoder.init) ?? .automatic,
                             isSmooth: store.bool(forKey: smoothingKey), showsStats: store.bool(forKey: statsKey))
    }
}

/// Spaces frames evenly, about two frames behind their arrival.
struct FramePacer {
    private var lastArrival: Double?
    private var lastShown: Double?
    private var interval = 1.0 / 60

    /// When to show a frame that arrived at this time. Both in seconds.
    mutating func time(for arrival: Double) -> Double {
        if let lastArrival {
            let gap = arrival - lastArrival
            if gap > 0, gap < 0.1 { interval += (gap - interval) * 0.01 }
        }
        lastArrival = arrival

        let target = arrival + min(2 * interval, 0.05)
        var time = target
        if let lastShown {
            let next = lastShown + interval
            // Drift back to the target slowly. After a stall, start again from it.
            if next > arrival, next < target + 0.05 { time = next + (target - next) * 0.02 }
            time = max(time, lastShown + 0.001)
        }
        lastShown = time
        return time
    }
}
