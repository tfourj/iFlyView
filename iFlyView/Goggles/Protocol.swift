import Foundation

// MARK: - DUML control frames (carried on the tunnel's control channel)

struct DumlFrame {
    var src: UInt8, dst: UInt8, seq: UInt16
    var isResponse: Bool, ackType: UInt8
    var cmdSet: UInt8, cmdId: UInt8
    var payload: [UInt8]

    static func crc8(_ bytes: ArraySlice<UInt8>) -> UInt8 {
        var c: UInt8 = 0x77
        for b in bytes {
            c ^= b
            for _ in 0..<8 { c = (c & 1) != 0 ? (c >> 1) ^ 0x8C : c >> 1 }
        }
        return c
    }

    private static let crc16Table: [UInt16] = (0..<256).map { byte in
        (0..<8).reduce(UInt16(byte)) { c, _ in (c & 1) != 0 ? (c >> 1) ^ 0x8408 : c >> 1 }
    }

    static func crc16(_ bytes: ArraySlice<UInt8>) -> UInt16 {
        crc16Table.withUnsafeBufferPointer { table in
            bytes.withUnsafeBufferPointer { bytes in
                var c: UInt16 = 0x3692
                for b in bytes { c = c >> 8 ^ table[Int(UInt8(truncatingIfNeeded: c) ^ b)] }
                return c
            }
        }
    }

    func encoded() -> [UInt8] {
        let n = 13 + payload.count
        var f: [UInt8] = [0x55, UInt8(n & 0xFF), UInt8(1 << 2 | (n >> 8) & 3)]
        f.append(Self.crc8(f[...]))
        f += [src, dst, UInt8(seq & 0xFF), UInt8(seq >> 8),
              (isResponse ? 0x80 : 0) | (ackType & 3) << 5, cmdSet, cmdId]
        f += payload
        let crc = Self.crc16(f[...])
        f += [UInt8(crc & 0xFF), UInt8(crc >> 8)]
        return f
    }

    /// What DJI's v1 format, the one of `encoded`, takes as payload.
    static let maxPayload = 1023 - 13

    /// The same message in DJI's v2 format, which holds up to 65535 bytes. Only for requests that want no answer.
    func encodedV2() -> [UInt8] {
        let n = 29 + payload.count
        func address(_ packed: UInt8) -> [UInt8] { [packed >> 5, packed & 0x1F] }
        var f: [UInt8] = [0x55, 0x18, 0x08, UInt8(n & 0xFF), UInt8(n >> 8), 0x60, 0]
        f.reserveCapacity(n)
        f += [UInt8(seq & 0xFF), UInt8(seq >> 8), 0, 0]
        // Each address is followed by a machine, which v1 doesn't have.
        f += [0] + address(src) + [0, 0, 0]
        f += [0] + address(dst) + [0, 0, 0]
        f.append(Self.crc8(f[...]))
        f += [cmdSet, cmdId, 0]
        f += payload
        let crc = Self.crc16(f[...])
        f += [UInt8(crc & 0xFF), UInt8(crc >> 8)]
        return f
    }

    init(src: UInt8, dst: UInt8, seq: UInt16, isResponse: Bool, ackType: UInt8,
         cmdSet: UInt8, cmdId: UInt8, payload: [UInt8]) {
        self.src = src; self.dst = dst; self.seq = seq
        self.isResponse = isResponse; self.ackType = ackType
        self.cmdSet = cmdSet; self.cmdId = cmdId; self.payload = payload
    }

    init?(_ b: [UInt8]) {
        guard b.count >= 13, b[0] == 0x55 else { return nil }
        let n = Int(b[1]) | Int(b[2] & 3) << 8
        guard n >= 13, n <= b.count,
              Self.crc8(b[0..<3]) == b[3],
              Self.crc16(b[0..<(n - 2)]) == UInt16(b[n - 2]) | UInt16(b[n - 1]) << 8
        else { return nil }
        self.init(src: b[4], dst: b[5], seq: UInt16(b[6]) | UInt16(b[7]) << 8,
                  isResponse: b[8] & 0x80 != 0, ackType: (b[8] >> 5) & 3,
                  cmdSet: b[9], cmdId: b[10], payload: Array(b[11..<(n - 2)]))
    }
}

extension DumlFrame {
    /// Parses the back-to-back frames in one control packet.
    static func parseAll(_ b: [UInt8]) -> [DumlFrame] {
        var frames: [DumlFrame] = []
        var i = 0
        while b.count - i >= 13 {
            guard let frame = DumlFrame(Array(b[i...])) else { i += 1; continue }
            frames.append(frame)
            i += 13 + frame.payload.count
        }
        return frames
    }
}

// MARK: - App side of the control channel

enum AppMessages {
    static let app: UInt8 = 0x02
    static let registrar: UInt8 = 0x3C

    /// "APP", as DJI Fly registers itself.
    static let register: [UInt8] =
        [0x17, 0, 0, 0x23, 0, 0x41, 0x50, 0x50, 0, 0, 0, 0, 0, 0x02]
    /// Version "1.21.1".
    static let version: [UInt8] =
        [0x1D, 0, 1, 0, 0, 0, 0, 1, 7, 0] + Array("1.21.1".utf8)
    static let heartbeatReply: [UInt8] = [0x1A, 0, 0, 0, 0]
    static let identityReply: [UInt8] = {
        var p = [UInt8](repeating: 0, count: 64)   // p[0] = status 0
        p[1] = 0x41; p[2] = 0x50; p[3] = 0x50      // name, 32 bytes from offset 1
        p[34] = 0x02                               // field A (offset 33): 00 02
        p[41] = 0x05; p[42] = 0x1C                 // field B (offset 41): 05 1c
        return p
    }()

    static func request(_ payload: [UInt8], seq: UInt16) -> DumlFrame {
        DumlFrame(src: app, dst: registrar, seq: seq, isResponse: false, ackType: 2,
                  cmdSet: 0x00, cmdId: 0x88, payload: payload)
    }

    /// The answer to a goggles request, or nil if it wants none.
    static func reply(to f: DumlFrame) -> DumlFrame? {
        guard f.dst == app, !f.isResponse, f.ackType != 0 else { return nil }
        let payload: [UInt8]
        switch (f.cmdSet, f.cmdId) {
        case (0x00, 0x81): payload = identityReply
        case (0x00, 0x88) where f.payload.first == 0x19: payload = heartbeatReply
        default: payload = [0]
        }
        return DumlFrame(src: f.dst, dst: f.src, seq: f.seq, isResponse: true, ackType: 0,
                         cmdSet: f.cmdSet, cmdId: f.cmdId, payload: payload)
    }
}

/// Decides when to register. Phones do it about 0.4 s after answering the first identity request.
struct Registration {
    private let openedAt: Date
    private var identifiedAt: Date?
    private var lastAttempt = Date.distantPast
    private(set) var isAccepted = false
    private(set) var isVersionAccepted = false
    private(set) var attempts = 0

    init(openedAt: Date) { self.openedAt = openedAt }

    func isDue(at now: Date, isLive: Bool) -> Bool {
        let sinceLast = now.timeIntervalSince(lastAttempt)
        if isAccepted { return !isLive && sinceLast >= 3 }      // accepted, but no video came
        if let identifiedAt { return now.timeIntervalSince(identifiedAt) >= 0.4 && sinceLast >= 1 }
        return now.timeIntervalSince(openedAt) >= 3 && sinceLast >= 1
    }

    mutating func attempted(at now: Date) { lastAttempt = now; attempts += 1 }

    mutating func identified(at now: Date) { if identifiedAt == nil { identifiedAt = now } }

    /// Skips answers to an earlier session, which can still arrive after a new one opens.
    mutating func handle(response frame: DumlFrame) {
        guard attempts > 0, frame.isResponse, frame.cmdSet == 0x00, frame.cmdId == 0x88 else { return }
        if frame.payload.first == 0x18 { isAccepted = true }
        if frame.payload.first == 0x1D { isVersionAccepted = true }
    }
}

// MARK: - 55 CC tunnel

struct Tunnel {
    /// The app always sends on this one. DJI Fly only sends file transfers on 30000.
    static let control: UInt16 = 22345
    /// The Goggles N3 send theirs on 30000.
    static let incomingControls: [UInt16] = [control, 30000]
    static let video: UInt16 = 22346
    private static let maxPayload = 65_536

    private var buf: [UInt8] = []
    private(set) var skippedBytes = 0
    /// Whether the last packet ended where the next one starts. Only then is an unknown channel believable,
    /// as video can contain 55 CC too.
    private var isAligned = false

    static func encode(channel: UInt16, _ payload: [UInt8]) -> [UInt8] {
        let n = UInt32(payload.count)
        return [0x55, 0xCC, UInt8(channel & 0xFF), UInt8(channel >> 8),
                UInt8(n & 0xFF), UInt8(n >> 8 & 0xFF), UInt8(n >> 16 & 0xFF), UInt8(n >> 24)]
            + payload
    }

    /// Feed raw bytes; `emit` is called once per complete packet.
    mutating func feed(_ bytes: ArraySlice<UInt8>, emit: (UInt16, [UInt8]) -> Void) {
        buf += bytes
        var i = 0
        while buf.count - i >= 8 {
            let n = Int(buf[i + 4]) | Int(buf[i + 5]) << 8
                  | Int(buf[i + 6]) << 16 | Int(buf[i + 7]) << 24
            let channel = UInt16(buf[i + 2]) | UInt16(buf[i + 3]) << 8
            guard buf[i] == 0x55, buf[i + 1] == 0xCC,
                  isAligned || channel == Self.video || Self.incomingControls.contains(channel),
                  n <= Self.maxPayload
            else { i += 1; skippedBytes += 1; isAligned = false; continue }
            guard buf.count - i >= 8 + n else { break }
            emit(channel, Array(buf[(i + 8)..<(i + 8 + n)]))
            i += 8 + n
            isAligned = true
        }
        if i > 0 { buf.removeFirst(i) }
    }
}

// MARK: - H.264 access units

/// Whether a packet starts with an H.264 slice, SPS or delimiter. Their first byte is odd, and even in H.265.
func startsH264(_ b: [UInt8]) -> Bool {
    guard let one = b.prefix(4).firstIndex(of: 1), one >= 2, b[..<one].allSatisfy({ $0 == 0 }),
          b.count > one + 1, b[one + 1] & 0x80 == 0
    else { return false }
    return [1, 5, 7, 9].contains(b[one + 1] & 0x1F)
}

struct AccessUnitAssembler {
    private var buf: [UInt8] = []

    /// Returns a complete access unit when this packet finishes one.
    /// Units are 4096-byte packets plus a shorter last one. The end-of-frame
    /// delimiter covers a unit whose size is an exact multiple of 4096.
    mutating func feed(_ p: [UInt8]) -> [UInt8]? {
        buf += p
        guard p.count < 4096 || buf.suffix(6) == [0, 0, 0, 1, 0x09, 0x30] else {
            if buf.count > 4_000_000 { buf.removeAll() }
            return nil
        }
        defer { buf.removeAll(keepingCapacity: true) }
        return buf.isEmpty ? nil : buf
    }
}

/// Splits an Annex-B buffer into NAL units, without start codes.
func splitNALs(_ b: [UInt8]) -> [ArraySlice<UInt8>] {
    var out: [ArraySlice<UInt8>] = []
    var start = -1, i = 0
    while i + 2 < b.count {
        if b[i + 2] > 1 { i += 3; continue }
        if b[i] == 0, b[i + 1] == 0, b[i + 2] == 1 {
            if start >= 0 {
                let end = b[i - 1] == 0 ? i - 1 : i
                if end > start { out.append(b[start..<end]) }
            }
            start = i + 3
            i += 3
        } else { i += 1 }
    }
    if start >= 0, start < b.count { out.append(b[start...]) }
    return out
}
