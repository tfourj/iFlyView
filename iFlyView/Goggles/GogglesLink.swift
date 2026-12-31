import Combine
import ExternalAccessory
import Foundation
import UIKit

enum LinkState { case disconnected, connecting, connected, live }

/// How the goggles are reached: their live view over USB or Wi-Fi, or videos and the screen to them over USB.
enum LinkSource: String, CaseIterable, Identifiable {
    case usb, wifi, stream

    static let key = "linkSource"
    static var current: LinkSource { UserDefaults.standard.string(forKey: key).flatMap(LinkSource.init) ?? .usb }

    var id: Self { self }
    var title: String {
        switch self {
        case .usb: return "USB"
        case .wifi: return "Wi-Fi"
        case .stream: return "Stream"
        }
    }
}

/// The accessory protocol to use over USB. Apart from automatic, these are the ones DJI Fly declares, in the order to
/// try them. The Goggles 3 use the first. iOS only shows accessories whose protocols are also in Info.plist.
enum UsbProtocol: String, CaseIterable, Identifiable {
    case automatic, logiclink, common, video, `protocol`, fly

    static let key = "usbProtocol"
    static var current: UsbProtocol {
        UserDefaults.standard.string(forKey: key).flatMap(UsbProtocol.init) ?? .automatic
    }

    var id: Self { self }
    var title: String { self == .automatic ? "Automatic" : rawValue }
    /// The full names to look for.
    var names: [String] {
        let choices = self == .automatic ? Self.allCases.filter { $0 != .automatic } : [self]
        return choices.map { "com.dji.\($0.rawValue)" }
    }
}

/// One session with the goggles. Reports from any thread.
protocol LinkWorker: AnyObject {
    var onState: (LinkState, String) -> Void { get set }
    var onEnd: () -> Void { get set }
    func start()
    func cancel()
}

/// Finds the goggles and keeps one session open while the app is active.
/// Call everything here from the main thread.
final class GogglesLink: ObservableObject {
    @Published private(set) var state = LinkState.disconnected {
        didSet {
            guard state != oldValue else { return }
            video.linkChanged(to: state)
            updatePiP()
            updateMod()
        }
    }
    /// Technical status. Hidden in the UI until you long-press the home screen.
    @Published private(set) var detail = "No accessory"

    let video: VideoSink
    let player: GogglesPlayer
    let screen: ScreenShare
    let mod: GogglesMod
    private let relay = GogglesRelay()
    private var worker: LinkWorker?
    private var source = LinkSource.current
    private var usbProtocol = UsbProtocol.current
    private var observers: [NSObjectProtocol] = []
    private var screenObserver: AnyCancellable?
    private var isActive = false
    /// Closes the window if the video stays away.
    private var pipTimeout: DispatchWorkItem?
    /// How many names the connected goggles stayed silent on.
    private var silentAttempts = 0

    init(video: VideoSink) {
        self.video = video
        let display = GogglesDisplay(relay: relay)
        player = GogglesPlayer(display: display)
        mod = GogglesMod(display: display)
        screen = ScreenShare(display: display, bitrate: { StreamBitrate.current })
        let nc = NotificationCenter.default
        for name in [Notification.Name.EAAccessoryDidConnect, .EAAccessoryDidDisconnect] {
            observers.append(nc.addObserver(forName: name, object: nil, queue: .main) { [weak self] _ in
                self?.accessoriesChanged()
            })
        }
        EAAccessoryManager.shared().registerForLocalNotifications()
        player.onClose = { [weak self] in
            guard let self else { return }
            // The audio session was given up.
            if screen.isActive { screen.resumeAudio() } else { updatePiP() }
        }
        video.pip.onStop = { [weak self] in self?.suspendUnlessUsed() }
        updatePiP()
        screenObserver = screen.$isActive.dropFirst().removeDuplicates().sink { [weak self] isActive in
            DispatchQueue.main.async { if !isActive { self?.screenShareEnded() } }
        }
    }

    func resume() {
        if !isActive { AppLog.write("App active") }
        isActive = true
        if source == .stream { screen.listen() }
        connect()
    }

    /// The app was left. Keeps the session if the video goes on in Picture in Picture or the screen is shared.
    func enterBackground() {
        AppLog.write("App in background")
        if isUsed { return }
        // The window may open just after the app is left, and sharing the screen starts after a countdown.
        if source == .stream {
            suspendUnlessUsed(after: 6)
        } else if video.pip.opensWhenLeft {
            suspendUnlessUsed()
        } else {
            suspend()
        }
    }

    private var isUsed: Bool { video.pip.isActive || screen.isActive }

    private func screenShareEnded() {
        if UIApplication.shared.applicationState == .background { return suspendUnlessUsed() }
        updatePiP()
    }

    private func updateMod() {
        mod.setAsking(source == .stream && (state == .connected || state == .live))
    }

    /// Picture in Picture is only for live view, and only while there is video unless chosen otherwise. An open window
    /// gets some time first, as the video often comes back. Call when the choice in Settings changes.
    func updatePiP() {
        let isAllowed = source != .stream && (state == .live || PictureInPicture.worksWithoutVideo)
        if isAllowed || source == .stream || !video.pip.isActive {
            pipTimeout?.cancel()
            pipTimeout = nil
            return video.pip.setAllowed(isAllowed)
        }
        guard pipTimeout == nil else { return }    // trying to connect again doesn't give it more time
        let timeout = DispatchWorkItem { [weak self] in
            guard let self else { return }
            pipTimeout = nil
            AppLog.write("PiP closed, no video")
            video.pip.setAllowed(false)
        }
        pipTimeout = timeout
        DispatchQueue.main.asyncAfter(deadline: .now() + 10, execute: timeout)
    }

    private func suspendUnlessUsed(after seconds: Double = 2) {
        var task = UIBackgroundTaskIdentifier.invalid
        let endTask = {
            guard task != .invalid else { return }
            UIApplication.shared.endBackgroundTask(task)
            task = .invalid
        }
        task = UIApplication.shared.beginBackgroundTask(withName: "Wait for use", expirationHandler: endTask)
        DispatchQueue.main.asyncAfter(deadline: .now() + seconds) {
            if UIApplication.shared.applicationState == .background, !self.isUsed { self.suspend() }
            endTask()
        }
    }

    private func suspend() {
        guard isActive else { return }
        AppLog.write("Link closed in background")
        isActive = false
        screen.stopListening()
        video.stopRecording()
        worker?.cancel()
        worker = nil
        state = .disconnected
    }

    /// Call when the choice in Settings changes.
    func sourceChanged() {
        guard source != .current else { return }
        let wasWifi = source == .wifi
        source = .current
        AppLog.write("Connection: \(source.title)")
        if source == .stream {
            video.stopRecording()
            screen.listen()
        } else {
            player.close()
            player.stopTest()
            screen.stop()
            screen.stopListening()
        }
        updatePiP()
        updateMod()
        guard wasWifi || source == .wifi else { return }        // the USB session stays
        disconnect(source == .wifi ? "Wi-Fi" : "No accessory")
        connect()
    }

    /// Call when the USB protocol in Settings changes.
    func usbProtocolChanged() {
        guard usbProtocol != .current else { return }
        usbProtocol = .current
        silentAttempts = 0
        AppLog.write("USB protocol: \(usbProtocol.title)")
        guard source != .wifi else { return }
        disconnect("No accessory")
        connect()
    }

    /// Looks for the goggles on Wi-Fi at once. Call when the phone has joined their network, or to try again.
    func retryWifi() {
        guard source == .wifi, state == .disconnected else { return }
        disconnect("Looking for goggles on Wi-Fi")
        connect()
    }

    private func accessoriesChanged() {
        guard source != .wifi else { return }
        if findGoggles() != nil { connect(); return }
        silentAttempts = 0
        disconnect("No accessory")
        connect()      // says so if one is there without the chosen protocol
    }

    private func disconnect(_ reason: String) {
        video.stopRecording()
        worker?.cancel()
        worker = nil
        set(.disconnected, reason)
    }

    /// The accessory with the best name, and all of its names that are worth trying.
    private func findGoggles() -> (accessory: EAAccessory, names: [String])? {
        let accessories = EAAccessoryManager.shared().connectedAccessories
        let wanted = usbProtocol.names
        for name in wanted {
            if let accessory = accessories.first(where: { $0.protocolStrings.contains(name) }) {
                return (accessory, wanted.filter(accessory.protocolStrings.contains))
            }
        }
        return nil
    }

    private func logAccessories() {
        for accessory in EAAccessoryManager.shared().connectedAccessories {
            AppLog.write("Accessory \(accessory.name), model \(accessory.modelNumber), "
                + "firmware \(accessory.firmwareRevision), "
                + "protocols \(accessory.protocolStrings.joined(separator: ", "))")
        }
    }

    private func set(_ newState: LinkState, _ text: String) {
        // The counts below the first line change every second, so they are logged separately.
        let title = text.prefix { $0 != "\n" }
        if title != detail.prefix(while: { $0 != "\n" }) { AppLog.write(String(title)) }
        detail = text
        if state != newState { state = newState }
    }

    #if MOCKUP
    private var mock: MockFeed?
    private let keepAlive = RecorderKeepAlive()

    /// Plays a connection for design/mockup.sh, which cuts the recording by these times.
    private func connect() {
        guard mock == nil else { return }
        mock = MockFeed { [video] in if self.state == .live { video.enqueue(accessUnit: $0) } }
        let steps: [(Double, LinkState)] = [(4.9, .connecting), (5.8, .connected), (6.5, .live)]
        for (delay, state) in steps {
            DispatchQueue.main.asyncAfter(deadline: .now() + delay) { self.set(state, "Mock \(state)") }
        }
    }
    #else
    private func connect() {
        guard isActive, worker == nil else { return }
        if source == .wifi {
            video.reset(makesKeyframe: true)
            return run(WifiWorker(video: video))
        }
        logAccessories()
        guard let (accessory, names) = findGoggles() else {
            let isOther = !EAAccessoryManager.shared().connectedAccessories.isEmpty
            return set(.disconnected, isOther ? "Accessory without \(usbProtocol.title)" : "No accessory")
        }
        let name = names[silentAttempts % names.count]
        set(.connecting, "Found \(accessory.name)")
        AppLog.write("Using \(name)")
        video.reset()

        run(SessionWorker(accessory: accessory, protocolName: name, hasOtherNames: names.count > 1, video: video,
                          relay: relay))
    }

    private func run(_ w: LinkWorker) {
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
                if (w as? SessionWorker)?.wasSilent == true { self.silentAttempts += 1 }
                self.video.stopRecording()
                // Still plugged in, or on Wi-Fi: try again shortly.
                DispatchQueue.main.asyncAfter(deadline: .now() + 1) { self.connect() }
            }
        }
        worker = w
        w.start()
    }
    #endif
}

/// Counts what arrived in one session, for troubleshooting.
private struct LinkStats {
    var controlFrames = 0
    var videoPackets = 0
    var identityRequests = 0
    var heartbeats = 0
    var kinds: Set<String> = []
}

/// Owns the EASession. All stream work happens on this thread's run loop.
final class SessionWorker: Thread, StreamDelegate, LinkWorker {
    var onState: (LinkState, String) -> Void = { _, _ in }
    var onEnd: () -> Void = {}

    /// Set before `onEnd` if the goggles sent nothing the app knows.
    private(set) var wasSilent = false

    private static let silenceLimit: TimeInterval = 10
    /// Registers again after this long without a frame, which gets paused video going.
    private static let videoLimit: TimeInterval = 0.5
    private let accessory: EAAccessory
    private let protocolName: String
    private let hasOtherNames: Bool
    private let video: VideoSink
    private let relay: GogglesRelay
    private var session: EASession?
    private var outbox: [UInt8] = []
    private var tunnel = Tunnel()
    private var videoChannel = Tunnel.video
    private var unknownPackets: [UInt16: Int] = [:]
    private var assembler = AccessUnitAssembler()
    private static let readSize = 65_536
    /// How much of a video goes out before the next answer to the goggles.
    private static let relaySize = 16_384
    private var readBuffer = [UInt8](repeating: 0, count: SessionWorker.readSize)
    private var seq: UInt16 = 0
    private var registration = Registration(openedAt: Date())
    private var stats = LinkStats()
    private var lastReport = Date.distantPast
    private var reports = 0
    private var liveFrames = 0
    private var lastLiveReport = Date.distantPast
    private var isLive = false
    private var lastVideo = Date.distantPast
    private var ended = false
    private var hasReceived = false
    // To find out why the video paused:
    private var recentMessages: [(time: Date, text: String)] = []
    private var lastBytes = Date.distantPast
    private var packetsSinceFrame = 0
    private var isStalled = false

    init(accessory: EAAccessory, protocolName: String, hasOtherNames: Bool, video: VideoSink, relay: GogglesRelay) {
        self.accessory = accessory
        self.protocolName = protocolName
        self.hasOtherNames = hasOtherNames
        self.video = video
        self.relay = relay
        super.init()
        name = "GogglesLink"
        qualityOfService = .userInteractive
    }

    override func main() {
        defer { onEnd() }

        // The previous session can take a moment to be released.
        for _ in 0..<10 where session == nil && !isCancelled {
            session = EASession(accessory: accessory, forProtocol: protocolName)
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
        let openedAt = Date()
        registration = Registration(openedAt: openedAt)
        onState(.connecting, "Session open, registering")
        let runLoop = CFRunLoopGetCurrent()
        let opening = relay.open { [weak self] in
            CFRunLoopPerformBlock(runLoop, CFRunLoopMode.defaultMode.rawValue) { self?.flush() }
            CFRunLoopWakeUp(runLoop)
        }
        defer { relay.close(opening) }

        while !isCancelled && !ended {
            autoreleasepool {
                let hasVideo = isLive && Date().timeIntervalSince(lastVideo) < Self.videoLimit
                if isLive, !hasVideo { logStall() }
                if registration.isDue(at: Date(), isLive: hasVideo) { register() }
                reportWaiting()
                if hasOtherNames, stats.controlFrames == 0, stats.videoPackets == 0,
                   Date().timeIntervalSince(openedAt) > Self.silenceLimit {
                    AppLog.write("Nothing on \(protocolName), trying the next protocol")
                    wasSilent = true
                    ended = true
                }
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
            lastBytes = Date()
            if !hasReceived {
                hasReceived = true
                AppLog.write("First bytes  \(AppLog.hex(readBuffer[0..<min(n, 24)]))")
            }
            var packets: [(UInt16, [UInt8])] = []
            tunnel.feed(readBuffer[0..<n]) { packets.append(($0, $1)) }
            for (channel, payload) in packets {
                if Tunnel.incomingControls.contains(channel) {
                    DumlFrame.parseAll(payload).forEach(handleControl)
                } else if channel == videoChannel || channel == Tunnel.video || isNewVideo(channel, payload) {
                    if channel != videoChannel { useMainVideo() }
                    stats.videoPackets += 1
                    packetsSinceFrame += 1
                    handleVideo(payload)
                } else {
                    logUnknown(channel, payload)
                }
            }
        }
    }

    /// Goggles can send a second video too, which `isNewVideo` may have found first.
    private func useMainVideo() {
        AppLog.write("Switching from video channel \(videoChannel) to \(Tunnel.video)")
        videoChannel = Tunnel.video
        assembler = AccessUnitAssembler()
    }

    /// Finds the video of goggles that send it on another channel.
    private func isNewVideo(_ channel: UInt16, _ payload: [UInt8]) -> Bool {
        guard stats.videoPackets == 0, startsH264(payload) else { return false }
        logUnknown(channel, payload)
        AppLog.write("Channel \(channel) looks like H.264, using it as video")
        videoChannel = channel
        return true
    }

    /// Logs the first packets of each channel the app doesn't know.
    private func logUnknown(_ channel: UInt16, _ payload: [UInt8]) {
        let count = unknownPackets[channel, default: 0] + 1
        unknownPackets[channel] = count
        guard count <= 3, unknownPackets.count <= 16 else { return }
        AppLog.write("Unknown channel \(channel), \(payload.count) bytes  \(AppLog.hex(payload.prefix(32)))")
    }

    private func handleVideo(_ payload: [UInt8]) {
        guard let unit = assembler.feed(payload) else { return }
        // Frames from before registering are left over from an earlier session.
        guard registration.attempts > 0 else { return }
        video.enqueue(accessUnit: unit)
        if isStalled {
            isStalled = false
            AppLog.write(String(format: "Video back after %.1f s", Date().timeIntervalSince(lastVideo)))
        }
        lastVideo = Date()
        packetsSinceFrame = 0
        if !isLive {
            isLive = true
            liveFrames = 0
            lastLiveReport = lastVideo
            onState(.live, "Live")
        }
        liveFrames += 1
        let elapsed = lastVideo.timeIntervalSince(lastLiveReport)
        if elapsed >= 30 {
            AppLog.write("Live, \(liveFrames) frames in \(Int(elapsed)) s, skipped \(tunnel.skippedBytes)")
            liveFrames = 0
            lastLiveReport = lastVideo
        }
    }

    private func handleControl(_ frame: DumlFrame) {
        stats.controlFrames += 1
        if relay.receive(frame) { return }
        logFirst(frame)
        let wasAccepted = registration.isAccepted
        registration.handle(response: frame)
        if registration.isAccepted, !wasAccepted {
            AppLog.write("Registered after \(registration.attempts) tries")
            if !isLive { onState(.connected, "Registered, no video yet") }
        }

        guard let reply = AppMessages.reply(to: frame) else { return }
        send(reply)
        switch (frame.cmdSet, frame.cmdId) {
        case (0x00, 0x81):
            stats.identityRequests += 1
            registration.identified(at: Date())
        case (0x00, 0x88) where frame.payload.first == 0x19:
            stats.heartbeats += 1
        default: break
        }
    }

    /// Logs each kind of message once, to show what the goggles send. Keeps the last few for `logStall`.
    private func logFirst(_ frame: DumlFrame) {
        let kind = String(format: "%02x -> %02x  %02x/%02x %@", frame.src, frame.dst, frame.cmdSet, frame.cmdId,
                          frame.isResponse ? "response" : "request")
        recentMessages.append((Date(), "\(kind)  \(AppLog.hex(frame.payload.prefix(24)))"))
        if recentMessages.count > 12 { recentMessages.removeFirst() }
        guard stats.kinds.insert(kind).inserted else { return }
        AppLog.write("\(kind)  \(AppLog.hex(frame.payload.prefix(24)))")
    }

    /// Logs once per pause what the goggles sent before it.
    private func logStall() {
        guard !isStalled else { return }
        isStalled = true
        let now = Date()
        AppLog.write(String(format: "No video for %.1f s, last bytes %.1f s ago, %d packets of an unfinished frame",
                            now.timeIntervalSince(lastVideo), now.timeIntervalSince(lastBytes), packetsSinceFrame))
        for message in recentMessages {
            AppLog.write(String(format: "  %.1f s ago  ", now.timeIntervalSince(message.time)) + message.text)
        }
    }

    /// While there is no video, shows once a second what has arrived.
    private func reportWaiting() {
        guard !isLive, Date().timeIntervalSince(lastReport) >= 1 else { return }
        lastReport = Date()
        let counts = """
            version \(registration.isVersionAccepted ? "ok" : "no"), tries \(registration.attempts), \
            identity \(stats.identityRequests), heartbeat \(stats.heartbeats)
            control \(stats.controlFrames), video \(stats.videoPackets), \
            unknown \(unknownPackets.values.reduce(0, +)), skipped \(tunnel.skippedBytes)
            """
        if reports % 10 == 0 { AppLog.write(counts.replacingOccurrences(of: "\n", with: ", ")) }
        reports += 1
        if registration.isAccepted {
            onState(.connected, "Registered, no video yet\n\(counts)")
        } else {
            onState(.connecting, "Session open, registering\n\(counts)")
        }
    }

    private func register() {
        registration.attempted(at: Date())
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
        while output.hasSpaceAvailable {
            if outbox.isEmpty { outbox = relay.next(Self.relaySize) }
            guard !outbox.isEmpty else { return }
            let n = output.write(outbox, maxLength: outbox.count)
            guard n > 0 else { return }
            outbox.removeFirst(n)
        }
    }
}
