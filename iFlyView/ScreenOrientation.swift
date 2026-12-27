import UIKit

/// How the screen may turn. Landscape unless changed in Settings.
enum ScreenOrientation: String, CaseIterable, Identifiable {
    case landscape, portrait, automatic

    static let key = "screenOrientation"
    static var current: ScreenOrientation {
        UserDefaults.standard.string(forKey: key).flatMap(ScreenOrientation.init) ?? .landscape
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
        ScreenOrientation.current.mask
    }
}
