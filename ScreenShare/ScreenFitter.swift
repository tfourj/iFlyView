import CoreVideo
import ImageIO
import VideoToolbox

/// Turns pictures of the screen upright and fits them into a frame, with black bars where needed.
/// Works without Core Image: an extension only gets 50 MB of memory.
final class ScreenFitter {
    private let transfer: VTPixelTransferSession
    private let rotation: VTPixelRotationSession
    private let upright: CVPixelBufferPool
    private let sideways: CVPixelBufferPool

    init?(width: Int, height: Int) {
        var transfer: VTPixelTransferSession?, rotation: VTPixelRotationSession?
        VTPixelTransferSessionCreate(allocator: nil, pixelTransferSessionOut: &transfer)
        VTPixelRotationSessionCreate(nil, &rotation)
        guard let transfer, let rotation, let upright = Self.pool(width, height),
              let sideways = Self.pool(height, width) else { return nil }
        self.transfer = transfer
        self.rotation = rotation
        self.upright = upright
        self.sideways = sideways
        let settings = [
            kVTPixelTransferPropertyKey_ScalingMode: kVTScalingMode_Letterbox,
            kVTPixelTransferPropertyKey_DestinationColorPrimaries: kCVImageBufferColorPrimaries_ITU_R_709_2,
            kVTPixelTransferPropertyKey_DestinationTransferFunction: kCVImageBufferTransferFunction_ITU_R_709_2,
            kVTPixelTransferPropertyKey_DestinationYCbCrMatrix: kCVImageBufferYCbCrMatrix_ITU_R_709_2
        ]
        for (key, value) in settings { VTSessionSetProperty(transfer, key: key, value: value) }
    }

    deinit {
        VTPixelTransferSessionInvalidate(transfer)
        VTPixelRotationSessionInvalidate(rotation)
    }

    /// Scales first, because the screen has more pixels than the frame.
    func fit(_ screen: CVPixelBuffer, orientation: CGImagePropertyOrientation) -> CVPixelBuffer? {
        // Held sideways, the screen arrives the other way round than ImageIO's names say.
        let turn: CFString? = switch orientation {
        case .right, .rightMirrored: kVTRotation_CCW90
        case .left, .leftMirrored: kVTRotation_CW90
        case .down, .downMirrored: kVTRotation_180
        default: nil
        }
        let isSideways = turn == kVTRotation_CW90 || turn == kVTRotation_CCW90
        guard let scaled = Self.buffer(isSideways ? sideways : upright),
              VTPixelTransferSessionTransferImage(transfer, from: screen, to: scaled) == noErr else { return nil }
        guard let turn else { return scaled }
        guard let turned = Self.buffer(upright),
              VTSessionSetProperty(rotation, key: kVTPixelRotationPropertyKey_Rotation, value: turn) == noErr,
              VTPixelRotationSessionRotateImage(rotation, scaled, turned) == noErr else { return nil }
        return turned
    }

    private static func pool(_ width: Int, _ height: Int) -> CVPixelBufferPool? {
        let attributes: [CFString: Any] = [
            kCVPixelBufferPixelFormatTypeKey: kCVPixelFormatType_420YpCbCr8BiPlanarVideoRange,
            kCVPixelBufferWidthKey: width, kCVPixelBufferHeightKey: height,
            kCVPixelBufferIOSurfacePropertiesKey: [:] as CFDictionary
        ]
        var pool: CVPixelBufferPool?
        CVPixelBufferPoolCreate(nil, nil, attributes as CFDictionary, &pool)
        return pool
    }

    private static func buffer(_ pool: CVPixelBufferPool) -> CVPixelBuffer? {
        var buffer: CVPixelBuffer?
        CVPixelBufferPoolCreatePixelBuffer(nil, pool, &buffer)
        return buffer
    }
}
