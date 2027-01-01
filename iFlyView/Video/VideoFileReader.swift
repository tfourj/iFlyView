import AVFoundation

/// A video file whose pictures are read upright and made to fit the goggles' panel, with black bars where needed.
struct VideoFile {
    let duration: Double
    /// Pictures a second in the file.
    let rate: Double
    private let asset: AVAsset
    private let track: AVAssetTrack
    private let composition: AVMutableVideoComposition

    init(url: URL, size: CGSize) async throws {
        let asset = AVURLAsset(url: url)
        guard let track = try await asset.loadTracks(withMediaType: .video).first else {
            throw CocoaError(.fileReadCorruptFile)
        }
        let (natural, transform, rate, duration) = try await (
            track.load(.naturalSize), track.load(.preferredTransform), track.load(.nominalFrameRate),
            asset.load(.duration))
        AppLog.write(String(format: "Video file: %.0fx%.0f, %.2f fps", natural.width, natural.height, rate))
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
        composition.instructions = [instruction]
        composition.colorPrimaries = AVVideoColorPrimaries_ITU_R_709_2
        composition.colorTransferFunction = AVVideoTransferFunction_ITU_R_709_2
        composition.colorYCbCrMatrix = AVVideoYCbCrMatrix_ITU_R_709_2

        self.asset = asset
        self.track = track
        self.composition = composition
        self.duration = duration.seconds
        self.rate = Double(rate)
    }

    /// Reads from `start`, or from just before the end if that is later, with at most `maxRate` pictures a second.
    func reader(from start: Double, maxRate: Int) throws -> VideoFileReader {
        let used = min(Double(maxRate), max(24, rate.rounded()))
        composition.frameDuration = CMTime(value: 1, timescale: CMTimeScale(used))
        return try VideoFileReader(asset: asset, track: track, composition: composition,
                            start: max(0, min(start, duration - 0.1)))
    }
}

/// Reads the pictures of a `VideoFile` in order.
final class VideoFileReader {
    struct Frame {
        let picture: CVPixelBuffer
        /// Seconds from the start of the file.
        let time: Double
    }

    private let reader: AVAssetReader
    private let output: AVAssetReaderVideoCompositionOutput

    fileprivate init(asset: AVAsset, track: AVAssetTrack, composition: AVVideoComposition, start: Double) throws {
        reader = try AVAssetReader(asset: asset)
        reader.timeRange = CMTimeRange(start: CMTime(seconds: start, preferredTimescale: 90_000),
                                       duration: .positiveInfinity)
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
    func next() throws -> Frame? {
        guard let sample = output.copyNextSampleBuffer(), let picture = CMSampleBufferGetImageBuffer(sample) else {
            if reader.status == .failed { throw reader.error ?? CocoaError(.fileReadUnknown) }
            return nil
        }
        return Frame(picture: picture, time: CMSampleBufferGetPresentationTimeStamp(sample).seconds)
    }
}
