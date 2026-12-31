import Foundation

/// The messages of PC Display's bridge that the player uses: protobuf, as in its eyepiece-rpc.proto (version 4).
enum PlayerMessages {
    static let version = 4

    enum Answer: Equatable {
        case info(version: Int, width: Int, height: Int)
        /// 0 if the goggles are ready for video.
        case configured(status: Int)
        case shown(pts: UInt64, dropped: Int)
        case needsKeyframe
        case log(String)
        case other
    }

    static func ping(_ time: UInt64) -> [UInt8] { message(51, number(1, time)) }

    /// H.264 for the whole panel.
    static func configure(id: Int) -> [UInt8] { bytes(1, Array(String(id).utf8)) + message(65, []) }

    static func video(_ unit: [UInt8], pts: UInt64, isKeyframe: Bool) -> [UInt8] {
        message(50, number(1, pts) + number(3, isKeyframe ? 1 : 0) + bytes(4, unit))
    }

    static func answer(_ b: [UInt8]) -> Answer? {
        guard let fields = fields(b) else { return nil }
        for (field, value) in fields {
            guard case .bytes(let body) = value, let inner = self.fields(body) else { continue }
            func int(_ wanted: Int) -> UInt64 {
                for case (wanted, .number(let n)) in inner { return n }
                return 0
            }
            switch field {
            case 59: return .info(version: Int(int(1)), width: Int(int(2)), height: Int(int(3)))
            case 66: return .configured(status: Int(int(2)))
            case 58: return .shown(pts: int(1), dropped: Int(int(7)))
            case 60: return .needsKeyframe
            case 32:
                for case (1, .bytes(let text)) in inner { return .log(String(decoding: text, as: UTF8.self)) }
            default: continue
            }
        }
        return .other
    }

    // MARK: Protobuf

    private enum Value { case number(UInt64), bytes([UInt8]) }

    private static func varint(_ value: UInt64) -> [UInt8] {
        var v = value, out: [UInt8] = []
        while v >= 0x80 {
            out.append(UInt8(v & 0x7F) | 0x80)
            v >>= 7
        }
        return out + [UInt8(v)]
    }

    private static func number(_ field: UInt64, _ value: UInt64) -> [UInt8] {
        value == 0 ? [] : varint(field << 3) + varint(value)
    }

    private static func bytes(_ field: UInt64, _ value: [UInt8]) -> [UInt8] {
        varint(field << 3 | 2) + varint(UInt64(value.count)) + value
    }

    private static func message(_ field: UInt64, _ body: [UInt8]) -> [UInt8] { bytes(field, body) }

    private static func fields(_ b: [UInt8]) -> [(Int, Value)]? {
        var i = 0, out: [(Int, Value)] = []
        func varint() -> UInt64? {
            var v: UInt64 = 0, shift: UInt64 = 0
            while i < b.count, shift < 64 {
                let byte = b[i]
                i += 1
                v |= UInt64(byte & 0x7F) << shift
                if byte < 0x80 { return v }
                shift += 7
            }
            return nil
        }
        while i < b.count {
            guard let key = varint() else { return nil }
            let field = Int(key >> 3)
            switch key & 7 {
            case 0:
                guard let v = varint() else { return nil }
                out.append((field, .number(v)))
            case 1, 5:
                i += key & 7 == 1 ? 8 : 4
            case 2:
                guard let size = varint(), size <= UInt64(b.count - i) else { return nil }
                out.append((field, .bytes(Array(b[i..<i + Int(size)]))))
                i += Int(size)
            default: return nil
            }
        }
        return i == b.count ? out : nil
    }
}
