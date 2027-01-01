import Foundation

/// What the broadcast extension and the app tell each other, over a connection that stays inside the phone:
/// a type, the length of the body (32 bits, little endian) and the body.
enum ScreenShareFormat {
    static let port: UInt16 = 45_817
    static let headerSize = 5
    static let sizeLimit = 4 << 20
    /// Pictures that may be on their way to the goggles before the extension waits.
    static let windowSize = 3

    enum FromExtension: UInt8 { case frame = 1, keyframe = 2 }
    /// `start` has the bitrate, `taken` allows another picture, `end` has the reason as text.
    enum FromApp: UInt8 { case start = 1, taken = 2, needsKeyframe = 3, end = 4 }

    static func message(_ type: UInt8, _ body: [UInt8] = []) -> Data {
        Data([type] + number(body.count) + body)
    }

    static func number(_ value: Int) -> [UInt8] { [0, 8, 16, 24].map { UInt8(truncatingIfNeeded: value >> $0) } }

    static func number(_ bytes: some Collection<UInt8>) -> Int { bytes.reversed().reduce(0) { $0 << 8 | Int($1) } }
}

/// Cuts what arrives into messages.
struct ScreenShareReader {
    private var buffer: [UInt8] = []

    /// Nil if it isn't this format.
    mutating func feed(_ data: Data) -> [(type: UInt8, body: [UInt8])]? {
        buffer += data
        var messages: [(UInt8, [UInt8])] = [], start = 0
        while buffer.count - start >= ScreenShareFormat.headerSize {
            let body = start + ScreenShareFormat.headerSize
            let size = ScreenShareFormat.number(buffer[(start + 1)..<body])
            guard size <= ScreenShareFormat.sizeLimit else { return nil }
            guard buffer.count - body >= size else { break }
            messages.append((buffer[start], Array(buffer[body..<(body + size)])))
            start = body + size
        }
        buffer.removeFirst(start)
        return messages
    }
}
