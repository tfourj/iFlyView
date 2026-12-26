import SwiftUI

@main
struct iFlyViewApp: App {
    @StateObject private var link = GogglesLink(video: VideoSink())
    @Environment(\.scenePhase) private var phase

    var body: some Scene {
        WindowGroup {
            ContentView(link: link, video: link.video)
                .preferredColorScheme(.dark)
        }
        .onChange(of: phase) { _, newPhase in
            switch newPhase {
            case .active:
                UIApplication.shared.isIdleTimerDisabled = true
                link.resume()
            case .background:
                link.suspend()
            default: break
            }
        }
    }
}
