import ReplayKit

/// Gets the phone's screen from iOS while it is shared.
final class SampleHandler: RPBroadcastSampleHandler {
    private var sender: ScreenSender?

    override func broadcastStarted(withSetupInfo setupInfo: [String: NSObject]?) {
        let sender = ScreenSender { [weak self] reason in
            let info = [NSLocalizedDescriptionKey: reason, NSLocalizedFailureReasonErrorKey: reason]
            self?.finishBroadcastWithError(NSError(domain: "iFlyView", code: 1, userInfo: info))
        }
        self.sender = sender
        sender.start()
    }

    override func broadcastFinished() { sender?.stop() }

    override func processSampleBuffer(_ sample: CMSampleBuffer, with type: RPSampleBufferType) {
        guard type == .video, let picture = CMSampleBufferGetImageBuffer(sample) else { return }
        let key = RPVideoSampleOrientationKey as CFString
        let value = CMGetAttachment(sample, key: key, attachmentModeOut: nil) as? NSNumber
        sender?.add(picture, orientation: value.flatMap { CGImagePropertyOrientation(rawValue: $0.uint32Value) } ?? .up)
    }
}
