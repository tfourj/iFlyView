import AVFoundation
import SwiftUI

/// How the video takes over from the home screen.
enum Reveal { case hidden, inside, zooming, full }

/// Shows the video layer. While it is revealed, the goggles outline is a window that grows until it fills the screen.
struct VideoView: UIViewRepresentable {
    static let zoomDuration = 0.95

    let layer: AVSampleBufferDisplayLayer
    let reveal: Reveal
    /// Where the outline is on the home screen, in global coordinates.
    let outline: CGRect
    let pictureSize: CGSize
    let isFilling: Bool

    func makeUIView(context: Context) -> VideoHost { VideoHost(video: layer) }

    func updateUIView(_ view: VideoHost, context: Context) {
        let gravity: AVLayerVideoGravity = isFilling ? .resizeAspectFill : .resizeAspect
        if layer.videoGravity != gravity { layer.videoGravity = gravity }
        view.outline = outline
        view.pictureSize = pictureSize
        view.show(reveal)
    }
}

final class VideoHost: UIView {
    var outline = CGRect.zero
    var pictureSize = CGSize.zero

    private let video: AVSampleBufferDisplayLayer
    /// Holds the video, so that the window can cut it while the line around it stays whole.
    private let container = CALayer()
    private let opening = CAShapeLayer()
    private let line = CAShapeLayer()
    private var reveal = Reveal.hidden

    init(video: AVSampleBufferDisplayLayer) {
        self.video = video
        super.init(frame: .zero)
        line.fillColor = nil
        line.strokeColor = UIColor.white.cgColor
        line.lineJoin = .round
        container.addSublayer(video)
        layer.addSublayer(container)
    }

    required init?(coder: NSCoder) { nil }

    override func layoutSubviews() {
        super.layoutSubviews()
        guard container.frame != bounds else { return }    // a layout pass must not end the zoom
        withoutAnimation {
            container.frame = bounds
            video.bounds = bounds
            place()
        }
    }

    func show(_ new: Reveal) {
        guard new != reveal else {
            if reveal == .inside { withoutAnimation(place) }
            return
        }
        reveal = new
        withoutAnimation(place)
        if new == .zooming { zoom() }
    }

    /// Puts everything where it is when nothing moves.
    private func place() {
        if reveal == .inside, let zoom = Zoom(outline: convert(outline, from: nil), video: videoRect, screen: bounds) {
            container.mask = opening
            opening.path = zoom.path(at: 0)
            video.position = zoom.videoCenter(at: 0)
            video.setAffineTransform(zoom.videoTransform(at: 0))
        } else {
            opening.removeAllAnimations()
            line.removeAllAnimations()
            line.removeFromSuperlayer()
            container.mask = nil
            video.position = CGPoint(x: bounds.midX, y: bounds.midY)
            video.setAffineTransform(.identity)
        }
    }

    private func zoom() {
        guard let zoom = Zoom(outline: convert(outline, from: nil), video: videoRect, screen: bounds) else { return }
        let steps = (0...60).map { CGFloat($0) / 60 }
        let paths = steps.map(zoom.path)
        withoutAnimation {
            container.mask = opening
            opening.path = paths.last
            line.path = paths.last
            line.opacity = 0
            layer.addSublayer(line)
        }
        CATransaction.begin()
        CATransaction.setCompletionBlock { [weak self] in
            guard let self, self.reveal == .zooming || self.reveal == .full else { return }
            self.withoutAnimation(self.place)
        }
        animate(opening, "path", paths)
        animate(line, "path", paths)
        animate(line, "lineWidth", steps.map { zoom.scale(at: $0) * GogglesOutline.lineWidth })
        animate(line, "opacity", steps.map { max(0, 1 - $0 * 2) })
        animate(video, "position", steps.map { NSValue(cgPoint: zoom.videoCenter(at: $0)) })
        animate(video, "transform", steps.map {
            NSValue(caTransform3D: CATransform3DMakeAffineTransform(zoom.videoTransform(at: $0)))
        })
        CATransaction.commit()
    }

    private func animate(_ layer: CALayer, _ key: String, _ values: [Any]) {
        let animation = CAKeyframeAnimation(keyPath: key)
        animation.values = values
        animation.duration = VideoView.zoomDuration
        layer.add(animation, forKey: "reveal.\(key)")
    }

    /// The part of the screen that the picture covers.
    private var videoRect: CGRect {
        guard pictureSize.width > 0, pictureSize.height > 0, video.videoGravity == .resizeAspect else { return bounds }
        return AVMakeRect(aspectRatio: pictureSize, insideRect: bounds)
    }

    private func withoutAnimation(_ change: () -> Void) {
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        change()
        CATransaction.commit()
    }
}

/// Where the outline and the video are during the zoom, from 0 to 1.
private struct Zoom {
    /// A point deep inside the goggles, which ends up in the middle of the screen.
    private static let core = CGPoint(x: 512, y: 560)
    private static let shape: CGPath = {
        let points = GogglesOutline.points
        let path = CGMutablePath()
        path.move(to: CGPoint(x: points[0], y: points[1]))
        for i in stride(from: 2, to: points.count, by: 2) { path.addLine(to: CGPoint(x: points[i], y: points[i + 1])) }
        path.closeSubpath()
        return path
    }()

    private let startScale: CGFloat
    private let endScale: CGFloat
    private let startCore: CGPoint
    private let endCenter: CGPoint
    private let startVideoScale: CGFloat

    init?(outline: CGRect, video: CGRect, screen: CGRect) {
        guard !outline.isEmpty, !video.isEmpty, !screen.isEmpty else { return nil }
        let box = GogglesOutline.viewBox
        startScale = outline.width / box.width
        startCore = CGPoint(x: outline.minX + (Self.core.x - box.minX) * startScale,
                            y: outline.minY + (Self.core.y - box.minY) * startScale)
        endCenter = CGPoint(x: screen.midX, y: screen.midY)
        startVideoScale = max(outline.width / video.width, outline.height / video.height) * 1.15
        endScale = Self.scale(covering: screen.size)
    }

    func scale(at time: CGFloat) -> CGFloat { startScale * pow(endScale / startScale, ease(time)) }

    func path(at time: CGFloat) -> CGPath {
        let scale = self.scale(at: time), core = mix(startCore, endCenter, ease(time))
        var transform = CGAffineTransform(translationX: core.x, y: core.y).scaledBy(x: scale, y: scale)
            .translatedBy(x: -Self.core.x, y: -Self.core.y)
        return Self.shape.copy(using: &transform) ?? Self.shape
    }

    /// Follows the middle of the outline while the video grows with it.
    func videoCenter(at time: CGFloat) -> CGPoint {
        let core = mix(startCore, endCenter, ease(time)), scale = self.scale(at: time)
        let middle = CGPoint(x: core.x + (GogglesOutline.viewBox.midX - Self.core.x) * scale,
                             y: core.y + (GogglesOutline.viewBox.midY - Self.core.y) * scale)
        func held(_ time: CGFloat) -> CGFloat { 1 - limitedScale(at: time) / freeScale(at: time) }
        return mix(middle, endCenter, min(1, (held(time) - held(0)) / (held(1) - held(0))))
    }

    /// Grows with the outline, then slows down smoothly into its full size.
    func videoTransform(at time: CGFloat) -> CGAffineTransform {
        guard time < 1, startVideoScale < 1 else { return .identity }
        let scale = limitedScale(at: time) / limitedScale(at: 1)
        return CGAffineTransform(scaleX: scale, y: scale)
    }

    private func freeScale(at time: CGFloat) -> CGFloat { startVideoScale * scale(at: time) / startScale }

    private func limitedScale(at time: CGFloat) -> CGFloat {
        let free = freeScale(at: time)
        return free / pow(1 + pow(free, 5), 1 / 5)
    }

    private func ease(_ time: CGFloat) -> CGFloat { time * time * (3 - 2 * time) }

    private func mix(_ a: CGPoint, _ b: CGPoint, _ part: CGFloat) -> CGPoint {
        CGPoint(x: a.x + (b.x - a.x) * part, y: a.y + (b.y - a.y) * part)
    }

    /// The size at which no edge of the outline is on screen any more.
    private static func scale(covering size: CGSize) -> CGFloat {
        var scale = max(size.width, size.height) / GogglesOutline.viewBox.width
        for _ in 0..<60 {
            let half = CGSize(width: size.width / scale / 2, height: size.height / scale / 2)
            let isCovered = stride(from: -1.0, through: 1.0, by: 0.1).allSatisfy { part in
                [CGPoint(x: core.x + half.width * part, y: core.y - half.height),
                 CGPoint(x: core.x + half.width * part, y: core.y + half.height),
                 CGPoint(x: core.x - half.width, y: core.y + half.height * part),
                 CGPoint(x: core.x + half.width, y: core.y + half.height * part)].allSatisfy { shape.contains($0) }
            }
            if isCovered { break }
            scale *= 1.05
        }
        return scale * 1.1
    }
}
