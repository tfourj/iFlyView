import Combine
import ExternalAccessory
import Foundation
import os

enum LinkState { case disconnected, connecting, connected, live }

/// Finds the goggles and keeps one session open while the app is active.
/// Call everything here from the main thread.
final class GogglesLink: ObservableObject {
    static let protocolName = "com.dji.logiclink"

    @Published private(set) var state = LinkState.disconnected
    /// Technical status. Hidden in the UI until you long-press the home screen.
    @Published private(set) var detail = "No accessory"

    let video: VideoSink
    private var worker: SessionWorker?
    private var observers: [NSObjectProtocol] = []
    private var isActive = false
    private let log = Logger(subsystem: "iFlyView", category: "link")

    init(video: VideoSink) {
        self.video = video
        let nc = NotificationCenter.default
        for name in [Notification.Name.EAAccessoryDidConnect, .EAAccessoryDidDisconnect] {
            observers.append(nc.addObserver(forName: name, object: nil, queue: .main) { [weak self] _ in
                self?.accessoriesChanged()
            })
        }
        EAAccessoryManager.shared().registerForLocalNotifications()
    }

    func resume() {
        isActive = true
        connect()
    }

    func suspend() {
        isActive = false
        video.stopRecording()
        worker?.cancel()
        worker = nil
        state = .disconnected
    }

    private func accessoriesChanged() {
        if findGoggles() != nil { connect(); return }
        video.stopRecording()
        worker?.cancel()
        worker = nil
        set(.disconnected, "No accessory")
    }

    private func findGoggles() -> EAAccessory? {
        EAAccessoryManager.shared().connectedAccessories
            .first { $0.protocolStrings.contains(Self.protocolName) }
    }

    private func set(_ newState: LinkState, _ text: String) {
        log.info("\(text, privacy: .public)")
        detail = text
        if state != newState { state = newState }
    }

    private func connect() {
        guard isActive, worker == nil else { return }
        guard let accessory = findGoggles() else { set(.disconnected, "No accessory"); return }
        set(.connecting, "Found \(accessory.name)")
        video.reset()

        let w = SessionWorker(accessory: accessory, video: video)
        w.onState = { [weak self, weak w] state, text in
            DispatchQueue.main.async {
                guard let self, let w, self.worker === w else { return }
                self.set(state, text)
            }
        }
        w.onEnd = { [weak self, weak w] in
            DispatchQueue.main.async {
                guard let self, let w, self.worker === w else { return }
                self.worker = nil
                self.video.stopRecording()
                // Still plugged in: try again shortly.
                DispatchQueue.main.asyncAfter(deadline: .now() + 1) { self.connect() }
            }
        }
        worker = w
        w.start()
    }
}

/// Owns the EASession. All stream work happens on this thread's run loop.
final class SessionWorker: Thread, StreamDelegate {
    var onState: (LinkState, String) -> Void = { _, _ in }
    var onEnd: () -> Void = {}

    private let accessory: EAAccessory
    private let video: VideoSink
    private var session: EASession?
    private var outbox: [UInt8] = []
    private var tunnel = Tunnel()
    private var assembler = AccessUnitAssembler()
    private static let readSize = 65_536
    private var readBuffer = [UInt8](repeating: 0, count: SessionWorker.readSize)
    private var seq: UInt16 = 0
    private var registered = false
    private var lastRegister = Date.distantPast
    private var isLive = false
    private var lastVideo = Date.distantPast
    private var ended = false

    init(accessory: EAAccessory, video: VideoSink) {
        self.accessory = accessory
        self.video = video
        super.init()
        name = "GogglesLink"
        qualityOfService = .userInteractive
    }

    override func main() {
        defer { onEnd() }

        // The previous session can take a moment to be released.
        for _ in 0..<10 where session == nil && !isCancelled {
            session = EASession(accessory: accessory, forProtocol: GogglesLink.protocolName)
            if session == nil { Thread.sleep(forTimeInterval: 0.3) }
        }
        guard !isCancelled else { return }
        guard let input = session?.inputStream, let output = session?.outputStream else {
            onState(.connecting, "Session refused. Is DJI Fly open?")
            return
        }

        for s in [input, output] as [Stream] {
            s.delegate = self
            s.schedule(in: .current, forMode: .default)
            s.open()
        }
        onState(.connecting, "Session open, registering")

        while !isCancelled && !ended {
            autoreleasepool {
                if !registered, Date().timeIntervalSince(lastRegister) >= 1 { register() }
                if isLive, Date().timeIntervalSince(lastVideo) > 2 {
                    isLive = false
                    onState(.connected, "Video stopped")
                }
                _ = RunLoop.current.run(mode: .default, before: Date(timeIntervalSinceNow: 0.25))
            }
        }

        for s in [input, output] as [Stream] {
            s.close()
            s.remove(from: .current, forMode: .default)
            s.delegate = nil
        }
        session = nil
    }

    func stream(_ stream: Stream, handle event: Stream.Event) {
        switch event {
        case .hasBytesAvailable: readAll()
        case .hasSpaceAvailable: flush()
        case .errorOccurred, .endEncountered:
            onState(.connecting, "Link closed: \(stream.streamError?.localizedDescription ?? "ended")")
            ended = true
        default: break
        }
    }

    private func readAll() {
        guard let input = session?.inputStream else { return }
        while input.hasBytesAvailable {
            let n = input.read(&readBuffer, maxLength: Self.readSize)
            guard n > 0 else { return }
            var packets: [(UInt8, [UInt8])] = []
            tunnel.feed(readBuffer[0..<n]) { packets.append(($0, $1)) }
            for (channel, payload) in packets {
                if channel == Tunnel.control { handleControl(payload) } else { handleVideo(payload) }
            }
        }
    }

    private func handleVideo(_ payload: [UInt8]) {
        guard let unit = assembler.feed(payload) else { return }
        video.enqueue(accessUnit: unit)
        lastVideo = Date()
        if !isLive {
            isLive = true
            onState(.live, "Live")
        }
    }

    private func handleControl(_ payload: [UInt8]) {
        guard let frame = DumlFrame(payload) else { return }
        if frame.isResponse, frame.cmdSet == 0x00, frame.cmdId == 0x88,
           frame.payload.first == 0x18, !registered {
            registered = true
            if !isLive { onState(.connected, "Registered, no video yet") }
        }
        if let reply = AppMessages.reply(to: frame) { send(reply) }
    }

    private func register() {
        lastRegister = Date()
        for payload in [AppMessages.register, AppMessages.version] {
            send(AppMessages.request(payload, seq: seq))
            seq &+= 1
        }
    }

    private func send(_ frame: DumlFrame) {
        outbox += Tunnel.encode(channel: Tunnel.control, frame.encoded())
        flush()
    }

    private func flush() {
        guard let output = session?.outputStream else { return }
        while !outbox.isEmpty, output.hasSpaceAvailable {
            let n = output.write(outbox, maxLength: outbox.count)
            guard n > 0 else { return }
            outbox.removeFirst(n)
        }
    }
}
