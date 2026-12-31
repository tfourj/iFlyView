import AVFoundation

/// Reads a video file as upright pictures that fill the goggles' panel, with black bars where needed.
final class VideoFileReader {
    private let reader: AVAssetReader
    private let output: AVAssetReaderVideoCompositionOutput

    init(url: URL, size: CGSize) async throws {
        let asset = AVURLAsset(url: url)
        guard let track = try await asset.loadTracks(withMediaType: .video).first else {
            throw CocoaError(.fileReadCorruptFile)
        }
        let (natural, transform, rate, duration) = try await (
            track.load(.naturalSize), track.load(.preferredTransform), track.load(.nominalFrameRate),
            asset.load(.duration))
        let shown = CGRect(origin: .zero, size: natural).applying(transform)
        let scale = min(size.width / shown.width, size.height / shown.height)
        let fit = transform
            .concatenating(CGAffineTransform(translationX: -shown.minX, y: -shown.minY))
            .concatenating(CGAffineTransform(scaleX: scale, y: scale))
            .concatenating(CGAffineTransform(translationX: (size.width - shown.width * scale) / 2,
                                             y: (size.height - shown.height * scale) / 2))
        let layer = AVMutableVideoCompositionLayerInstruction(assetTrack: track)
        layer.setTransform(fit, at: .zero)
        let instruction = AVMutableVideoCompositionInstruction()
        instruction.timeRange = CMTimeRange(start: .zero, duration: duration)
        instruction.layerInstructions = [layer]
        let composition = AVMutableVideoComposition()
        composition.renderSize = size
        composition.frameDuration = CMTime(value: 1, timescale: CMTimeScale(min(60, max(24, rate.rounded()))))
        composition.instructions = [instruction]
        composition.colorPrimaries = AVVideoColorPrimaries_ITU_R_709_2
        composition.colorTransferFunction = AVVideoTransferFunction_ITU_R_709_2
        composition.colorYCbCrMatrix = AVVideoYCbCrMatrix_ITU_R_709_2

        reader = try AVAssetReader(asset: asset)
        output = AVAssetReaderVideoCompositionOutput(videoTracks: [track], videoSettings: [
            kCVPixelBufferPixelFormatTypeKey as String: kCVPixelFormatType_420YpCbCr8BiPlanarVideoRange
        ])
        output.videoComposition = composition
        output.alwaysCopiesSampleData = false
        reader.add(output)
        guard reader.startReading() else { throw reader.error ?? CocoaError(.fileReadUnknown) }
    }

    deinit { reader.cancelReading() }

    /// The next picture, nil at the end.
    func next() -> (picture: CVPixelBuffer, time: CMTime)? {
        guard let sample = output.copyNextSampleBuffer(), let picture = CMSampleBufferGetImageBuffer(sample)
        else { return nil }
        return (picture, CMSampleBufferGetPresentationTimeStamp(sample))
    }
}
