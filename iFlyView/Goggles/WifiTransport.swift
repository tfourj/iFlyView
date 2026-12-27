import Foundation

// The goggles' Wi-Fi transport ("slide window"): UDP packets that are numbered, acknowledged and sent again if lost.
// All numbers are little-endian. Sequence numbers have 13 bits and sit above 3 flag bits.

/// The first 8 bytes of every packet.
struct WifiHeader {
    enum Kind: UInt8 {
        case open = 0x00, status = 0x01, video = 0x02, download = 0x03, ack = 0x04, control = 0x05
    }

    static let size = 8
    let session: UInt16
    let sequence: UInt16
    let kind: UInt8

    static func packet(_ kind: Kind, session: UInt16, sequence: UInt16 = 0, body: [UInt8]) -> [UInt8] {
        var packet = [UInt8]()
        packet.append(word: UInt16(size + body.count) & 0x3FFF | 0x8000)
        packet.append(word: session)
        packet.append(word: sequence)
        packet.append(kind.rawValue)
        packet.append(checksum(packet[...]))
        return packet + body
    }

    init?(_ packet: [UInt8]) {
        guard packet.count >= Self.size, packet[7] == Self.checksum(packet[0..<7]) else { return nil }
        let length = packet.word(at: 0)
        guard length & 0xC000 == 0x8000, Int(length & 0x3FFF) == packet.count else { return nil }
        session = packet.word(at: 2)
        sequence = packet.word(at: 4)
        kind = packet[6]
    }

    private static func checksum(_ bytes: ArraySlice<UInt8>) -> UInt8 { bytes.reduce(0, ^) }
}

/// What a sender says about its packets: the last acknowledged, the last sent, and the last sent a second and
/// third time.
struct WindowStatus {
    static let size = 8
    let words: [UInt16]

    init?(_ packet: [UInt8], at offset: Int) {
        guard packet.count >= offset + Self.size else { return nil }
        words = (0..<4).map { packet.word(at: offset + 2 * $0) }
    }

    var lastSent: UInt16 { words[1] >> 3 }
    func lastResent(round: Int) -> UInt16? { words[1 + round] & 1 == 1 ? words[1 + round] >> 3 : nil }
}

/// Puts one stream from the goggles back in order and asks again for what is missing.
struct WifiReceiver {
    private static let mask: UInt16 = 0x1FFF
    private let window: UInt16
    /// Status packets can overtake packets that are still on their way. What they say counts after this many seconds
    /// without a packet.
    var patience = 0.03
    /// If false, lost packets are confirmed like the others and left out.
    var resends = true
    private var delivered: UInt16
    private var newest: UInt16
    /// Packet number and how many times it is known to have been lost.
    private var missing: [(number: UInt16, losses: UInt8)] = []
    private var early: [UInt16: [UInt8]] = [:]
    private var lastStatus = 0.0
    private var quiet = 0.0
    private(set) var lost = 0
    /// Packets that arrived although they were already here.
    private(set) var repeated = 0
    /// Whether later packets are held back by a missing one.
    var isWaiting: Bool { !early.isEmpty }

    init(baseSequence: UInt16, window: UInt16) {
        delivered = baseSequence >> 3
        newest = delivered
        self.window = window
    }

    /// Returns the packets that are now next in order.
    mutating func receive(_ packet: [UInt8], sequence: UInt16, status: WindowStatus) -> [[UInt8]] {
        let number = sequence >> 3
        quiet = 0
        if !isInWindow(number) || early[number] != nil {
            repeated += 1
        } else {
            extend(to: number)
            missing.removeAll { $0.number == number }
            early[number] = packet
        }
        var ready: [[UInt8]] = []
        while let next = early.removeValue(forKey: (delivered + 1) & Self.mask) {
            delivered = (delivered + 1) & Self.mask
            ready.append(next)
        }
        update(status)
        if !resends { ready += skipMissing() }
        return ready
    }

    /// Moves past everything that is missing. Returns the packets that waited behind it.
    private mutating func skipMissing() -> [[UInt8]] {
        var ready: [[UInt8]] = []
        while delivered != newest {
            delivered = (delivered + 1) & Self.mask
            if let packet = early.removeValue(forKey: delivered) { ready.append(packet) }
        }
        missing = []
        return ready
    }

    /// Takes a status that came on its own, at a time in seconds. It is only needed when the last packets were lost,
    /// because every packet carries one too.
    mutating func update(_ status: WindowStatus, at now: Double) {
        // A long silence says nothing about the packets, so it counts as one status interval.
        quiet += min(now - lastStatus, 0.01)
        lastStatus = now
        guard quiet >= patience else { return }
        update(status)
        if !resends { _ = skipMissing() }      // nothing waits, or it would have been skipped on arrival
    }

    private mutating func update(_ status: WindowStatus) {
        if isInWindow(status.lastSent) { extend(to: status.lastSent) }
        for round in 1...2 {
            guard let resent = status.lastResent(round: round) else { continue }
            for i in missing.indices where missing[i].losses == round - 1 {
                if distance(missing[i].number, resent) < window { missing[i].losses += 1 }
            }
        }
    }

    /// The last packet delivered, the newest known, and two bits for each packet from the first to the last gap.
    var acknowledgement: [UInt8] {
        var bytes = [UInt8]()
        bytes.append(word: delivered << 3)
        bytes.append(word: newest << 3)
        guard let first = missing.first?.number, let last = missing.last?.number else { return bytes + [0, 0, 0, 0] }
        let count = distance(first, last) + 1
        bytes.append(word: count)
        bytes.append(word: distance(delivered, first))
        var map = [UInt8](repeating: 0xFF, count: (Int(count) + 3) / 4)
        for (number, losses) in missing {
            let i = Int(distance(first, number))
            map[i / 4] &= ~(3 << UInt8(i % 4 * 2))
            map[i / 4] |= losses << UInt8(i % 4 * 2)
        }
        return bytes + map
    }

    private func distance(_ from: UInt16, _ to: UInt16) -> UInt16 { (to &- from) & Self.mask }

    private func isInWindow(_ number: UInt16) -> Bool { (1...window).contains(distance(delivered, number)) }

    private mutating func extend(to number: UInt16) {
        while distance(delivered, newest) < distance(delivered, number) {
            newest = (newest + 1) & Self.mask
            missing.append((newest, 0))
            if newest != number { lost += 1 }
        }
    }
}

/// Numbers the app's control messages and keeps them until the goggles have them.
struct WifiSender {
    private static let window = 20
    private let session: UInt16
    private var last: UInt16
    private var acknowledged: UInt16
    private var messageId: UInt8 = 0
    private var waiting: [(sequence: UInt16, packet: [UInt8])] = []

    init(session: UInt16, baseSequence: UInt16) {
        self.session = session
        last = baseSequence
        acknowledged = baseSequence
    }

    /// The window status of the app's own stream.
    var status: [UInt8] {
        var bytes = [UInt8]()
        bytes.append(word: acknowledged)
        bytes.append(word: last)
        return bytes + [0, 0, 0, 0]
    }

    /// Returns nil while too many messages are unanswered.
    mutating func packet(for message: [UInt8]) -> [UInt8]? {
        guard waiting.count < Self.window else { return nil }
        last &+= 8
        messageId &+= 1
        let body = status + [messageId, 1, 0, 0] + message
        let packet = WifiHeader.packet(.control, session: session, sequence: last, body: body)
        waiting.append((last, packet))
        return packet
    }

    mutating func acknowledge(_ sequence: UInt16) {
        guard let index = waiting.lastIndex(where: { $0.sequence == sequence & 0xFFF8 }) else { return }
        acknowledged = waiting[index].sequence
        waiting.removeFirst(index + 1)
    }

    var unanswered: [[UInt8]] { waiting.map(\.packet) }
}

/// Joins video packets into access units.
struct WifiFrameAssembler {
    /// The goggles split a frame into groups of up to this many packets.
    private static let maxGroup = 63
    private var buffer: [UInt8] = []
    private var last: UInt16?
    /// Set after a gap, until the next frame starts.
    private var isBroken = false
    /// Gaps that cost at least one frame.
    private(set) var broken = 0

    /// Takes the next video packet in order: 8 bytes of header, 8 of window status, 4 of position in the group.
    mutating func feed(_ packet: [UInt8]) -> [[UInt8]] {
        guard packet.count > 20 else { return [] }
        let info = UInt32(packet.word(at: 16)) | UInt32(packet.word(at: 18)) << 16
        let count = Int(info >> 8 & 0x3F), index = Int(info >> 15 & 0x3F)
        var units: [[UInt8]] = []
        let number = packet.word(at: 4) >> 3
        if let last, number != (last + 1) & 0x1FFF {
            buffer = []
            isBroken = true
            broken += 1
        }
        last = number
        let data = packet[20...]
        if index == 0, data.starts(with: [0, 0, 0, 1]) || data.starts(with: [0, 0, 1]) { isBroken = false }
        guard !isBroken else { return [] }
        // A full group may be a whole frame or the start of a longer one. The next group tells.
        if index == 0, !buffer.isEmpty, data.starts(with: [0, 0, 0, 1]) { finish(&units) }
        buffer += data
        let isWhole = count < Self.maxGroup || buffer.suffix(6) == [0, 0, 0, 1, 0x09, 0x30]
        if index == count - 1, isWhole { finish(&units) }
        return units
    }

    private mutating func finish(_ units: inout [[UInt8]]) {
        units.append(buffer)
        buffer = []
    }
}

extension [UInt8] {
    func word(at offset: Int) -> UInt16 { UInt16(self[offset]) | UInt16(self[offset + 1]) << 8 }

    mutating func append(word: UInt16) { self += [UInt8(word & 0xFF), UInt8(word >> 8)] }
}
