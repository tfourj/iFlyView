import CoreMedia
import Foundation
import ImageIO
import Network

/// Encodes the screen and sends it to the app, which passes it on to the goggles.
final class ScreenSender {
    /// Called when the app ended it or can't be reached.
    private let onEnd: (String) -> Void
    private let queue = DispatchQueue(label: "screen sender", qos: .userInteractive)

    // Only used on the queue.
    private var connection: NWConnection?
    private var reader = ScreenShareReader()
    private var fitter: ScreenFitter?
    private var encoder: FrameEncoder?
    private var timer: DispatchSourceTimer?
    private var picture: CVPixelBuffer?
    private var isNew = false                   // `picture` wasn't sent yet
    private var underway = 0
    private var needsKeyframe = false
    private var lastSent = DispatchTime.now()
    private var lastTime = CMTime.zero
    private var giveUpAt = DispatchTime.now()
    private var isOver = false

    private static let notReachable = "Open iFlyView and choose Stream in Settings first"

    init(onEnd: @escaping (String) -> Void) { self.onEnd = onEnd }

    func start() {
        queue.async { [self] in
            giveUpAt = .now() + 5
            connect()
        }
    }

    func stop() {
        queue.sync {
            isOver = true
            cleanUp()
        }
    }

    /// Takes a picture of the screen. Waits until it is scaled, so that iOS doesn't pile up more of them.
    func add(_ screen: CVPixelBuffer, orientation: CGImagePropertyOrientation) {
        queue.sync {
            guard encoder != nil, let fitted = fitter?.fit(screen, orientation: orientation) else { return }
            picture = fitted
            isNew = true
            sendIfPossible()
        }
    }

    // MARK: Connection

    private func connect() {
        guard !isOver, let port = NWEndpoint.Port(rawValue: ScreenShareFormat.port) else { return }
        let options = NWProtocolTCP.Options()
        options.noDelay = true
        let connection = NWConnection(host: "127.0.0.1", port: port, using: NWParameters(tls: nil, tcp: options))
        self.connection = connection
        connection.stateUpdateHandler = { [weak self, weak connection] state in
            guard let self, let connection, connection === self.connection else { return }
            switch state {
            case .ready: receive(from: connection)
            case .waiting, .failed: retry()
            default: break
            }
        }
        connection.start(queue: queue)
    }

    /// The app may just be starting to listen.
    private func retry() {
        connection?.cancel()
        connection = nil
        guard encoder == nil, .now() < giveUpAt else {
            return end(encoder == nil ? Self.notReachable : "iFlyView was closed")
        }
        queue.asyncAfter(deadline: .now() + 0.3) { [weak self] in self?.connect() }
    }

    private func receive(from connection: NWConnection) {
        connection.receive(minimumIncompleteLength: 1, maximumLength: 65_536) { [weak self] data, _, isDone, error in
            guard let self, connection === self.connection else { return }
            for (type, body) in data.flatMap({ self.reader.feed($0) }) ?? [] {
                handle(ScreenShareFormat.FromApp(rawValue: type), body)
            }
            guard !isOver else { return }
            if isDone || error != nil { return end("iFlyView was closed") }
            receive(from: connection)
        }
    }

    private func handle(_ type: ScreenShareFormat.FromApp?, _ body: [UInt8]) {
        switch type {
        case .start:
            fitter = ScreenFitter(width: 1920, height: 1080)
            encoder = FrameEncoder(width: 1920, height: 1080, bitrate: ScreenShareFormat.number(body)) {
                [weak self] unit, _, isKeyframe in
                self?.queue.async { self?.send(unit, isKeyframe) }
            }
            guard fitter != nil, encoder != nil else { return end("No video encoder") }
            startTimer()
        case .taken:
            underway = max(0, underway - 1)
            if isNew { sendIfPossible() }
        case .needsKeyframe:
            needsKeyframe = true
            sendIfPossible()
        case .end: end(String(decoding: body, as: UTF8.self))
        case nil: break
        }
    }

    private func end(_ reason: String) {
        guard !isOver else { return }
        isOver = true
        cleanUp()
        AppLog.write(reason)
        onEnd(reason)
    }

    private func cleanUp() {
        timer?.cancel()
        connection?.cancel()
        connection = nil
        encoder = nil
        fitter = nil
        picture = nil
    }

    // MARK: Pictures

    /// iOS sends nothing while the screen stands still. The goggles still get it now and then, in case one was lost.
    private func startTimer() {
        let timer = DispatchSource.makeTimerSource(queue: queue)
        timer.schedule(deadline: .now() + 0.25, repeating: 0.25)
        timer.setEventHandler { [weak self] in
            guard let self, .now() > lastSent + 0.5 else { return }
            sendIfPossible()
        }
        timer.resume()
        self.timer = timer
    }

    /// Always the latest picture: the ones that come while the cable is busy are left out.
    private func sendIfPossible() {
        guard let encoder, let picture, underway < ScreenShareFormat.windowSize else { return }
        let time = max(CMClockGetTime(CMClockGetHostTimeClock()), lastTime + CMTime(value: 1, timescale: 1_000_000))
        encoder.encode(picture, time: time, forcesKeyframe: needsKeyframe)
        needsKeyframe = false
        isNew = false
        lastTime = time
        lastSent = .now()
    }

    private func send(_ unit: [UInt8], _ isKeyframe: Bool) {
        guard let connection, !isOver else { return }
        underway += 1
        let type: ScreenShareFormat.FromExtension = isKeyframe ? .keyframe : .frame
        connection.send(content: ScreenShareFormat.message(type.rawValue, unit), completion: .idempotent)
    }
}
