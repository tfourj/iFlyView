import SwiftUI

@main
struct iFlyViewApp: App {
    @UIApplicationDelegateAdaptor(AppDelegate.self) private var delegate
    @StateObject private var link = GogglesLink(video: VideoSink())
    @StateObject private var helper = ConnectHelper()
    @Environment(\.scenePhase) private var phase
    @State private var wasInBackground = false

    init() {
        AppLog.start()
    }

    var body: some Scene {
        WindowGroup {
            ContentView(link: link, video: link.video, helper: helper)
                .preferredColorScheme(.dark)
        }
        .onChange(of: phase) { _, newPhase in
            switch newPhase {
            case .active:
                UIApplication.shared.isIdleTimerDisabled = true
                ScreenOrientation.current.apply()
                link.resume()
                if wasInBackground { link.video.pip.stop() }
                wasInBackground = false
            case .background:
                wasInBackground = true
                link.enterBackground()
            default: break
            }
        }
    }
}
