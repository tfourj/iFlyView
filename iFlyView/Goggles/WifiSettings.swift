import Foundation

/// The Wi-Fi choices on the Advanced page. They apply while the video is running.
struct WifiSettings: Equatable {
    static let windowKey = "wifiWindow"
    static let packetsPerAckKey = "wifiPacketsPerAck"
    static let patienceKey = "wifiPatience"
    static let resendsKey = "wifiResends"

    static let windows = [50, 100, 200, 256]
    static let ackSteps = [4, 8, 16, 32]
    static let patienceSteps = [10, 30, 60, 100]

    /// Packets the goggles may have unconfirmed, 256 at most. They lower the video quality while more than about half
    /// of it is in use, and only raise it again after 2 seconds below 15%. A new value needs a new session.
    var window = 200
    /// Confirm at least every this many video packets.
    var packetsPerAck = 8
    /// Milliseconds without video before packets that only a status packet mentions count as lost.
    var patience = 30
    /// Whether to wait for lost packets to be sent again. Otherwise their frames are left out.
    var resends = true

    static var current: WifiSettings {
        let standard = WifiSettings()
        func value(_ key: String, _ allowed: [Int], _ fallback: Int) -> Int {
            let stored = UserDefaults.standard.integer(forKey: key)
            return allowed.contains(stored) ? stored : fallback
        }
        let resends = UserDefaults.standard.object(forKey: resendsKey) == nil
            ? standard.resends : UserDefaults.standard.bool(forKey: resendsKey)
        return WifiSettings(window: value(windowKey, windows, standard.window),
                            packetsPerAck: value(packetsPerAckKey, ackSteps, standard.packetsPerAck),
                            patience: value(patienceKey, patienceSteps, standard.patience), resends: resends)
    }
}
