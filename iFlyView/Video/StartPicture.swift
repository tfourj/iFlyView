import Foundation

/// Makes a plain gray H.264 keyframe for a stream that has none. The goggles' Wi-Fi encoder only refreshes the picture
/// bit by bit, but iOS can't start decoding without a keyframe. After this one, the refresh fills in the real picture.
struct StartPicture {
    private let sps: SequenceParameters
    private let pps: PictureParameters

    /// Nil if the stream uses something this can't write.
    init?(sps: [UInt8], pps: [UInt8]) {
        guard let sps = SequenceParameters(sps), let pps = PictureParameters(pps) else { return nil }
        self.sps = sps
        self.pps = pps
    }

    /// A keyframe is picture 0, so only picture 1 can follow it. The numbers wrap, so one comes along soon.
    func canPrecede(_ slice: ArraySlice<UInt8>) -> Bool {
        var bits = BitReader(nal: slice.prefix(32))
        _ = bits.exp()      // first macroblock
        _ = bits.exp()      // slice type
        _ = bits.exp()      // picture parameters
        return bits.read(sps.frameNumberBits) == 1 && !bits.isPastEnd
    }

    func keyframe() -> [UInt8] {
        var header = BitWriter()
        header.exp(0)       // first macroblock
        header.exp(7)       // all slices are intra
        header.exp(pps.id)
        header.write(0, bits: sps.frameNumberBits)
        header.exp(0)       // keyframe id
        if let bits = sps.orderBits {
            header.write(0, bits: bits)
            if pps.hasOrderDelta { header.exp(0) }
        }
        header.write(0, bits: 2)    // show earlier pictures, not a long-term reference
        header.exp(0)       // quality as in the parameters
        if pps.hasDeblockingControl { header.exp(1) }   // off
        while header.bitCount % 8 != 0 { header.write(1, bits: 1) }

        var coder = ArithmeticCoder(writer: header, quality: pps.quality)
        let count = sps.columns * sps.rows
        for index in 0..<count {
            let hasLeft = index % sps.columns > 0, hasTop = index >= sps.columns
            // 16x16 intra, no detail, predicted from the average of its neighbors: gray all over.
            coder.encode(1, context: 3 + (hasLeft ? 1 : 0) + (hasTop ? 1 : 0))
            coder.encodeTerminate(false)
            coder.encode(0, context: 6)
            coder.encode(0, context: 7)
            coder.encode(1, context: 9)
            coder.encode(0, context: 10)
            coder.encode(0, context: 64)    // color predicted the same way
            coder.encode(0, context: 60)    // same quality
            coder.encode(0, context: 85 + (hasLeft ? 0 : 1) + (hasTop ? 0 : 2))
            coder.encodeTerminate(index == count - 1)
        }
        return [0x65] + escaped(coder.finish())
    }

    /// Start codes must not appear inside a NAL unit.
    private func escaped(_ bytes: [UInt8]) -> [UInt8] {
        var out: [UInt8] = []
        var zeros = 0
        for byte in bytes {
            if zeros >= 2, byte <= 3 {
                out.append(3)
                zeros = 0
            }
            out.append(byte)
            zeros = byte == 0 ? zeros + 1 : 0
        }
        return out
    }
}

// MARK: - Parameters

private struct SequenceParameters {
    var frameNumberBits = 0
    /// Nil if the display order follows from the frame numbers.
    var orderBits: Int?
    var columns = 0
    var rows = 0

    init?(_ nal: [UInt8]) {
        var bits = BitReader(nal: nal[...])
        let profile = bits.read(8)
        _ = bits.read(16)       // constraints, level
        _ = bits.exp()          // id
        if [100, 110, 122, 244, 44, 83, 86, 118, 128].contains(profile) {
            guard bits.exp() == 1 else { return nil }   // 4:2:0
            _ = bits.exp()      // bit depths
            _ = bits.exp()
            _ = bits.read(1)
            guard bits.read(1) == 0 else { return nil } // no scaling lists
        }
        frameNumberBits = bits.exp() + 4
        switch bits.exp() {
        case 0: orderBits = bits.exp() + 4
        case 2: orderBits = nil
        default: return nil
        }
        _ = bits.exp()          // reference frames
        _ = bits.read(1)
        columns = bits.exp() + 1
        rows = bits.exp() + 1
        guard bits.read(1) == 1, !bits.isPastEnd else { return nil }    // not interlaced
        guard frameNumberBits <= 16, columns <= 512, rows <= 512 else { return nil }
    }
}

private struct PictureParameters {
    var id = 0
    var hasOrderDelta = false
    var quality = 0
    var hasDeblockingControl = false

    init?(_ nal: [UInt8]) {
        var bits = BitReader(nal: nal[...])
        id = bits.exp()
        _ = bits.exp()
        guard bits.read(1) == 1 else { return nil }     // CABAC
        hasOrderDelta = bits.read(1) == 1
        guard bits.exp() == 0 else { return nil }       // one slice group
        _ = bits.exp()          // reference counts
        _ = bits.exp()
        _ = bits.read(3)        // weighted prediction
        let code = bits.exp()
        quality = 26 + (code % 2 == 1 ? (code + 1) / 2 : -(code / 2))
        _ = bits.exp()
        _ = bits.exp()
        hasDeblockingControl = bits.read(1) == 1
        guard !bits.isPastEnd, (0...51).contains(quality) else { return nil }
    }
}

// MARK: - Bits

private struct BitReader {
    private var bytes: [UInt8] = []
    private var position = 0
    var isPastEnd: Bool { position > bytes.count * 8 }

    /// Skips the NAL header and removes the bytes added to avoid start codes.
    init(nal: ArraySlice<UInt8>) {
        var zeros = 0
        for byte in nal.dropFirst() {
            if zeros >= 2, byte == 3 { zeros = 0; continue }
            bytes.append(byte)
            zeros = byte == 0 ? zeros + 1 : 0
        }
    }

    mutating func read(_ count: Int) -> Int {
        var value = 0
        for _ in 0..<count {
            let byte = position / 8
            value = value << 1 | (byte < bytes.count ? Int(bytes[byte] >> (7 - position % 8)) & 1 : 0)
            position += 1
        }
        return value
    }

    /// An Exp-Golomb number.
    mutating func exp() -> Int {
        var zeros = 0
        while !isPastEnd, zeros < 32, read(1) == 0 { zeros += 1 }
        return (1 << zeros) - 1 + read(zeros)
    }
}

private struct BitWriter {
    private(set) var bytes: [UInt8] = []
    private(set) var bitCount = 0

    mutating func write(_ value: Int, bits: Int) {
        for shift in (0..<bits).reversed() {
            if bitCount % 8 == 0 { bytes.append(0) }
            bytes[bytes.count - 1] |= UInt8(value >> shift & 1) << (7 - bitCount % 8)
            bitCount += 1
        }
    }

    mutating func exp(_ value: Int) {
        let length = (value + 1).bitWidth - (value + 1).leadingZeroBitCount
        write(value + 1, bits: length * 2 - 1)
    }
}

/// CABAC, H.264 section 9.3.4.
private struct ArithmeticCoder {
    private var writer: BitWriter
    private var low = 0
    private var range = 510
    private var outstanding = 0
    private var isFirst = true
    private var contexts: [Int: (state: Int, likely: Int)] = [:]

    /// Start values of the contexts a plain keyframe uses.
    private static let start: [Int: (Int, Int)] = [
        3: (20, -15), 4: (2, 54), 5: (3, 74), 6: (-28, 127), 7: (-23, 104), 9: (-1, 54), 10: (7, 51),
        60: (0, 41), 64: (-9, 83), 85: (-17, 123), 86: (-12, 115), 87: (-16, 122), 88: (-11, 115),
    ]

    init(writer: BitWriter, quality: Int) {
        self.writer = writer
        for (index, (slope, offset)) in Self.start {
            let value = min(max(1, (slope * quality) >> 4 + offset), 126)
            contexts[index] = value <= 63 ? (63 - value, 0) : (value - 64, 1)
        }
    }

    mutating func encode(_ bit: Int, context index: Int) {
        guard var context = contexts[index] else { return }
        let small = Self.ranges[context.state][range >> 6 & 3]
        range -= small
        if bit == context.likely {
            context.state = min(context.state + 1, 62)
        } else {
            low += range
            range = small
            if context.state == 0 { context.likely = 1 - context.likely }
            context.state = Self.unlikelyNext[context.state]
        }
        contexts[index] = context
        renormalize()
    }

    mutating func encodeTerminate(_ isEnd: Bool) {
        range -= 2
        if isEnd {
            low += range
            range = 2
        }
        renormalize()
    }

    mutating func finish() -> [UInt8] {
        put(low >> 9 & 1)
        writer.write(low >> 7 & 3 | 1, bits: 2)     // its last bit ends the slice
        return writer.bytes
    }

    private mutating func renormalize() {
        while range < 256 {
            if low < 256 {
                put(0)
            } else if low >= 512 {
                low -= 512
                put(1)
            } else {
                low -= 256
                outstanding += 1
            }
            range <<= 1
            low <<= 1
        }
    }

    private mutating func put(_ bit: Int) {
        if isFirst { isFirst = false } else { writer.write(bit, bits: 1) }
        while outstanding > 0 {
            writer.write(1 - bit, bits: 1)
            outstanding -= 1
        }
    }

    private static let unlikelyNext = [
        0, 0, 1, 2, 2, 4, 4, 5, 6, 7, 8, 9, 9, 11, 11, 12, 13, 13, 15, 15, 16, 16, 18, 18, 19, 19, 21, 21, 22, 22, 23,
        24, 24, 25, 26, 26, 27, 27, 28, 29, 29, 30, 30, 30, 31, 32, 32, 33, 33, 33, 34, 34, 35, 35, 35, 36, 36, 36, 37,
        37, 37, 38, 38, 63,
    ]

    private static let ranges: [[Int]] = [
        [128, 176, 208, 240], [128, 167, 197, 227], [128, 158, 187, 216], [123, 150, 178, 205],
        [116, 142, 169, 195], [111, 135, 160, 185], [105, 128, 152, 175], [100, 122, 144, 166],
        [95, 116, 137, 158], [90, 110, 130, 150], [85, 104, 123, 142], [81, 99, 117, 135],
        [77, 94, 111, 128], [73, 89, 105, 122], [69, 85, 100, 116], [66, 80, 95, 110],
        [62, 76, 90, 104], [59, 72, 86, 99], [56, 69, 81, 94], [53, 65, 77, 89],
        [51, 62, 73, 85], [48, 59, 69, 80], [46, 56, 66, 76], [43, 53, 63, 72],
        [41, 50, 59, 69], [39, 48, 56, 65], [37, 45, 54, 62], [35, 43, 51, 59],
        [33, 41, 48, 56], [32, 39, 46, 53], [30, 37, 43, 50], [29, 35, 41, 48],
        [27, 33, 39, 45], [26, 31, 37, 43], [24, 30, 35, 41], [23, 28, 33, 39],
        [22, 27, 32, 37], [21, 26, 30, 35], [20, 24, 29, 33], [19, 23, 27, 31],
        [18, 22, 26, 30], [17, 21, 25, 28], [16, 20, 23, 27], [15, 19, 22, 25],
        [14, 18, 21, 24], [14, 17, 20, 23], [13, 16, 19, 22], [12, 15, 18, 21],
        [12, 14, 17, 20], [11, 14, 16, 19], [11, 13, 15, 18], [10, 12, 15, 17],
        [10, 12, 14, 16], [9, 11, 13, 15], [9, 11, 12, 14], [8, 10, 12, 14],
        [8, 9, 11, 13], [7, 9, 11, 12], [7, 9, 10, 12], [7, 8, 10, 11],
        [6, 8, 9, 11], [6, 7, 9, 10], [6, 7, 8, 9], [2, 2, 2, 2],
    ]
}
