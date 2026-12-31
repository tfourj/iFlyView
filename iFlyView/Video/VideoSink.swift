import AVFoundation
import Combine
import CoreMedia
import UIKit
import VideoToolbox

/// Turns Annex-B access units into sample buffers and shows them.
/// They are decoded inside AVSampleBufferDisplayLayer, or by FrameDecoder if chosen in Advanced.
final class VideoSink: ObservableObject {
    @Published private(set) var recordingSince: Date?
    /// Set once the first picture of a session is shown.
    @Published private(set) var pictureSize: CGSize?
    /// Short result text after a recording ends.
    @Published var notice: String?

    let layer: AVSampleBufferDisplayLayer
    let pip: PictureInPicture
    let feed = StatsFeed()
    private let renderer: AVSampleBufferVideoRenderer
    private let queue = DispatchQueue(label: "video", qos: .userInteractive)
    private var format: CMVideoFormatDescription?
    private var parameterSets: [[UInt8]] = []
    private var needsKeyframe = true
    /// Set if the stream has no keyframes to wait for.
    private var makesKeyframe = false
    private var hasPicture = false
    /// Off from the end of a session to the start of the next, so that late frames don't cover the status.
    private var isRunning = true
    /// Shown while there is no video.
    private var status = "Not Connected"
    private var recorder: Recorder?
    private var settings = VideoSettings.current
    private var settingsObserver: NSObjectProtocol?
    /// Only set while VideoToolbox is in use.
    private var decoder: FrameDecoder?
    private var activeDecoder: VideoDecoder?
    private var imageFormat: CMVideoFormatDescription?
    private var pacer = FramePacer()
    private var meter = StatsMeter()

    init() {
        layer = AVSampleBufferDisplayLayer()
        renderer = layer.sampleBufferRenderer
        layer.videoGravity = .resizeAspect
        pip = PictureInPicture(layer: layer)
        settingsObserver = NotificationCenter.default.addObserver(
            forName: UserDefaults.didChangeNotification, object: nil, queue: nil
        ) { [weak self] _ in
            let new = VideoSettings.current
            self?.queue.async { self?.settings = new }
        }
    }

    func enqueue(accessUnit: [UInt8]) {
        let arrival = CMClockGetTime(CMClockGetHostTimeClock())
        queue.async { self.process(accessUnit, arrival: arrival) }
    }

    /// Call when a session starts. `makesKeyframe` starts streams that have no keyframe with a made-up one.
    func reset(makesKeyframe: Bool = false) {
        queue.async {
            self.makesKeyframe = makesKeyframe
            self.needsKeyframe = true
            self.meter = StatsMeter()
            self.parameterSets = []
            self.hasPicture = false
            self.isRunning = true
            DispatchQueue.main.async { self.pictureSize = nil }
            self.showStatus()
        }
    }

    /// Replaces the last picture when the goggles are gone. Call from the main thread.
    func linkChanged(to state: LinkState) {
        // On the home screen the last picture fades out first.
        let delay = state == .disconnected && !pip.isActive ? 0.5 : 0
        queue.async {
            switch state {
            case .disconnected:
                self.status = "Not Connected"
                self.isRunning = false
                self.hasPicture = false
            case .connecting: self.status = "Connecting"
            case .connected: self.status = "Waiting for Video"
            case .live: return
            }
            self.queue.asyncAfter(deadline: .now() + delay) { self.showStatus() }
        }
    }

    /// Gives Picture in Picture something to show before the first session.
    func showStatusIfEmpty() { queue.async { self.showStatus() } }

    private func showStatus() {
        guard !hasPicture else { return }
        renderer.flush(removingDisplayedImage: true) { [weak self] in
            self?.queue.async {
                guard let self, !self.hasPicture else { return }
                let size = self.format.map(CMVideoFormatDescriptionGetDimensions)
                    ?? CMVideoDimensions(width: 1920, height: 1080)
                let time = CMClockGetTime(CMClockGetHostTimeClock())
                guard let image = StatusPicture.make(self.status, size: CGSize(width: Int(size.width),
                                                                               height: Int(size.height))),
                      let sample = self.makeSample(image, time: time) else { return }
                Self.set(kCMSampleAttachmentKey_DisplayImmediately, on: sample)
                self.renderer.enqueue(sample)
            }
        }
    }

    /// For the stats, in percent.
    func setPackets(lost: Double, repeated: Double) {
        queue.async { self.meter.setPackets(lost: lost, repeated: repeated) }
    }

    /// Call when the stream breaks off and goes on later. The last picture stays.
    func restart() {
        queue.async { self.needsKeyframe = true }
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

    private func process(_ unit: [UInt8], arrival: CMTime) {
        guard isRunning else { return }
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
                avcc += lengthPrefixed(nal)
            default: break      // 9 = end-of-frame delimiter
            }
        }

        if let sps, let pps, [sps, pps] != parameterSets { updateFormat(sps, pps) }
        guard !avcc.isEmpty, let format else { return }
        if makesKeyframe, !isKeyframe {
            if needsKeyframe { insertKeyframe(before: unit, arrival: arrival) }
            // Only for the file, so that the picture on screen stays as it is.
            if let recorder, recorder.needsKeyframe { startRecorder(recorder, before: unit, arrival: arrival) }
        }
        play(avcc, format, isKeyframe: isKeyframe, size: unit.count, arrival: arrival)
    }

    private func insertKeyframe(before unit: [UInt8], arrival: CMTime) {
        guard let format, let keyframe = makeKeyframe(before: unit) else { return }
        AppLog.write("Starting without a keyframe")
        play(keyframe, format, isKeyframe: true, size: keyframe.count, arrival: justBefore(arrival))
    }

    private func startRecorder(_ recorder: Recorder, before unit: [UInt8], arrival: CMTime) {
        guard let format, let keyframe = makeKeyframe(before: unit),
              let sample = makeSample(keyframe, format, true, time: justBefore(arrival)) else { return }
        AppLog.write("Recording without a keyframe")
        recorder.append(sample, format: format, isKeyframe: true)
    }

    /// A gray keyframe. Nil if this frame can't follow one, which is possible about twice a second.
    private func makeKeyframe(before unit: [UInt8]) -> [UInt8]? {
        guard parameterSets.count == 2, let picture = StartPicture(sps: parameterSets[0], pps: parameterSets[1]),
              let slice = splitNALs(unit).first(where: { ($0.first ?? 0) & 0x1F == 1 }), picture.canPrecede(slice)
        else { return nil }
        return lengthPrefixed(picture.keyframe()[...])
    }

    /// Two frames can't share a time.
    private func justBefore(_ time: CMTime) -> CMTime { CMTimeSubtract(time, CMTime(value: 1, timescale: 1000)) }

    private func lengthPrefixed(_ nal: ArraySlice<UInt8>) -> [UInt8] {
        let n = UInt32(nal.count)
        return [UInt8(n >> 24), UInt8(n >> 16 & 0xFF), UInt8(n >> 8 & 0xFF), UInt8(n & 0xFF)] + nal
    }

    /// Decodes and shows one frame.
    private func play(_ avcc: [UInt8], _ format: CMVideoFormatDescription, isKeyframe: Bool, size: Int,
                      arrival: CMTime) {
        if meter.arrived(size: size, isKeyframe: isKeyframe, at: arrival.seconds) { publishStats() }
        if renderer.status == .failed || renderer.requiresFlushToResumeDecoding {
            if !needsKeyframe { AppLog.write("Decoder reset: \(renderer.error?.localizedDescription ?? "flush needed")") }
            renderer.flush()
            if decoder == nil { needsKeyframe = true }
        }
        // Decoding can only start at a keyframe, so a new choice waits for the next one.
        if isKeyframe, activeDecoder != settings.decoder { startDecoder(for: format) }
        if needsKeyframe {
            guard isKeyframe else { return }
            needsKeyframe = false
        }
        guard let sample = makeSample(avcc, format, isKeyframe, time: arrival) else { return }
        recorder?.append(sample, format: format, isKeyframe: isKeyframe)

        let showTime = settings.isSmooth
            ? CMTime(seconds: pacer.time(for: arrival.seconds), preferredTimescale: 1_000_000) : nil
        if let decoder {
            decode(sample, with: decoder, showTime: showTime)
        } else {
            show(sample, at: showTime)
        }
    }

    private func startDecoder(for format: CMVideoFormatDescription) {
        activeDecoder = settings.decoder
        decoder = settings.decoder == .videoToolbox ? FrameDecoder(format: format) : nil
        renderer.flush()
        let name = decoder.map { "VideoToolbox, \($0.isHardware ? "hardware" : "software")" } ?? "Automatic"
        meter.setDecoder(name)
        AppLog.write("Decoder: \(name)")
    }

    private func decode(_ sample: CMSampleBuffer, with decoder: FrameDecoder, showTime: CMTime?) {
        decoder.decode(sample) { [weak self] status, image, seconds in
            self?.queue.async {
                guard let self, self.decoder === decoder, self.isRunning else { return }
                guard status == noErr, let image else {
                    self.decodeFailed(status)
                    return
                }
                self.meter.decoded(in: seconds)
                let time = CMSampleBufferGetPresentationTimeStamp(sample)
                if let frame = self.makeSample(image, time: time) { self.show(frame, at: showTime) }
            }
        }
    }

    private func decodeFailed(_ status: OSStatus) {
        meter.failed()
        // Other errors affect single frames. Without a session, nothing can be decoded.
        guard status == kVTInvalidSessionErr || status == kVTVideoDecoderMalfunctionErr else { return }
        AppLog.write("Decoder stopped: \(status)")
        activeDecoder = nil
        needsKeyframe = true
    }

    /// Shows a frame at a time, or as soon as possible.
    private func show(_ sample: CMSampleBuffer, at time: CMTime?) {
        if !hasPicture, let format {
            hasPicture = true
            let size = CMVideoFormatDescriptionGetDimensions(format)
            DispatchQueue.main.async { self.pictureSize = CGSize(width: Int(size.width), height: Int(size.height)) }
        }
        guard let time else {
            Self.set(kCMSampleAttachmentKey_DisplayImmediately, on: sample)
            renderer.enqueue(sample)
            return
        }
        var timing = CMSampleTimingInfo(duration: .invalid, presentationTimeStamp: time, decodeTimeStamp: .invalid)
        var copy: CMSampleBuffer?
        CMSampleBufferCreateCopyWithNewTiming(allocator: nil, sampleBuffer: sample, sampleTimingEntryCount: 1,
                                              sampleTimingArray: &timing, sampleBufferOut: &copy)
        if let copy { renderer.enqueue(copy) }
    }

    private func publishStats() {
        guard settings.showsStats else { return }
        let stats = meter.stats
        DispatchQueue.main.async { self.feed.stats = stats }
        renderer.loadVideoPerformanceMetrics { [weak self] metrics in
            guard let self, let metrics else { return }
            self.queue.async { self.meter.setDropped(metrics.numberOfDroppedFrames) }
        }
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
        activeDecoder = nil
        meter.setFormat(width: size.width, height: size.height, sps: sps)
    }

    private func makeSample(_ avcc: [UInt8], _ format: CMVideoFormatDescription, _ isKeyframe: Bool,
                            time: CMTime) -> CMSampleBuffer? {
        var block: CMBlockBuffer?
        guard CMBlockBufferCreateWithMemoryBlock(
            allocator: nil, memoryBlock: nil, blockLength: avcc.count, blockAllocator: nil,
            customBlockSource: nil, offsetToData: 0, dataLength: avcc.count,
            flags: kCMBlockBufferAssureMemoryNowFlag, blockBufferOut: &block) == noErr,
            let block,
            CMBlockBufferReplaceDataBytes(with: avcc, blockBuffer: block,
                                          offsetIntoDestination: 0, dataLength: avcc.count) == noErr
        else { return nil }

        var timing = CMSampleTimingInfo(duration: .invalid, presentationTimeStamp: time, decodeTimeStamp: .invalid)
        var size = avcc.count
        var sample: CMSampleBuffer?
        guard CMSampleBufferCreateReady(
            allocator: nil, dataBuffer: block, formatDescription: format, sampleCount: 1,
            sampleTimingEntryCount: 1, sampleTimingArray: &timing,
            sampleSizeEntryCount: 1, sampleSizeArray: &size,
            sampleBufferOut: &sample) == noErr, let sample
        else { return nil }

        if !isKeyframe { Self.set(kCMSampleAttachmentKey_NotSync, on: sample) }
        return sample
    }

    private func makeSample(_ image: CVImageBuffer, time: CMTime) -> CMSampleBuffer? {
        if imageFormat.map({ CMVideoFormatDescriptionMatchesImageBuffer($0, imageBuffer: image) }) != true {
            imageFormat = nil
            CMVideoFormatDescriptionCreateForImageBuffer(allocator: nil, imageBuffer: image,
                                                         formatDescriptionOut: &imageFormat)
        }
        guard let imageFormat else { return nil }
        var timing = CMSampleTimingInfo(duration: .invalid, presentationTimeStamp: time, decodeTimeStamp: .invalid)
        var sample: CMSampleBuffer?
        CMSampleBufferCreateReadyWithImageBuffer(allocator: nil, imageBuffer: image, formatDescription: imageFormat,
                                                 sampleTiming: &timing, sampleBufferOut: &sample)
        return sample
    }

    private static func set(_ key: CFString, on sample: CMSampleBuffer) {
        guard let list = CMSampleBufferGetSampleAttachmentsArray(sample, createIfNecessary: true),
              CFArrayGetCount(list) > 0 else { return }
        let dict = unsafeBitCast(CFArrayGetValueAtIndex(list, 0), to: CFMutableDictionary.self)
        CFDictionarySetValue(dict, Unmanaged.passUnretained(key).toOpaque(),
                             Unmanaged.passUnretained(kCFBooleanTrue).toOpaque())
    }
}
