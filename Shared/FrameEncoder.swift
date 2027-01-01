import CoreMedia
import VideoToolbox

/// Encodes pictures as H.264 access units for the goggles.
final class FrameEncoder {
    /// Gets an Annex-B access unit, its time in microseconds and whether it is a keyframe. Any thread.
    private let emit: ([UInt8], UInt64, Bool) -> Void
    private let session: VTCompressionSession

    /// `frameRate` is a hint, for more than the usual 60 pictures a second.
    init?(width: Int, height: Int, bitrate: Int, frameRate: Int? = nil,
          emit: @escaping ([UInt8], UInt64, Bool) -> Void) {
        var session: VTCompressionSession?
        VTCompressionSessionCreate(allocator: nil, width: Int32(width), height: Int32(height),
                                   codecType: kCMVideoCodecType_H264, encoderSpecification: nil,
                                   imageBufferAttributes: nil, compressedDataAllocator: nil, outputCallback: nil,
                                   refcon: nil, compressionSessionOut: &session)
        guard let session else { return nil }
        self.session = session
        self.emit = emit
        // What the cable takes with small messages, and with large ones a bit less than H.264 allows for 1080p60.
        let peak = bitrate > 12_000_000 ? 60_000_000 : 14_000_000
        var settings: [CFString: Any] = [
            kVTCompressionPropertyKey_RealTime: true,
            kVTCompressionPropertyKey_AllowFrameReordering: false,
            kVTCompressionPropertyKey_ProfileLevel: kVTProfileLevel_H264_High_AutoLevel,
            kVTCompressionPropertyKey_AverageBitRate: bitrate,
            // Within half a second at most 1.5 times the average.
            kVTCompressionPropertyKey_DataRateLimits: [min(bitrate * 3 / 2, peak) / 16, 0.5],
            kVTCompressionPropertyKey_MaxKeyFrameIntervalDuration: 2,
            kVTCompressionPropertyKey_ColorPrimaries: kCVImageBufferColorPrimaries_ITU_R_709_2,
            kVTCompressionPropertyKey_TransferFunction: kCVImageBufferTransferFunction_ITU_R_709_2,
            kVTCompressionPropertyKey_YCbCrMatrix: kCVImageBufferYCbCrMatrix_ITU_R_709_2
        ]
        if let frameRate { settings[kVTCompressionPropertyKey_ExpectedFrameRate] = frameRate }
        for (key, value) in settings {
            let status = VTSessionSetProperty(session, key: key, value: value as CFTypeRef)
            if status != noErr { AppLog.write("Encoder: \(key) not set (\(status))") }
        }
    }

    deinit { VTCompressionSessionInvalidate(session) }

    func encode(_ picture: CVPixelBuffer, time: CMTime, forcesKeyframe: Bool) {
        let options = forcesKeyframe ? [kVTEncodeFrameOptionKey_ForceKeyFrame: true] as CFDictionary : nil
        VTCompressionSessionEncodeFrame(
            session, imageBuffer: picture, presentationTimeStamp: time, duration: .invalid,
            frameProperties: options, infoFlagsOut: nil
        ) { [emit] status, _, sample in
            guard status == noErr, let sample, let (unit, isKeyframe) = Self.accessUnit(sample) else { return }
            let seconds = CMSampleBufferGetPresentationTimeStamp(sample).seconds
            emit(unit, UInt64(max(0, seconds) * 1_000_000), isKeyframe)
        }
    }

    /// Start codes instead of lengths, and the parameter sets before each keyframe.
    private static func accessUnit(_ sample: CMSampleBuffer) -> ([UInt8], Bool)? {
        guard let block = CMSampleBufferGetDataBuffer(sample) else { return nil }
        let startCode: [UInt8] = [0, 0, 0, 1]
        let list = CMSampleBufferGetSampleAttachmentsArray(sample, createIfNecessary: false) as? [[CFString: Any]]
        let isKeyframe = !(list?.first?[kCMSampleAttachmentKey_NotSync] as? Bool ?? false)
        var unit: [UInt8] = []
        if isKeyframe, let format = CMSampleBufferGetFormatDescription(sample) {
            for index in 0..<2 {
                var set: UnsafePointer<UInt8>?
                var size = 0
                CMVideoFormatDescriptionGetH264ParameterSetAtIndex(
                    format, parameterSetIndex: index, parameterSetPointerOut: &set, parameterSetSizeOut: &size,
                    parameterSetCountOut: nil, nalUnitHeaderLengthOut: nil)
                if let set { unit += startCode + UnsafeBufferPointer(start: set, count: size) }
            }
        }
        var data = [UInt8](repeating: 0, count: CMBlockBufferGetDataLength(block))
        guard CMBlockBufferCopyDataBytes(block, atOffset: 0, dataLength: data.count, destination: &data) == noErr
        else { return nil }
        var start = 0
        while start + 4 <= data.count {
            let length = data[start..<start + 4].reduce(0) { $0 << 8 | Int($1) }
            guard start + 4 + length <= data.count else { return nil }
            unit += startCode
            unit += data[(start + 4)..<(start + 4 + length)]
            start += 4 + length
        }
        return (unit, isKeyframe)
    }
}
