import Foundation

/// Asks the goggles for their Wi-Fi name and password over Bluetooth, the way DJI Fly does.
/// The goggles only answer once this phone is approved with their power button. They remember it after that.
struct Pairing {
    enum Event: Equatable {
        case needsApproval, approved, refused, timedOut
        case finished(name: String, password: String)
    }

    private static let wifi: UInt8 = 0x07
    private static let connect: UInt8 = 0x45, result: UInt8 = 0x46
    private static let wifiName: UInt8 = 0x07, wifiPassword: UInt8 = 0x0E

    private let phone: String
    private var sequence: UInt16 = 1
    private var isApproved = false
    private var name: String?
    private var buffer: [UInt8] = []

    /// `phone` is what the goggles remember, 32 characters at most.
    init(phone: String) { self.phone = String(phone.prefix(32)) }

    mutating func request() -> DumlFrame {
        frame(Self.connect, Self.packed(phone) + Self.packed("ifly"))
    }

    /// What is still missing after approval. The goggles start their Wi-Fi only then, and don't answer until it is on,
    /// so ask again every second.
    mutating func question() -> DumlFrame? {
        isApproved ? frame(name == nil ? Self.wifiName : Self.wifiPassword, []) : nil
    }

    /// Feed raw bytes. Returns the frames to send back and what happened.
    mutating func receive(_ bytes: [UInt8]) -> (replies: [DumlFrame], events: [Event]) {
        buffer += bytes
        var replies: [DumlFrame] = [], events: [Event] = []
        while let frame = nextFrame() {
            if let reply = AppMessages.reply(to: frame) { replies.append(reply) }
            guard let event = handle(frame) else { continue }
            events.append(event)
        }
        return (replies, events)
    }

    private mutating func handle(_ frame: DumlFrame) -> Event? {
        guard frame.cmdSet == Self.wifi, frame.dst == AppMessages.app else { return nil }
        switch (frame.cmdId, frame.isResponse) {
        case (Self.connect, true):
            guard frame.payload.first == 0, frame.payload.count > 1 else { return .refused }
            switch frame.payload[1] {
            case 1: return approve()
            case 2: return isApproved ? nil : .needsApproval
            default: return .refused
            }
        case (Self.result, false):      // repeated until it is answered
            switch frame.payload.first {
            case 1: return approve()
            case 2: return .timedOut
            default: return .refused
            }
        case (Self.wifiName, true):
            guard name == nil, let text = Self.text(frame.payload), !text.isEmpty else { return nil }
            name = text
            return nil
        case (Self.wifiPassword, true):
            guard let name, let password = Self.text(frame.payload) else { return nil }
            return .finished(name: name, password: password)
        default: return nil
        }
    }

    private mutating func approve() -> Event? {
        guard !isApproved else { return nil }
        isApproved = true
        return .approved
    }

    private mutating func frame(_ id: UInt8, _ payload: [UInt8]) -> DumlFrame {
        defer { sequence &+= 1 }
        return DumlFrame(src: AppMessages.app, dst: Self.wifi, seq: sequence, isResponse: false, ackType: 2,
                         cmdSet: Self.wifi, cmdId: id, payload: payload)
    }

    /// Bluetooth may split a frame into several packets.
    private mutating func nextFrame() -> DumlFrame? {
        while let start = buffer.firstIndex(of: 0x55) {
            buffer.removeFirst(start)
            if let frame = DumlFrame(buffer) {
                buffer.removeFirst(13 + frame.payload.count)
                return frame
            }
            guard buffer.count >= 4 else { return nil }
            let length = Int(buffer[1]) | Int(buffer[2] & 3) << 8
            if DumlFrame.crc8(buffer[0..<3]) == buffer[3], buffer.count < length { return nil }
            buffer.removeFirst()
        }
        buffer = []
        return nil
    }

    private static func packed(_ text: String) -> [UInt8] {
        let bytes = Array(text.utf8)
        return [UInt8(bytes.count)] + bytes
    }

    /// Status 0, length, text.
    private static func text(_ payload: [UInt8]) -> String? {
        guard payload.count >= 2, payload[0] == 0, payload.count >= 2 + Int(payload[1]) else { return nil }
        return String(bytes: payload[2..<(2 + Int(payload[1]))], encoding: .utf8)
    }
}
