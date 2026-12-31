import Foundation

enum AppVersion {
    /// The name under the app's icon, which a build can override.
    static let name: String = {
        let displayName = value("CFBundleDisplayName")
        return displayName.isEmpty ? value("CFBundleName") : displayName
    }()

    /// The label in About: the version, with the commit if the build has no release tag.
    static let display: String = {
        var version = value("CFBundleShortVersionString")
        if version.hasPrefix("100.") {      // TestFlight builds
            version = value("DISPLAY_VERSION")
        }
        let commit = value("GIT_COMMIT_ID")
        let isFinal = Bundle.main.object(forInfoDictionaryKey: "APP_FINAL") as? Bool ?? false
        return isFinal || commit.isEmpty ? "v\(version)" : "v\(version) (\(commit))"
    }()

    /// The label in About and the real version, for logs.
    static let full = "\(display) [\(value("CFBundleShortVersionString")) (\(value("CFBundleVersion")))]"

    private static func value(_ key: String) -> String {
        Bundle.main.object(forInfoDictionaryKey: key) as? String ?? ""
    }
}
