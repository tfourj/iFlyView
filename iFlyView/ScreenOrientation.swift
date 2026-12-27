import UIKit

/// How the screen may turn. Landscape unless changed in Settings.
enum ScreenOrientation: String, CaseIterable, Identifiable {
    case landscape, portrait, automatic

    static let key = "screenOrientation"
    static var current: ScreenOrientation {
        UserDefaults.standard.string(forKey: key).flatMap(ScreenOrientation.init) ?? .landscape
    }

    /// The screen stays the way the app was opened until the splash is ready to turn it.
    private static var isHeld = true

    static var currentMask: UIInterfaceOrientationMask {
        isHeld ? automatic.mask : current.mask
    }

    /// Ends the hold and turns the screen to the chosen orientation.
    /// Returns how far an iPhone's screen turned, in degrees clockwise.
    @MainActor static func release() async -> Double {
        // A turn asked for while the app is still opening is dropped or jumps.
        await wait { activeScene != nil }
        let turn = current.turn()
        isHeld = false
        guard let turn else {
            current.apply()
            return 0
        }
        UIView.setAnimationsEnabled(false)
        defer { UIView.setAnimationsEnabled(true) }
        current.apply(turn.target)
        // The scene reports the new orientation before its window has turned.
        let hasTurned = await wait {
            guard let size = activeScene?.windows.first?.bounds.size else { return false }
            return (size.width > size.height) == (turn.target != .portrait)
        }
        try? await Task.sleep(for: .milliseconds(100))    // let the new layout reach the screen
        return hasTurned ? turn.angle : 0
    }

    /// The quarter turn from how an iPhone's screen is now, or nil if it needs none.
    @MainActor private func turn() -> (angle: Double, target: UIInterfaceOrientationMask)? {
        guard UIDevice.current.userInterfaceIdiom == .phone, let scene = Self.activeScene else { return nil }
        switch (self, scene.effectiveGeometry.interfaceOrientation) {
        case (.landscape, .portrait):
            // The device and the interface name their sides the other way round.
            return UIDevice.current.orientation == .landscapeRight ? (-90, .landscapeLeft) : (90, .landscapeRight)
        case (.portrait, .landscapeRight): return (-90, .portrait)
        case (.portrait, .landscapeLeft): return (90, .portrait)
        default: return nil
        }
    }

    /// Waits up to a second.
    @MainActor @discardableResult private static func wait(until isDone: () -> Bool) async -> Bool {
        for _ in 0..<50 {
            if isDone() { return true }
            try? await Task.sleep(for: .milliseconds(20))
        }
        return isDone()
    }

    @MainActor private static var activeScene: UIWindowScene? {
        UIApplication.shared.connectedScenes
            .compactMap { $0 as? UIWindowScene }
            .first { $0.activationState == .foregroundActive }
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
    func apply(_ target: UIInterfaceOrientationMask? = nil) {
        guard !Self.isHeld else { return }
        for case let scene as UIWindowScene in UIApplication.shared.connectedScenes {
            scene.windows.forEach { $0.rootViewController?.setNeedsUpdateOfSupportedInterfaceOrientations() }
            if self != .automatic {
                scene.requestGeometryUpdate(.iOS(interfaceOrientations: target ?? mask))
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
