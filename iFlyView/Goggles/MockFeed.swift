#if MOCKUP
import CoreGraphics
import CoreMedia
import UIKit
import VideoToolbox

/// Stands in for the goggles in the simulator: a drawn flight as 1080p H.264.
/// Only in builds made by design/mockup.sh.
final class MockFeed {
    private let send: ([UInt8]) -> Void
    private let queue = DispatchQueue(label: "mock feed")
    private var session: VTCompressionSession?
    private var pool: CVPixelBufferPool?
    private var timer: DispatchSourceTimer?
    private var count = 0

    init(send: @escaping ([UInt8]) -> Void) {
        self.send = send
        VTCompressionSessionCreate(allocator: nil, width: 1920, height: 1080, codecType: kCMVideoCodecType_H264,
                                   encoderSpecification: nil, imageBufferAttributes: nil,
                                   compressedDataAllocator: nil, outputCallback: nil, refcon: nil,
                                   compressionSessionOut: &session)
        guard let session else {
            AppLog.write("Mock: no encoder")
            return
        }
        VTSessionSetProperty(session, key: kVTCompressionPropertyKey_RealTime, value: kCFBooleanTrue)
        VTSessionSetProperty(session, key: kVTCompressionPropertyKey_AllowFrameReordering, value: kCFBooleanFalse)
        VTSessionSetProperty(session, key: kVTCompressionPropertyKey_MaxKeyFrameInterval, value: 6 as CFNumber)
        let attributes = [
            kCVPixelBufferPixelFormatTypeKey: kCVPixelFormatType_32BGRA,
            kCVPixelBufferWidthKey: 1920, kCVPixelBufferHeightKey: 1080,
            kCVPixelBufferIOSurfacePropertiesKey: [:] as CFDictionary
        ] as CFDictionary
        CVPixelBufferPoolCreate(nil, nil, attributes, &pool)
        let timer = DispatchSource.makeTimerSource(queue: queue)
        timer.schedule(deadline: .now(), repeating: 1.0 / 30)
        timer.setEventHandler { [weak self] in self?.encodeFrame() }
        timer.resume()
        self.timer = timer
    }

    private func encodeFrame() {
        guard let session, let pool else { return }
        var buffer: CVPixelBuffer?
        CVPixelBufferPoolCreatePixelBuffer(nil, pool, &buffer)
        guard let buffer else { return }
        CVPixelBufferLockBaseAddress(buffer, [])
        let info = CGImageAlphaInfo.premultipliedFirst.rawValue | CGBitmapInfo.byteOrder32Little.rawValue
        if let context = CGContext(data: CVPixelBufferGetBaseAddress(buffer), width: 1920, height: 1080,
                                   bitsPerComponent: 8, bytesPerRow: CVPixelBufferGetBytesPerRow(buffer),
                                   space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: info) {
            draw(context, time: Double(count) / 30)
        }
        CVPixelBufferUnlockBaseAddress(buffer, [])
        count += 1
        VTCompressionSessionEncodeFrame(
            session, imageBuffer: buffer, presentationTimeStamp: CMTime(value: Int64(count), timescale: 30),
            duration: .invalid, frameProperties: nil, infoFlagsOut: nil
        ) { [weak self] _, _, sample in
            guard let self, let sample else { return }
            self.queue.async { self.emit(sample) }
        }
    }

    /// A drawn flight over hills.
    private func draw(_ c: CGContext, time t: Double) {
        func color(_ r: Double, _ g: Double, _ b: Double) -> CGColor { CGColor(red: r, green: g, blue: b, alpha: 1) }
        c.saveGState()
        c.translateBy(x: 960, y: 540)
        c.rotate(by: 0.09 * sin(t * 0.9))
        c.scaleBy(x: 1.2, y: 1.2)
        c.translateBy(x: -960, y: -540 + 30 * sin(t * 1.3))
        let colors = [color(0.99, 0.74, 0.48), color(0.45, 0.62, 0.86), color(0.16, 0.3, 0.6)]
        let sky = CGGradient(colorsSpace: nil, colors: colors as CFArray, locations: [0, 0.45, 1])!
        c.drawLinearGradient(sky, start: CGPoint(x: 0, y: 480), end: CGPoint(x: 0, y: 1300),
                             options: [.drawsBeforeStartLocation, .drawsAfterEndLocation])
        c.setFillColor(color(1, 0.94, 0.78))
        c.fillEllipse(in: CGRect(x: 1230 - t * 8, y: 640, width: 130, height: 130))

        let layers: [(Double, Double, Double, CGColor)] = [
            (560, 90, 25, color(0.42, 0.47, 0.62)), (480, 80, 60, color(0.27, 0.39, 0.46)),
            (370, 70, 140, color(0.17, 0.36, 0.3)), (220, 60, 320, color(0.1, 0.27, 0.18))]
        for (index, layer) in layers.enumerated() {
            let (base, height, speed, fill) = layer
            c.beginPath()
            c.move(to: CGPoint(x: -400, y: -500))
            for x in stride(from: -400.0, through: 2320, by: 20) {
                let u = (x + t * speed) / (260 + Double(index) * 90) + Double(index) * 7
                c.addLine(to: CGPoint(x: x, y: base + height * (sin(u) + 0.5 * sin(u * 2.3 + 1))))
            }
            c.addLine(to: CGPoint(x: 2320, y: -500))
            c.closePath()
            c.setFillColor(fill)
            c.fillPath()
        }
        c.restoreGState()
    }

    /// Sends a frame as an Annex-B access unit, like the goggles do.
    private func emit(_ sample: CMSampleBuffer) {
        let startCode: [UInt8] = [0, 0, 0, 1]
        var unit: [UInt8] = []
        let list = CMSampleBufferGetSampleAttachmentsArray(sample, createIfNecessary: false) as? [[CFString: Any]]
        let isKeyframe = !(list?.first?[kCMSampleAttachmentKey_NotSync] as? Bool ?? false)
        if isKeyframe, let format = CMSampleBufferGetFormatDescription(sample) {
            for index in 0..<2 {
                var set: UnsafePointer<UInt8>?
                var size = 0
                CMVideoFormatDescriptionGetH264ParameterSetAtIndex(
                    format, parameterSetIndex: index, parameterSetPointerOut: &set, parameterSetSizeOut: &size,
                    parameterSetCountOut: nil, nalUnitHeaderLengthOut: nil)
                if let set { unit += startCode + Array(UnsafeBufferPointer(start: set, count: size)) }
            }
        }
        guard let block = CMSampleBufferGetDataBuffer(sample) else { return }
        var data = [UInt8](repeating: 0, count: CMBlockBufferGetDataLength(block))
        CMBlockBufferCopyDataBytes(block, atOffset: 0, dataLength: data.count, destination: &data)
        var start = 0
        while start + 4 <= data.count {
            let length = data[start..<start + 4].reduce(0) { $0 << 8 | Int($1) }
            unit += startCode + data[(start + 4)..<min(start + 4 + length, data.count)]
            start += 4 + length
        }
        send(unit)
    }
}

/// Keeps a nearly invisible dot in the corner changing. The simulator's recorder drops the first second or so
/// of an animation that follows a still screen.
final class RecorderKeepAlive: NSObject {
    private let dot = CALayer()
    private var link: CADisplayLink?

    override init() {
        super.init()
        dot.frame = CGRect(x: 0, y: 0, width: 2, height: 2)
        dot.zPosition = 1000
        dot.backgroundColor = UIColor.white.cgColor
        link = CADisplayLink(target: self, selector: #selector(tick))
        link?.add(to: .main, forMode: .common)
    }

    @objc private func tick() {
        if dot.superlayer == nil {
            let scene = UIApplication.shared.connectedScenes.first as? UIWindowScene
            scene?.windows.first?.layer.addSublayer(dot)
        }
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        dot.opacity = dot.opacity == 0 ? 0.02 : 0
        CATransaction.commit()
    }
}
#endif
