import AVKit
import Combine

/// Shows the video in a floating window, started from its button or by leaving the app during live video.
/// While there is a controller, iOS opens the window whenever an app with full-screen video is left, even with
/// `canStartPictureInPictureAutomaticallyFromInline` off. So unless that is wanted, only the button makes one.
/// Use from the main thread.
final class PictureInPicture: NSObject, ObservableObject {
    #if MOCKUP
    static let isSupported = true    // the simulator can't, but the button belongs in the picture
    #else
    static let isSupported = AVPictureInPictureController.isPictureInPictureSupported()
    #endif

    static let automaticKey = "automaticPiP"
    static let withoutVideoKey = "pipWithoutVideo"
    /// Whether the window may show the status while there is no video. Off unless changed in Advanced.
    static var worksWithoutVideo: Bool { UserDefaults.standard.bool(forKey: withoutVideoKey) }

    @Published private(set) var isActive = false
    @Published private(set) var isPossible = false
    /// Called once the window is gone.
    var onStop: () -> Void = {}

    private let layer: AVSampleBufferDisplayLayer
    private var isAllowed = false
    private var isAutomatic = false
    /// Set from the button until the window opens.
    private var opening: DispatchWorkItem?
    private var controller: AVPictureInPictureController?
    private var observation: AnyCancellable?
    private let audioQueue = DispatchQueue(label: "audio session")

    init(layer: AVSampleBufferDisplayLayer) {
        self.layer = layer
        super.init()
        #if MOCKUP
        isPossible = true
        #endif
    }

    /// Allows the window, which needs an audio session however it is opened, or closes it.
    /// Call it again when something else gave up the audio session.
    func setAllowed(_ isAllowed: Bool) {
        #if !MOCKUP
        guard Self.isSupported else { return }
        self.isAllowed = isAllowed
        if isAllowed {
            audioQueue.async { Self.activateAudio() }    // it can block for a moment
        } else {
            endOpening()
            stop()    // the controller goes once the window is gone
        }
        updateController()
        #endif
    }

    /// Whether leaving the app may open the window.
    var opensWhenLeft: Bool { controller != nil && isPossible }

    private func updateController() {
        if isActive || opening != nil || (isAllowed && isAutomatic) {
            if controller == nil { makeController() }
            controller?.canStartPictureInPictureAutomaticallyFromInline = isAutomatic
        } else {
            observation = nil
            controller = nil
            isPossible = isAllowed    // the button makes one
        }
    }

    private func makeController() {
        let source = AVPictureInPictureController.ContentSource(sampleBufferDisplayLayer: layer, playbackDelegate: self)
        let controller = AVPictureInPictureController(contentSource: source)
        controller.delegate = self
        controller.requiresLinearPlayback = true    // no skip buttons
        self.controller = controller
        observation = controller.publisher(for: \.isPictureInPicturePossible)
            .receive(on: DispatchQueue.main)
            .sink { [weak self] in
                guard let self else { return }
                isPossible = $0
                if $0, opening != nil { self.controller?.startPictureInPicture() }
            }
    }

    private func closed() {
        isActive = false
        endOpening()
        updateController()
        onStop()
    }

    /// Lets the window open by itself when the app is left.
    func setAutomatic(_ isOn: Bool) {
        isAutomatic = isOn
        #if !MOCKUP
        updateController()
        #endif
    }

    func toggle() {
        AppLog.write("PiP button")
        if isActive { return stop() }
        guard isAllowed, opening == nil else { return }
        let timeout = DispatchWorkItem { [weak self] in
            AppLog.write("PiP did not open")
            self?.endOpening()
            self?.updateController()
        }
        opening = timeout
        DispatchQueue.main.asyncAfter(deadline: .now() + 3, execute: timeout)
        if let controller, controller.isPictureInPicturePossible {
            controller.startPictureInPicture()
        } else {
            updateController()    // starts once it is possible
        }
    }

    private func endOpening() {
        opening?.cancel()
        opening = nil
    }

    func stop() {
        if isActive { controller?.stopPictureInPicture() }
    }

    /// iOS only allows the window to apps with a playback session. Mixing keeps other apps' music playing.
    private static func activateAudio() {
        do {
            let session = AVAudioSession.sharedInstance()
            try session.setCategory(.playback, mode: .moviePlayback, options: .mixWithOthers)
            try session.setActive(true)
        } catch {
            AppLog.write("PiP audio session: \(error.localizedDescription)")
        }
    }
}

extension PictureInPicture: AVPictureInPictureControllerDelegate {
    func pictureInPictureControllerWillStartPictureInPicture(_ controller: AVPictureInPictureController) {
        AppLog.write("PiP opening")
        isActive = true
        endOpening()
    }

    func pictureInPictureControllerDidStartPictureInPicture(_ controller: AVPictureInPictureController) {
        AppLog.write("PiP started")
    }

    func pictureInPictureController(_ controller: AVPictureInPictureController,
                                    failedToStartPictureInPictureWithError error: Error) {
        AppLog.write("PiP failed: \(error.localizedDescription)")
        closed()
    }

    func pictureInPictureControllerDidStopPictureInPicture(_ controller: AVPictureInPictureController) {
        AppLog.write("PiP stopped")
        closed()
    }

    func pictureInPictureController(
        _ controller: AVPictureInPictureController,
        restoreUserInterfaceForPictureInPictureStopWithCompletionHandler done: @escaping (Bool) -> Void
    ) {
        done(true)    // the video is always on screen
    }
}

/// The video is live, so it has no length and can't be paused.
extension PictureInPicture: AVPictureInPictureSampleBufferPlaybackDelegate {
    func pictureInPictureController(_ controller: AVPictureInPictureController, setPlaying playing: Bool) {
        controller.invalidatePlaybackState()
    }

    func pictureInPictureControllerTimeRangeForPlayback(_ controller: AVPictureInPictureController) -> CMTimeRange {
        CMTimeRange(start: .negativeInfinity, duration: .positiveInfinity)
    }

    func pictureInPictureControllerIsPlaybackPaused(_ controller: AVPictureInPictureController) -> Bool { false }

    func pictureInPictureController(_ controller: AVPictureInPictureController,
                                    didTransitionToRenderSize newRenderSize: CMVideoDimensions) {
        AppLog.write("PiP size \(newRenderSize.width)x\(newRenderSize.height)")
    }

    func pictureInPictureController(_ controller: AVPictureInPictureController, skipByInterval interval: CMTime,
                                    completion: @escaping () -> Void) {
        completion()
    }
}
