import CoreVideo
import UIKit

/// The goggles outline with a text below it, as a video frame. Picture in Picture shows it while there is no video,
/// because its window can't show the home screen.
enum StatusPicture {
    static func make(_ text: String, size: CGSize) -> CVPixelBuffer? {
        let attributes = [kCVPixelBufferIOSurfacePropertiesKey: [:], kCVPixelBufferCGBitmapContextCompatibilityKey: true]
            as CFDictionary
        var buffer: CVPixelBuffer?
        CVPixelBufferCreate(nil, Int(size.width), Int(size.height), kCVPixelFormatType_32BGRA, attributes, &buffer)
        guard let buffer else { return nil }
        CVPixelBufferLockBaseAddress(buffer, [])
        defer { CVPixelBufferUnlockBaseAddress(buffer, []) }
        guard let context = CGContext(
            data: CVPixelBufferGetBaseAddress(buffer), width: Int(size.width), height: Int(size.height),
            bitsPerComponent: 8, bytesPerRow: CVPixelBufferGetBytesPerRow(buffer), space: CGColorSpaceCreateDeviceRGB(),
            bitmapInfo: CGImageAlphaInfo.premultipliedFirst.rawValue | CGBitmapInfo.byteOrder32Little.rawValue)
        else { return nil }

        // From the top left, like UIKit.
        context.translateBy(x: 0, y: size.height)
        context.scaleBy(x: 1, y: -1)
        context.setFillColor(UIColor.black.cgColor)
        context.fill(CGRect(origin: .zero, size: size))
        drawOutline(in: context, size: size)
        drawText(text, in: context, size: size)
        return buffer
    }

    private static func drawOutline(in context: CGContext, size: CGSize) {
        let box = GogglesOutline.viewBox, points = GogglesOutline.points
        let scale = size.height * 0.45 / box.height
        context.saveGState()
        context.translateBy(x: size.width / 2, y: size.height * 0.4)
        context.scaleBy(x: scale, y: scale)
        context.translateBy(x: -box.midX, y: -box.midY)
        context.addLines(between: stride(from: 0, to: points.count, by: 2).map {
            CGPoint(x: points[$0], y: points[$0 + 1])
        })
        context.closePath()
        context.setStrokeColor(UIColor(white: 0.6, alpha: 1).cgColor)
        context.setLineWidth(GogglesOutline.lineWidth)
        context.setLineJoin(.round)
        context.strokePath()
        context.restoreGState()
    }

    private static func drawText(_ text: String, in context: CGContext, size: CGSize) {
        let string = NSAttributedString(string: text, attributes: [
            .font: UIFont.systemFont(ofSize: size.height * 0.085, weight: .medium),
            .foregroundColor: UIColor(white: 0.8, alpha: 1)
        ])
        let width = string.size().width
        UIGraphicsPushContext(context)
        string.draw(at: CGPoint(x: (size.width - width) / 2, y: size.height * 0.74))
        UIGraphicsPopContext()
    }
}
