import Foundation

/// Finds out why Wi-Fi video paused, for the log. Times are in seconds.
struct StallMonitor {
    /// Shorter waits between frames are not counted.
    private static let limit = 0.15

    private(set) var count = 0
    private var longest = 0.0
    private var lastFrame: Double?
    private var lastPacket = 0.0
    private var lastTick = 0.0
    // Since the last frame:
    private var silence = 0.0
    private var appPause = 0.0
    private var videoPackets = 0
    private var wasMissing = false

    /// Call for every packet, before `frame`. `isMissing` is whether an earlier video packet is still awaited.
    mutating func packet(isVideo: Bool, isMissing: Bool, at now: Double) {
        silence = max(silence, now - lastPacket)
        lastPacket = now
        if isVideo { videoPackets += 1 }
        if isMissing { wasMissing = true }
    }

    /// Call regularly from the same queue. Late calls mean that the app itself was held up.
    mutating func tick(at now: Double) {
        appPause = max(appPause, now - lastTick)
        lastTick = now
    }

    /// Call for every frame. Returns a line for the log after a stall.
    mutating func frame(at now: Double) -> String? {
        defer {
            lastFrame = now
            silence = 0
            appPause = 0
            videoPackets = 0
            wasMissing = false
        }
        guard let lastFrame, now - lastFrame > Self.limit else { return nil }
        let gap = now - lastFrame
        count += 1
        longest = max(longest, gap)
        let cause: String
        if max(appPause, now - lastTick) > gap / 2 {
            cause = "app held up"
        } else if silence > gap / 2 {
            cause = "Wi-Fi silent"
        } else if wasMissing {
            cause = "waited for a lost packet"
        } else {
            cause = "goggles sent no video"
        }
        return String(format: "Stall %.0f ms, %@ (silent %.0f ms, app %.0f ms, %d video packets)",
                      gap * 1000, cause, silence * 1000, appPause * 1000, videoPackets)
    }

    /// Stalls and the longest one since the last call.
    mutating func summary() -> String {
        defer { (count, longest) = (0, 0) }
        return String(format: "stalls %d, longest %.0f ms", count, longest * 1000)
    }
}
