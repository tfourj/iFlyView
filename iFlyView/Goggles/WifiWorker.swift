import Foundation
import Network

/// Receives the goggles' Wi-Fi live view sharing. The phone must already be on the goggles' Wi-Fi.
final class WifiWorker: LinkWorker {
    var onState: (LinkState, String) -> Void = { _, _ in }
    var onEnd: () -> Void = {}

    #if targetEnvironment(simulator)
    private static let host = NWEndpoint.Host("127.0.0.1")     // a stand-in for the goggles on this Mac
    #else
    private static let host = NWEndpoint.Host("192.168.2.1")
    #endif
    private static let port = NWEndpoint.Port(9003)
    /// Ticks of 20 ms at the start of a session in which lost packets are always sent again. The picture can't start
    /// without its first frames.
    private static let startTicks = 200
    /// The goggles drop a session after 4 seconds of silence.
    private static let timeout = 4.0
    private static let searching = "Looking for goggles on Wi-Fi"

    private let video: VideoSink
    private let queue = DispatchQueue(label: "wifi link", qos: .userInteractive)
    private var connection: NWConnection?
    private var timer: DispatchSourceTimer?
    private var hasEnded = false

    private var settings = WifiSettings.current
    private var session = UInt16.random(in: 1...UInt16.max)
    private var baseSequence = UInt16.random(in: 0...UInt16.max) & 0xFFF8
    private var isOpen = false
    private var stream: WifiReceiver
    private var download: WifiReceiver
    private var sender: WifiSender
    private var assembler = WifiFrameAssembler()
    private var registration = Registration(openedAt: Date())
    private var messageSequence: UInt16 = 0

    private var ticks = 0
    private var openingTick = 0
    private var openedTick = 0
    private var lastPacket = Date()
    private var lastVideo = Date.distantPast
    private var isLive = false
    private var frames = 0
    private var keyframes = 0
    private var hasLoggedParameters = false
    private var videoPackets = 0
    private var unconfirmed = 0
    private var reported = (time: Date(), bytes: 0, frames: 0)
    private var videoBytes = 0
    /// Packet counts when the stats were last updated.
    private var measured = (packets: 0, lost: 0, repeated: 0)
    private var stalls = StallMonitor()
    private var controlFrames = 0
    private var kinds: Set<String> = []

    init(video: VideoSink) {
        self.video = video
        stream = WifiReceiver(baseSequence: baseSequence, window: UInt16(settings.window))
        download = WifiReceiver(baseSequence: baseSequence, window: 100)
        sender = WifiSender(session: session, baseSequence: baseSequence)
        applySettings()
    }

    func start() {
        let parameters = NWParameters.udp
        parameters.serviceClass = .interactiveVideo     // confirmations go ahead of other Wi-Fi traffic
        #if !targetEnvironment(simulator)
        // The goggles' network has no internet, so iOS would otherwise prefer cellular.
        parameters.requiredInterfaceType = .wifi
        #endif
        let connection = NWConnection(host: Self.host, port: Self.port, using: parameters)
        self.connection = connection
        connection.stateUpdateHandler = { [weak self] in self?.connectionChanged($0) }
        connection.start(queue: queue)
    }

    func cancel() {
        queue.async { self.stop() }
    }

    private func stop() {
        hasEnded = true
        timer?.cancel()
        timer = nil
        connection?.cancel()
        connection = nil
    }

    private func end(_ reason: String) {
        guard !hasEnded else { return }
        stop()
        onState(.disconnected, reason)
        onEnd()
    }

    private func connectionChanged(_ state: NWConnection.State) {
        switch state {
        case .ready:
            guard timer == nil else { return }
            onState(.disconnected, Self.searching)
            receive()
            let timer = DispatchSource.makeTimerSource(queue: queue)
            timer.schedule(deadline: .now(), repeating: .milliseconds(20), leeway: .milliseconds(2))
            timer.setEventHandler { [weak self] in self?.tick() }
            timer.resume()
            self.timer = timer
        case .waiting(let error):
            onState(.disconnected, "No Wi-Fi, or Local Network is off: \(error.localizedDescription)")
        case .failed(let error):
            end("Wi-Fi link failed: \(error.localizedDescription)")
        default: break
        }
    }

    // MARK: - Sending

    private func tick() {
        ticks += 1
        stalls.tick(at: Self.now)
        if ticks % 10 == 0 { updateSettings() }
        guard isOpen else {
            let tries = ticks - openingTick
            if tries % 25 == 1 { send(openPacket) }
            // Starts over, because the phone may have joined another network.
            if tries == 500 { end(Self.searching) }
            return
        }
        let now = Date()
        if now.timeIntervalSince(lastPacket) > Self.timeout { return end("Goggles stopped answering on Wi-Fi") }

        confirm()
        if ticks % 5 == 0 { sender.unanswered.forEach(send) }

        if registration.isDue(at: now, isLive: isLive) { register(at: now) }
        if isLive, now.timeIntervalSince(lastVideo) > 2 {
            isLive = false
            onState(.connected, "Video stopped")
        }
        if ticks % 50 == 0 {
            measurePackets()
            report()
        }
    }

    private func updateSettings() {
        let new = WifiSettings.current
        guard new != settings else { return applySettings() }
        let needsSession = new.window != settings.window
        settings = new
        AppLog.write("Wi-Fi window \(new.window), confirm every \(new.packetsPerAck), wait \(new.patience) ms, "
            + "resends \(new.resends ? "on" : "off")")
        if needsSession { reopen() }
        applySettings()
    }

    private func applySettings() {
        stream.patience = Double(settings.patience) / 1000
        stream.resends = settings.resends || !isOpen || ticks - openedTick < Self.startTicks
    }

    /// Starts a new session with the goggles. The last picture stays until its video arrives.
    private func reopen() {
        session = UInt16.random(in: 1...UInt16.max)
        baseSequence = UInt16.random(in: 0...UInt16.max) & 0xFFF8
        isOpen = false
        openingTick = ticks
        stream = WifiReceiver(baseSequence: baseSequence, window: UInt16(settings.window))
        download = WifiReceiver(baseSequence: baseSequence, window: 100)
        sender = WifiSender(session: session, baseSequence: baseSequence)
        assembler = WifiFrameAssembler()
        unconfirmed = 0
        measured = (videoPackets, 0, 0)
        video.restart()
    }

    private static var now: Double { ProcessInfo.processInfo.systemUptime }

    private func confirm() {
        unconfirmed = 0
        let body = stream.acknowledgement + download.acknowledgement + sender.status + [0, 0]
        send(WifiHeader.packet(.ack, session: session, body: body))
    }

    /// Opens a session with the values DJI Fly uses, except for the larger video window.
    private var openPacket: [UInt8] {
        var body = [UInt8]()
        body.append(word: baseSequence)
        // For video, downloads and control: window, packet buffers, packet size, payload offset, error correction
        // (off) and frame buffers.
        // The goggles need at least 100 packet buffers.
        let window = UInt16(settings.window)
        for (window, buffers) in [(window, max(window, 100)), (100, 400), (20, 100)] as [(UInt16, UInt16)] {
            for word in [window, buffers, 1472, 20] { body.append(word: word) }
            body += [0, 100, 0]
        }
        // Version, accept other versions, then timeout in seconds and status intervals in 10 ms.
        body += [1, 1, UInt8(Self.timeout), 1, 2]
        return WifiHeader.packet(.open, session: session, body: body)
    }

    private func register(at now: Date) {
        registration.attempted(at: now)
        for payload in [AppMessages.register, AppMessages.version] {
            send(AppMessages.request(payload, seq: messageSequence))
            messageSequence &+= 1
        }
    }

    private func send(_ frame: DumlFrame) {
        if let packet = sender.packet(for: frame.encoded()) { send(packet) }
    }

    private func send(_ packet: [UInt8]) {
        connection?.send(content: Data(packet), completion: .idempotent)
    }

    // MARK: - Receiving

    private func receive() {
        connection?.receiveMessage { [weak self] data, _, _, error in
            guard let self, !self.hasEnded else { return }
            if let data { self.handle([UInt8](data)) }
            guard error != nil else { return self.receive() }
            // Usually "connection refused": nothing listens yet.
            self.queue.asyncAfter(deadline: .now() + 0.5) { self.receive() }
        }
    }

    private func handle(_ packet: [UInt8]) {
        guard let header = WifiHeader(packet), header.session == session else { return }
        lastPacket = Date()
        if !isOpen {
            isOpen = true
            openedTick = ticks
            registration = Registration(openedAt: lastPacket)
            if !isLive { onState(.connected, "Wi-Fi session open, no video yet") }
        }
        switch WifiHeader.Kind(rawValue: header.kind) {
        case .status:
            handleStatus(packet)
            stalls.packet(isVideo: false, isMissing: stream.isWaiting, at: Self.now)
        case .video:
            guard let status = WindowStatus(packet, at: 8) else { return }
            videoPackets += 1
            unconfirmed += 1
            let lost = stream.lost
            let units = stream.receive(packet, sequence: header.sequence, status: status)
                .flatMap { assembler.feed($0) }
            // Right away after a loss or a whole frame. Waiting makes the goggles lower the quality.
            if stream.lost != lost || !units.isEmpty || unconfirmed >= settings.packetsPerAck { confirm() }
            stalls.packet(isVideo: true, isMissing: stream.isWaiting, at: Self.now)
            units.forEach(handleVideo)
        case .download:
            // Not used, but the goggles expect it to be acknowledged.
            guard let status = WindowStatus(packet, at: 8) else { return }
            _ = download.receive(packet, sequence: header.sequence, status: status)
        default: break
        }
    }

    /// Window status of video and downloads, what arrived of the app's messages, then the goggles' own messages.
    private func handleStatus(_ packet: [UInt8]) {
        guard packet.count >= 34, let video = WindowStatus(packet, at: 8), let files = WindowStatus(packet, at: 16)
        else { return }
        stream.update(video, at: Self.now)
        download.update(files, at: Self.now)
        sender.acknowledge(packet.word(at: 24))
        let messages = 32 + (Int(packet.word(at: 28)) + 3) / 4 + 2
        guard packet.count > messages else { return }
        DumlFrame.parseAll(Array(packet[messages...])).forEach(handleControl)
    }

    private func handleControl(_ frame: DumlFrame) {
        controlFrames += 1
        let kind = String(format: "%02x -> %02x  %02x/%02x", frame.src, frame.dst, frame.cmdSet, frame.cmdId)
        if kinds.insert(kind).inserted { AppLog.write("Wi-Fi \(kind), \(frame.payload.count) bytes") }
        registration.handle(response: frame)
        guard let reply = AppMessages.reply(to: frame) else { return }
        send(reply)
        if (frame.cmdSet, frame.cmdId) == (0x00, 0x81) { registration.identified(at: Date()) }
    }

    private func handleVideo(_ unit: [UInt8]) {
        video.enqueue(accessUnit: unit)
        lastVideo = Date()
        if let stall = stalls.frame(at: Self.now) { AppLog.write(stall) }
        frames += 1
        videoBytes += unit.count
        inspect(unit)
        guard !isLive else { return }
        isLive = true
        onState(.live, "Live")
    }

    /// Logs what the stream is made of. The goggles' Wi-Fi encoder refreshes the picture bit by bit and sends no
    /// keyframes, see StartPicture.
    private func inspect(_ unit: [UInt8]) {
        let nals = splitNALs(unit)
        let types = nals.compactMap { $0.first.map { $0 & 0x1F } }
        if types.contains(5) { keyframes += 1 }
        if frames <= 5 {
            let list = types.map(String.init).joined(separator: " ")
            AppLog.write("Wi-Fi frame \(frames): \(unit.count) bytes, NAL types \(list)")
        }
        if !hasLoggedParameters, types.contains(7) {
            hasLoggedParameters = true
            for nal in nals where [7, 8].contains(nal[nal.startIndex] & 0x1F) {
                AppLog.write("Wi-Fi parameters \(AppLog.hex(nal))")
            }
        }
    }

    private func measurePackets() {
        let packets = Double(videoPackets - measured.packets)
        if packets > 0 {
            video.setPackets(lost: Double(stream.lost - measured.lost) / packets * 100,
                             repeated: Double(stream.repeated - measured.repeated) / packets * 100)
        }
        measured = (videoPackets, stream.lost, stream.repeated)
    }

    private func report() {
        let counts = """
            frames \(frames), keyframes \(keyframes), packets \(videoPackets), gaps \(stream.lost), \
            repeats \(stream.repeated), broken \(assembler.broken), control \(controlFrames)
            """
        if ticks % 500 == 0 {
            let seconds = Date().timeIntervalSince(reported.time)
            let megabits = Double(videoBytes - reported.bytes) * 8 / 1_000_000 / seconds
            let rate = Double(frames - reported.frames) / seconds
            AppLog.write(String(format: "Wi-Fi %.1f Mbps, %.0f fps, ", megabits, rate) + stalls.summary() + ", " + counts)
            reported = (Date(), videoBytes, frames)
        }
        if !isLive { onState(.connected, "Wi-Fi session open, no video yet\n\(counts)") }
    }
}
