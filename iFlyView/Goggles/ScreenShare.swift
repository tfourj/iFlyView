import Combine
import Foundation
import Network

/// Passes the phone's screen from the broadcast extension on to the goggles. Call from the main thread.
final class ScreenShare: ObservableObject {
    @Published private(set) var isActive = false
    /// Numbers while it runs, or why it ended.
    @Published private(set) var status = ""

    private let display: GogglesDisplay
    private let bitrate: () -> Int
    private let queue = DispatchQueue(label: "screen share", qos: .userInteractive)
    private let audio = SilentAudio()
    private var listener: NWListener?
    private var task: Task<Void, Never>?
    private var count = 0

    init(display: GogglesDisplay, bitrate: @escaping () -> Int) {
        self.display = display
        self.bitrate = bitrate
    }

    /// Waits for the extension. iOS can close the socket of an app that was suspended, so call it again after that.
    func listen() {
        guard listener == nil, let port = NWEndpoint.Port(rawValue: ScreenShareFormat.port) else { return }
        let options = NWProtocolTCP.Options()
        options.noDelay = true
        let parameters = NWParameters(tls: nil, tcp: options)
        parameters.allowLocalEndpointReuse = true
        parameters.requiredLocalEndpoint = .hostPort(host: "127.0.0.1", port: port)    // only this phone
        do {
            let listener = try NWListener(using: parameters)
            listener.stateUpdateHandler = { [weak self, weak listener] state in
                guard case .failed(let error) = state else { return }
                AppLog.write("Screen share can't listen: \(error)")
                DispatchQueue.main.async {
                    guard let self, let listener, self.listener === listener else { return }
                    self.stopListening()
                }
            }
            listener.newConnectionHandler = { [weak self] connection in
                DispatchQueue.main.async {
                    guard let self else { return connection.cancel() }
                    self.start(connection)
                }
            }
            listener.start(queue: queue)
            self.listener = listener
        } catch {
            AppLog.write("Screen share can't listen: \(error)")
        }
    }

    func stopListening() {
        listener?.cancel()
        listener = nil
    }

    func stop() { task?.cancel() }

    /// Call when something else gave up the audio session, which keeps the app awake.
    func resumeAudio() { audio.resume() }

    private func show(_ text: String, for number: Int) {
        DispatchQueue.main.async { if self.count == number, self.isActive { self.status = text } }
    }

    private func start(_ connection: NWConnection) {
        AppLog.write("Screen share started")
        count += 1
        let number = count, wanted = bitrate() * 1_000_000
        let link = ExtensionLink(connection: connection, queue: queue, display: display)
        isActive = true
        status = ""
        audio.start()
        task = display.run { [weak self] display in
            try display.open()
            try await display.prepareForVideo()
            let bitrate = try await display.usableBitrate(wanted)
            link.start(bitrate: bitrate)
            var progress = DisplayProgress()
            while true {
                try display.check()
                if link.isClosed { return "Screen sharing ended" }
                link.update(limit: GogglesDisplay.backlogLimit(bitrate))
                if let text = progress.update(display) {
                    display.ping()
                    self?.show(text, for: number)
                }
                try await Task.sleep(for: .milliseconds(5))
            }
        } finished: { [weak self] text in
            link.end(text ?? "Stopped in iFlyView")
            guard let self, number == count else { return }
            status = text ?? ""
            audio.stop()
            isActive = false
        }
    }
}

/// The connection to the extension. For any thread.
private final class ExtensionLink {
    private let connection: NWConnection
    private let display: GogglesDisplay
    private let lock = NSLock()
    private var reader = ScreenShareReader()
    private var untold = 0              // pictures that were taken, but the extension wasn't told yet
    private var hasEnded = false

    init(connection: NWConnection, queue: DispatchQueue, display: GogglesDisplay) {
        self.connection = connection
        self.display = display
        connection.stateUpdateHandler = { [weak self] state in
            switch state {
            case .failed, .cancelled: self?.close()
            default: break
            }
        }
        connection.start(queue: queue)
        receive()
    }

    var isClosed: Bool { lock.withLock { hasEnded } }

    func start(bitrate: Int) { send(.start, ScreenShareFormat.number(bitrate)) }

    /// Lets the extension send more once the cable has room, and tells it what the goggles need.
    func update(limit: Int) {
        if display.takeKeyframeRequest() { send(.needsKeyframe) }
        guard display.backlog < limit else { return }
        let count = lock.withLock {
            defer { untold = 0 }
            return untold
        }
        for _ in 0..<count { send(.taken) }
    }

    func end(_ reason: String) {
        connection.send(content: ScreenShareFormat.message(ScreenShareFormat.FromApp.end.rawValue, Array(reason.utf8)),
                        completion: .contentProcessed { [connection] _ in connection.cancel() })
    }

    private func close() { lock.withLock { hasEnded = true } }

    private func send(_ type: ScreenShareFormat.FromApp, _ body: [UInt8] = []) {
        connection.send(content: ScreenShareFormat.message(type.rawValue, body), completion: .idempotent)
    }

    private func receive() {
        connection.receive(minimumIncompleteLength: 1, maximumLength: 262_144) { [weak self] data, _, isDone, error in
            guard let self else { return }
            guard let messages = reader.feed(data ?? Data()) else { return close() }
            for (type, unit) in messages {
                guard let type = ScreenShareFormat.FromExtension(rawValue: type) else { continue }
                display.send(unit, pts: display.now, isKeyframe: type == .keyframe)
                lock.withLock { self.untold += 1 }
            }
            if isDone || error != nil { return close() }
            receive()
        }
    }
}
