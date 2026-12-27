import AVFoundation
import Combine
import CoreMedia
import UIKit

/// Turns Annex-B access units into sample buffers and shows them at once.
/// The hardware decoder runs inside AVSampleBufferDisplayLayer.
final class VideoSink: ObservableObject {
    @Published private(set) var recordingSince: Date?
    /// Short result text after a recording ends.
    @Published var notice: String?

    let layer: AVSampleBufferDisplayLayer
    private let renderer: AVSampleBufferVideoRenderer
    private let queue = DispatchQueue(label: "video", qos: .userInteractive)
    private var format: CMVideoFormatDescription?
    private var parameterSets: [[UInt8]] = []
    private var needsKeyframe = true
    private var recorder: Recorder?

    init() {
        layer = AVSampleBufferDisplayLayer()
        renderer = layer.sampleBufferRenderer
        layer.videoGravity = .resizeAspect
    }

    func enqueue(accessUnit: [UInt8]) {
        queue.async { self.process(accessUnit) }
    }

    /// Call when a session starts.
    func reset() {
        queue.async {
            self.needsKeyframe = true
            self.renderer.flush(removingDisplayedImage: true, completionHandler: nil)
        }
    }

    // Recording saves the goggles' own H.264 stream without re-encoding.

    func startRecording() {
        guard recordingSince == nil else { return }
        recordingSince = Date()
        AppLog.write("Recording started")
        queue.async { self.recorder = Recorder() }
    }

    func stopRecording() {
        guard recordingSince != nil else { return }
        recordingSince = nil
        // Saving can outlast the background time, for example while the Photos prompt is unanswered.
        var task = UIBackgroundTaskIdentifier.invalid
        let endTask = {
            guard task != .invalid else { return }
            UIApplication.shared.endBackgroundTask(task)
            task = .invalid
        }
        task = UIApplication.shared.beginBackgroundTask(withName: "Save recording", expirationHandler: endTask)
        queue.async {
            let recorder = self.recorder
            self.recorder = nil
            let finish: (String) -> Void = { text in
                AppLog.write("Recording: \(text)")
                DispatchQueue.main.async {
                    self.notice = text
                    endTask()
                }
            }
            guard let recorder else { return finish("Not saved") }
            recorder.finish(completion: finish)
        }
    }

    private func process(_ unit: [UInt8]) {
        var sps: [UInt8]?, pps: [UInt8]?
        var avcc: [UInt8] = []
        var isKeyframe = false

        for nal in splitNALs(unit) {
            guard let first = nal.first else { continue }
            switch first & 0x1F {
            case 7: sps = Array(nal)
            case 8: pps = Array(nal)
            case 1, 5:
                if first & 0x1F == 5 { isKeyframe = true }
                let n = UInt32(nal.count)
                avcc += [UInt8(n >> 24), UInt8(n >> 16 & 0xFF), UInt8(n >> 8 & 0xFF), UInt8(n & 0xFF)]
                avcc += nal
            default: break      // 9 = end-of-frame delimiter
            }
        }

        if let sps, let pps, [sps, pps] != parameterSets { updateFormat(sps, pps) }
        guard !avcc.isEmpty, let format else { return }

        if renderer.status == .failed || renderer.requiresFlushToResumeDecoding {
            if !needsKeyframe { AppLog.write("Decoder reset: \(renderer.error?.localizedDescription ?? "flush needed")") }
            renderer.flush()
            needsKeyframe = true
        }
        if needsKeyframe {
            guard isKeyframe else { return }
            needsKeyframe = false
        }
        guard let sample = makeSample(avcc, format, isKeyframe) else { return }
        recorder?.append(sample, format: format, isKeyframe: isKeyframe)
        renderer.enqueue(sample)
    }

    private func updateFormat(_ sps: [UInt8], _ pps: [UInt8]) {
        var desc: CMVideoFormatDescription?
        let result = sps.withUnsafeBufferPointer { s in
            pps.withUnsafeBufferPointer { p in
                CMVideoFormatDescriptionCreateFromH264ParameterSets(
                    allocator: nil, parameterSetCount: 2,
                    parameterSetPointers: [s.baseAddress!, p.baseAddress!],
                    parameterSetSizes: [s.count, p.count],
                    nalUnitHeaderLength: 4, formatDescriptionOut: &desc)
            }
        }
        guard result == noErr, let desc else { return AppLog.write("Bad video format: \(result)") }
        let size = CMVideoFormatDescriptionGetDimensions(desc)
        AppLog.write("Video \(size.width)x\(size.height)")
        format = desc
        parameterSets = [sps, pps]
        needsKeyframe = true
    }

    private func makeSample(_ avcc: [UInt8], _ format: CMVideoFormatDescription,
                            _ isKeyframe: Bool) -> CMSampleBuffer? {
        var block: CMBlockBuffer?
        guard CMBlockBufferCreateWithMemoryBlock(
            allocator: nil, memoryBlock: nil, blockLength: avcc.count, blockAllocator: nil,
            customBlockSource: nil, offsetToData: 0, dataLength: avcc.count,
            flags: kCMBlockBufferAssureMemoryNowFlag, blockBufferOut: &block) == noErr,
            let block,
            CMBlockBufferReplaceDataBytes(with: avcc, blockBuffer: block,
                                          offsetIntoDestination: 0, dataLength: avcc.count) == noErr
        else { return nil }

        var timing = CMSampleTimingInfo(duration: .invalid,
                                        presentationTimeStamp: CMClockGetTime(CMClockGetHostTimeClock()),
                                        decodeTimeStamp: .invalid)
        var size = avcc.count
        var sample: CMSampleBuffer?
        guard CMSampleBufferCreateReady(
            allocator: nil, dataBuffer: block, formatDescription: format, sampleCount: 1,
            sampleTimingEntryCount: 1, sampleTimingArray: &timing,
            sampleSizeEntryCount: 1, sampleSizeArray: &size,
            sampleBufferOut: &sample) == noErr, let sample
        else { return nil }

        if let list = CMSampleBufferGetSampleAttachmentsArray(sample, createIfNecessary: true),
           CFArrayGetCount(list) > 0 {
            let dict = unsafeBitCast(CFArrayGetValueAtIndex(list, 0), to: CFMutableDictionary.self)
            CFDictionarySetValue(dict,
                Unmanaged.passUnretained(kCMSampleAttachmentKey_DisplayImmediately).toOpaque(),
                Unmanaged.passUnretained(kCFBooleanTrue).toOpaque())
            if !isKeyframe {
                CFDictionarySetValue(dict,
                    Unmanaged.passUnretained(kCMSampleAttachmentKey_NotSync).toOpaque(),
                    Unmanaged.passUnretained(kCFBooleanTrue).toOpaque())
            }
        }
        return sample
    }
}
