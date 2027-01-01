import AVFoundation

/// Shows the goggles' pictures on the phone too, so that it doesn't have to decode a fast video twice.
final class PicturePreview {
    /// Use from the main thread.
    let layer = AVSampleBufferDisplayLayer()
    private let renderer: AVSampleBufferVideoRenderer

    init() { renderer = layer.sampleBufferRenderer }

    /// From one thread at a time.
    func show(_ picture: CVPixelBuffer) {
        if renderer.status == .failed || renderer.requiresFlushToResumeDecoding { renderer.flush() }
        // Nothing waits here: a picture that comes too soon is left out.
        guard renderer.isReadyForMoreMediaData, let sample = Self.sample(picture) else { return }
        renderer.enqueue(sample)
    }

    func clear() { renderer.flush(removingDisplayedImage: true) }

    private static func sample(_ picture: CVPixelBuffer) -> CMSampleBuffer? {
        guard let format = try? CMVideoFormatDescription(imageBuffer: picture) else { return nil }
        let timing = CMSampleTimingInfo(duration: .invalid, presentationTimeStamp: CMClockGetTime(.hostTimeClock),
                                        decodeTimeStamp: .invalid)
        guard let sample = try? CMSampleBuffer(imageBuffer: picture, formatDescription: format, sampleTiming: timing)
        else { return nil }
        sample.sampleAttachments[0][.displayImmediately] = true
        return sample
    }
}
