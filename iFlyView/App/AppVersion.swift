import Foundation

enum AppVersion {
    /// Builds run from Xcode are much slower. Off in mockups, which end up in the README.
    static let isDebug: Bool = {
        #if DEBUG && !MOCKUP
        true
        #else
        false
        #endif
    }()

    /// The name under the app's icon, which a build can override.
    static let name: String = {
        let displayName = value("CFBundleDisplayName")
        return displayName.isEmpty ? value("CFBundleName") : displayName
    }()

    /// The label in About: the version, with the commit if the build has no release tag, and "Debug" in debug builds.
    static let display: String = {
        var version = value("CFBundleShortVersionString")
        if version.hasPrefix("100.") {      // TestFlight builds
            version = value("DISPLAY_VERSION")
        }
        let commit = value("GIT_COMMIT_ID")
        let isFinal = Bundle.main.object(forInfoDictionaryKey: "APP_FINAL") as? Bool ?? false
        let label = isFinal || commit.isEmpty ? "v\(version)" : "v\(version) (\(commit))"
        return isDebug ? "\(label) Debug" : label
    }()

    /// The label in About and the real version, for logs.
    static let full = "\(display) [\(value("CFBundleShortVersionString")) (\(value("CFBundleVersion")))]"

    private static func value(_ key: String) -> String {
        Bundle.main.object(forInfoDictionaryKey: key) as? String ?? ""
    }
}
