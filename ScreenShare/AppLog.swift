import os

/// The extension only has the system log.
enum AppLog {
    private static let system = Logger(subsystem: "iFlyView", category: "screen share")

    static func write(_ text: String) { system.info("\(text, privacy: .public)") }
}
