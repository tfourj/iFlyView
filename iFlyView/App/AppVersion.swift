import Foundation

enum AppVersion {
    /// The label in About.
    static let display: String = {
        var version = value("CFBundleShortVersionString")
        var build = value("CFBundleVersion")
        if version.hasPrefix("100.") {      // TestFlight builds
            version = value("DISPLAY_VERSION")
            build = value("DISPLAY_BUILD")
        }
        return value("APP_FINAL").lowercased() == "true" ? "v\(version)" : "v\(version) (\(build))"
    }()

    /// The label in About and the real version, for logs.
    static let full = "\(display) [\(value("CFBundleShortVersionString")) (\(value("CFBundleVersion")))]"

    private static func value(_ key: String) -> String {
        Bundle.main.object(forInfoDictionaryKey: key) as? String ?? "?"
    }
}
