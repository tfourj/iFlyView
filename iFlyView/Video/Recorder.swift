import AVFoundation
import Photos

/// Writes the H.264 stream to an MP4 as it arrives, then adds it to Photos.
/// Use from one queue only.
final class Recorder {
    private var writer: AVAssetWriter?
    private var input: AVAssetWriterInput?
    /// Nothing is written before the first keyframe.
    var needsKeyframe: Bool { writer == nil }

    func append(_ sample: CMSampleBuffer, format: CMVideoFormatDescription, isKeyframe: Bool) {
        if writer == nil {
            guard isKeyframe else { return }        // a file must begin with a keyframe
            start(at: CMSampleBufferGetPresentationTimeStamp(sample), format: format)
        }
        if let input, input.isReadyForMoreMediaData { input.append(sample) }
    }

    private func start(at time: CMTime, format: CMVideoFormatDescription) {
        let name = DateFormatter()
        name.locale = Locale(identifier: "en_US_POSIX")
        name.dateFormat = "yyyy-MM-dd HH.mm.ss"
        let folder = FileManager.default.urls(for: .documentDirectory, in: .userDomainMask)[0]
        let url = folder.appendingPathComponent("iFlyView \(name.string(from: Date())).mp4")

        guard let writer = try? AVAssetWriter(outputURL: url, fileType: .mp4) else { return }
        let input = AVAssetWriterInput(mediaType: .video, outputSettings: nil, sourceFormatHint: format)
        input.expectsMediaDataInRealTime = true
        guard writer.canAdd(input) else { return }
        writer.add(input)
        guard writer.startWriting() else { return }
        writer.startSession(atSourceTime: time)
        self.writer = writer
        self.input = input
    }

    func finish(completion: @escaping (String) -> Void) {
        guard let writer, writer.status == .writing else { return completion("Not saved") }
        input?.markAsFinished()
        writer.finishWriting {
            guard writer.status == .completed else { return completion("Not saved") }
            let url = writer.outputURL
            PHPhotoLibrary.requestAuthorization(for: .addOnly) { access in
                // Without Photos access the file stays in the Files app.
                guard access == .authorized || access == .limited else { return completion("Saved to Files") }
                PHPhotoLibrary.shared().performChanges({
                    _ = PHAssetChangeRequest.creationRequestForAssetFromVideo(atFileURL: url)
                }, completionHandler: { saved, _ in
                    if saved { try? FileManager.default.removeItem(at: url) }
                    completion(saved ? "Saved" : "Saved to Files")
                })
            }
        }
    }
}
