import CoreMedia
import VideoToolbox

/// Decodes H.264 with VideoToolbox. A new video format needs a new decoder.
final class FrameDecoder {
    let isHardware: Bool
    private let session: VTDecompressionSession

    init?(format: CMVideoFormatDescription) {
        let buffers = [kCVPixelBufferIOSurfacePropertiesKey: [:] as CFDictionary] as CFDictionary
        var session: VTDecompressionSession?
        let result = VTDecompressionSessionCreate(
            allocator: nil, formatDescription: format, decoderSpecification: nil,
            imageBufferAttributes: buffers, outputCallback: nil, decompressionSessionOut: &session)
        guard result == noErr, let session else {
            AppLog.write("VideoToolbox could not start: \(result)")
            return nil
        }
        VTSessionSetProperty(session, key: kVTDecompressionPropertyKey_RealTime, value: kCFBooleanTrue)

        var value: CFBoolean?
        _ = withUnsafeMutablePointer(to: &value) {
            VTSessionCopyProperty(session, key: kVTDecompressionPropertyKey_UsingHardwareAcceleratedVideoDecoder,
                                  allocator: nil, valueOut: $0)
        }
        isHardware = value == kCFBooleanTrue
        self.session = session
    }

    deinit { VTDecompressionSessionInvalidate(session) }

    /// The completion runs on a VideoToolbox thread, with the decode time in seconds.
    func decode(_ sample: CMSampleBuffer, completion: @escaping (OSStatus, CVImageBuffer?, Double) -> Void) {
        let start = CMClockGetTime(CMClockGetHostTimeClock()).seconds
        let result = VTDecompressionSessionDecodeFrame(
            session, sampleBuffer: sample, flags: [._EnableAsynchronousDecompression], infoFlagsOut: nil
        ) { status, _, image, _, _ in
            completion(status, image, CMClockGetTime(CMClockGetHostTimeClock()).seconds - start)
        }
        if result != noErr { completion(result, nil, 0) }
    }
}
