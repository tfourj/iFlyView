import Foundation

/// Records for the iFlyView mod on the goggles, cut into DUML messages that fit the control channel. The format is
/// in the mod's src/relay.h.
enum RelayFormat {
    struct Flags: OptionSet {
        let rawValue: UInt8
        // To the goggles:
        static let video = Flags(rawValue: 1)
        static let keyframe = Flags(rawValue: 2)
        static let probe = Flags(rawValue: 4)
        // From the goggles:
        static let stats = Flags(rawValue: 1)
        static let needsKeyframe = Flags(rawValue: 2)
        static let closed = Flags(rawValue: 4)
    }

    /// Data in each message. The mod takes no more.
    static let chunkSize = 7800
    static let headerSize = 10
    /// The address of the mod on DJI's bus, which none of DJI's services uses.
    static let address: UInt8 = 0x1E
    static let cmdSet: UInt8 = 0xF1
    static let toGoggles: UInt8 = 0x01
    static let toPhone: UInt8 = 0x02

    /// The tunnel packets of one record.
    static func packets(_ data: [UInt8], flags: Flags, session: UInt8, record: UInt32, seq: inout UInt16) -> [[UInt8]] {
        let count = max(1, (data.count + chunkSize - 1) / chunkSize)
        return (0..<count).map { index in
            let part = data[(index * chunkSize)..<min((index + 1) * chunkSize, data.count)]
            var payload: [UInt8] = [session, flags.rawValue]
            payload.reserveCapacity(headerSize + part.count)
            for shift in [0, 8, 16, 24] { payload.append(UInt8(truncatingIfNeeded: record >> UInt32(shift))) }
            for value in [index, count] { payload += [UInt8(value & 0xFF), UInt8(value >> 8 & 0xFF)] }
            payload += part
            let frame = DumlFrame(src: AppMessages.app, dst: address, seq: seq, isResponse: false, ackType: 0,
                                  cmdSet: cmdSet, cmdId: toGoggles, payload: payload)
            seq &+= 1
            return Tunnel.encode(channel: Tunnel.control, frame.encodedV2())
        }
    }
}

/// Puts the records from the goggles back together.
struct RelayAssembler {
    private var record: UInt32 = 0
    private var data: [UInt8] = []
    private var next = 0

    mutating func feed(_ p: [UInt8], session: UInt8) -> (flags: RelayFormat.Flags, data: [UInt8])? {
        guard p.count >= RelayFormat.headerSize, p[0] == session else { return nil }
        let number = p[2..<6].reversed().reduce(UInt32(0)) { $0 << 8 | UInt32($1) }
        let index = Int(p[6]) | Int(p[7]) << 8, count = Int(p[8]) | Int(p[9]) << 8
        if index == 0 {
            record = number
            data = []
            next = 0
        }
        guard number == record, index == next, index < count else { return nil }
        data += p[RelayFormat.headerSize...]
        next += 1
        return next == count ? (RelayFormat.Flags(rawValue: p[1]), data) : nil
    }
}

/// What the mod has counted since the session started.
struct RelayStats: Equatable {
    var messages = 0, records = 0, lost = 0, bytes = 0
    /// The most pictures a second that the goggles show, 0 until the mod told.
    var refreshRate = 0

    init() {}

    init?(_ b: [UInt8]) {
        guard b.count >= 24 else { return nil }
        func number(_ at: Int) -> Int { b[at..<at + 4].reversed().reduce(0) { $0 << 8 | Int($1) } }
        messages = number(0)
        records = number(4)
        lost = number(8)
        bytes = number(12) | number(16) << 32
        refreshRate = number(20)
    }
}

/// Carries records between the player and the USB session, from any thread. Control messages go first.
final class GogglesRelay {
    /// Called on the session's thread.
    var onRecord: ((RelayFormat.Flags, [UInt8]) -> Void)?
    /// Called on the session's thread when a USB session opens or ends.
    var onOpen: ((Bool) -> Void)?

    private let lock = NSLock()
    private var queue: [[UInt8]] = []
    private var head = 0
    private var queued = 0
    private var session = UInt8.random(in: 0...255)
    private var record: UInt32 = 0
    private var seq: UInt16 = 0
    private var assembler = RelayAssembler()
    private var wake: (() -> Void)?
    private var openings = 0

    var isOpen: Bool { lock.withLock { wake != nil } }
    /// Bytes that wait for the cable.
    var backlog: Int { lock.withLock { queued } }

    /// Starts over, which also makes PC Display on the goggles start over.
    func restart() {
        lock.withLock {
            session &+= 1
            record = 0
            assembler = RelayAssembler()
            removeAll()
        }
    }

    func send(_ data: [UInt8], _ flags: RelayFormat.Flags = []) {
        let wake: (() -> Void)? = lock.withLock {
            guard self.wake != nil else { return nil }
            let packets = RelayFormat.packets(data, flags: flags, session: session, record: record, seq: &seq)
            record += 1
            queue += packets
            queued += packets.reduce(0) { $0 + $1.count }
            return self.wake
        }
        wake?()
    }

    private func removeAll() {
        queue = []
        head = 0
        queued = 0
    }

    // MARK: The session's side

    /// Returns what `close` needs: a session can still be ending when the next one opens.
    func open(wake: @escaping () -> Void) -> Int {
        let opening = lock.withLock {
            removeAll()
            self.wake = wake
            openings += 1
            return openings
        }
        onOpen?(true)
        return opening
    }

    func close(_ opening: Int) {
        let isCurrent = lock.withLock {
            guard opening == openings else { return false }
            removeAll()
            wake = nil
            return true
        }
        if isCurrent { onOpen?(false) }
    }

    /// The next whole packets, about `size` bytes of them.
    func next(_ size: Int) -> [UInt8] {
        lock.withLock {
            var out: [UInt8] = []
            while head < queue.count, out.count < size {
                out += queue[head]
                head += 1
            }
            queued -= out.count
            if head == queue.count { removeAll() } else if head > 1024 {
                queue.removeFirst(head)
                head = 0
            }
            return out
        }
    }

    /// Whether the message was from the mod.
    func receive(_ frame: DumlFrame) -> Bool {
        guard frame.src == RelayFormat.address, frame.cmdSet == RelayFormat.cmdSet,
              frame.cmdId == RelayFormat.toPhone else { return false }
        if let (flags, data) = lock.withLock({ assembler.feed(frame.payload, session: session) }) {
            onRecord?(flags, data)
        }
        return true
    }
}
