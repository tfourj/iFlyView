import UIKit

/// How the screen may turn. Landscape unless changed in Settings.
enum ScreenOrientation: String, CaseIterable, Identifiable {
    case landscape, portrait, automatic

    static let key = "screenOrientation"
    static var current: ScreenOrientation {
        UserDefaults.standard.string(forKey: key).flatMap(ScreenOrientation.init) ?? .landscape
    }

    /// While the splash shows, the screen stays the way the app was opened.
    private static var isHeld = true

    static var currentMask: UIInterfaceOrientationMask {
        isHeld ? automatic.mask : current.mask
    }

    /// Ends the hold and turns the screen to the chosen orientation.
    static func release() {
        isHeld = false
        current.apply()
    }

    var id: Self { self }

    var title: String {
        switch self {
        case .landscape: return "Landscape"
        case .portrait: return "Portrait"
        case .automatic: return "Auto"
        }
    }

    var symbol: String {
        switch self {
        case .landscape: return "iphone.landscape"
        case .portrait: return "iphone"
        case .automatic: return "arrow.triangle.2.circlepath"
        }
    }

    var mask: UIInterfaceOrientationMask {
        switch self {
        case .landscape: return .landscape
        case .portrait: return .portrait
        case .automatic: return UIDevice.current.userInterfaceIdiom == .pad ? .all : .allButUpsideDown
        }
    }

    /// Turns the screen now if it has to.
    func apply() {
        guard !Self.isHeld else { return }
        for case let scene as UIWindowScene in UIApplication.shared.connectedScenes {
            scene.windows.forEach { $0.rootViewController?.setNeedsUpdateOfSupportedInterfaceOrientations() }
            if self != .automatic {
                scene.requestGeometryUpdate(.iOS(interfaceOrientations: mask))
            }
        }
    }
}

final class AppDelegate: NSObject, UIApplicationDelegate {
    func application(_ application: UIApplication,
                     supportedInterfaceOrientationsFor window: UIWindow?) -> UIInterfaceOrientationMask {
        ScreenOrientation.currentMask
    }
}
