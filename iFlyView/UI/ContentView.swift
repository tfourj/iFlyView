import SwiftUI

struct ContentView: View {
    @ObservedObject var link: GogglesLink
    @ObservedObject var video: VideoSink
    @ObservedObject var helper: ConnectHelper
    @Environment(\.scenePhase) private var phase
    @AppStorage(ScreenOrientation.key) private var orientation = ScreenOrientation.landscape
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var isStarting = true
    @State private var isOutlineShown = false
    @State private var outlineAngle = 0.0
    @State private var outlineFrame = CGRect.zero
    @State private var revealStep = Reveal.hidden
    @AppStorage("fillScreen") private var fillScreen = false
    @AppStorage(LinkSource.key) private var source = LinkSource.usb
    @AppStorage(UsbProtocol.key) private var usbProtocol = UsbProtocol.automatic
    @AppStorage(PictureInPicture.automaticKey) private var startsPiP = true
    @AppStorage(PictureInPicture.withoutVideoKey) private var pipWithoutVideo = false
    @State private var isSettingsOpen = false
    @State private var settingsButton = CGRect.zero

    /// The splash is the home screen as it looks when not connected, whatever the link is doing.
    /// While streaming to the goggles, their live view isn't shown.
    private var state: LinkState {
        if isStarting { return .disconnected }
        return source == .stream && link.state == .live ? .connected : link.state
    }
    private var reveal: Reveal { state == .live ? revealStep : .hidden }
    private var canSearch: Bool {
        source == .wifi && !isStarting && link.state == .disconnected && phase != .background
    }
    private var canReveal: Bool { state == .live && video.pictureSize != nil }

    var body: some View {
        ZStack {
            Color.black.ignoresSafeArea()
            VideoView(layer: video.layer, reveal: reveal, outline: outlineFrame,
                      pictureSize: video.pictureSize ?? .zero, isFilling: fillScreen)
                .ignoresSafeArea()
                .opacity(reveal == .hidden ? 0 : 1)
            if reveal == .full {
                ViewerView(video: video, pip: video.pip, isSettingsOpen: $isSettingsOpen,
                           settingsButton: $settingsButton)
                    .transition(.opacity)
            } else {
                HomeView(state: state, detail: link.detail, isStarting: isStarting,
                         isOutlineShown: isOutlineShown, outlineAngle: outlineAngle,
                         showsStatus: helper.step == .idle, streamControls: streamControls,
                         reveal: reveal, outlineFrame: $outlineFrame,
                         isSettingsOpen: $isSettingsOpen, settingsButton: $settingsButton)
                    .transition(.opacity)
            }
            if helper.step != .idle {
                ConnectCard(helper: helper)
                    .padding(.bottom, 16)
                    .frame(maxHeight: .infinity, alignment: .bottom)
                    .transition(.opacity.combined(with: .move(edge: .bottom)))
            }
            if isSettingsOpen {
                SettingsOverlay(source: settingsButton, findGoggles: findGoggles) {
                    isSettingsOpen = false
                }
                    .environmentObject(link.player)
                    .transition(.identity)
            }
            PlayerOverlay(player: link.player)
            if let notice = video.notice { Toast(text: notice) }
            if AppVersion.isDebug { DebugLabel() }
        }
        .animation(.easeInOut(duration: 0.35), value: state)
        .animation(.easeInOut(duration: 0.25), value: video.notice)
        .animation(.easeInOut(duration: 0.3), value: helper.step == .idle)
        .onChange(of: canSearch, initial: true) { helper.setSearching(canSearch) }
        .onChange(of: helper.joins) { link.retryWifi() }
        .onChange(of: orientation) { orientation.apply() }
        .onChange(of: source) { link.sourceChanged() }
        .onChange(of: usbProtocol) { link.usbProtocolChanged() }
        .onChange(of: startsPiP, initial: true) { video.pip.setAutomatic(startsPiP) }
        .onChange(of: pipWithoutVideo) { link.updatePiP() }
        .statusBarHidden()
        .persistentSystemOverlays(.hidden)
        .task {
            if isStarting { await showSplash() }
        }
        .onChange(of: state) { if state != .live { revealStep = .hidden } }
        .task(id: canReveal) {
            if canReveal { await showVideo() }
        }
        .task(id: video.notice) {
            guard video.notice != nil else { return }
            try? await Task.sleep(nanoseconds: 2_000_000_000)
            if !Task.isCancelled { video.notice = nil }
        }
    }

    private var streamControls: StreamControls? {
        guard source == .stream else { return nil }
        return StreamControls(player: link.player, screen: link.screen, mod: link.mod, isConnected: state == .connected)
    }

    private var findGoggles: (() -> Void)? {
        guard canSearch else { return nil }
        return {
            link.retryWifi()
            helper.searchAgain()
        }
    }

    /// Turns the screen while it is still black, then turns the outline from how the phone is held to match.
    private func showSplash() async {
        let turned = await ScreenOrientation.release()
        outlineAngle = reduceMotion ? 0 : -turned
        withAnimation(.easeOut(duration: 0.4)) { isOutlineShown = true }
        try? await Task.sleep(for: .seconds(1))
        if outlineAngle != 0 {
            // Starts gently, speeds up, then lands softly.
            withAnimation(.timingCurve(0.7, 0, 0.2, 1, duration: 1.8)) { outlineAngle = 0 }
            try? await Task.sleep(for: .seconds(1.65))
        }
        withAnimation(.smooth(duration: 0.6)) { isStarting = false }
    }

    /// Shows the video inside the outline, then lets it grow to fill the screen.
    private func showVideo() async {
        guard !reduceMotion, !video.pip.isActive, UIApplication.shared.applicationState != .background else {
            withAnimation(.easeInOut(duration: 0.35)) { revealStep = .full }
            return
        }
        do {
            try await Task.sleep(for: .seconds(0.4))    // the outline settles after connecting
            withAnimation(.easeOut(duration: 0.4)) { revealStep = .inside }
            try await Task.sleep(for: .seconds(0.9))
            revealStep = .zooming
            try await Task.sleep(for: .seconds(VideoView.zoomDuration))
            withAnimation(.easeInOut(duration: 0.25)) { revealStep = .full }
        } catch {}    // the video stopped
    }
}

// MARK: - Home

struct HomeView: View {
    let state: LinkState
    let detail: String
    let isStarting: Bool
    let isOutlineShown: Bool
    let outlineAngle: Double
    /// Off while the connect card is in its place.
    let showsStatus: Bool
    /// Only in Stream mode.
    let streamControls: StreamControls?
    let reveal: Reveal
    @Binding var outlineFrame: CGRect
    @Binding var isSettingsOpen: Bool
    @Binding var settingsButton: CGRect
    @Environment(\.accessibilityVoiceOverEnabled) private var voiceOver
    @State private var waveStart = Date.now
    @State private var showDetail = false
    @State private var showControls = false
    @State private var touches = 0

    private static let outlineWidth: CGFloat = 220

    private var isConnected: Bool { state == .connected || state == .live }

    private var title: String {
        switch state {
        case .disconnected: return "Not Connected"
        case .connecting: return "Connecting"
        case .connected, .live: return "Connected"
        }
    }

    var body: some View {
        content
            .rotationEffect(.degrees(outlineAngle))
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .ignoresSafeArea()
            .overlay(alignment: .bottom) {
                if showDetail {
                    Text(detail)
                        .font(.footnote.monospaced())
                        .foregroundStyle(.secondary)
                        .multilineTextAlignment(.center)
                        .padding()
                }
            }
            .contentShape(Rectangle())
            .onTapGesture { showControls.toggle(); touches += 1 }
            .onLongPressGesture { showDetail.toggle() }
            .overlay(alignment: .topTrailing) {
                if !isStarting, showControls || isSettingsOpen || voiceOver {
                    SettingsButton(frame: $settingsButton, isOpen: isSettingsOpen) { isSettingsOpen = true }
                        .padding(8)
                        .transition(.opacity)
                }
            }
            .allowsHitTesting(!isStarting)
            .animation(.easeInOut(duration: 0.25), value: showControls)
            .onChange(of: isSettingsOpen) { showControls = true; touches += 1 }
            .onChange(of: isOutlineShown) { waveStart = .now }
            .task(id: touches) {
                guard showControls, !isSettingsOpen else { return }
                try? await Task.sleep(nanoseconds: 3_000_000_000)
                if !Task.isCancelled { showControls = false }
            }
    }

    private var content: some View {
        VStack(spacing: streamControls == nil ? 40 : 28) {
            outline
                .accessibilityHidden(true)
                .onGeometryChange(for: CGRect.self) { $0.frame(in: .global) } action: { outlineFrame = $0 }
                .opacity(isOutlineShown && reveal != .zooming ? 1 : 0)    // VideoView draws it while it grows
            if !isStarting {
                status
                    .opacity(reveal == .zooming || !showsStatus ? 0 : 1)
                    .animation(.easeOut(duration: 0.25), value: reveal)
                    .transition(.opacity)
                streamControls
                    .transition(.opacity)
            }
        }
    }

    private var status: some View {
        VStack(spacing: 6) {
            HStack(spacing: 8) {
                if isConnected { Circle().fill(.green).frame(width: 8, height: 8) }
                titleText
            }
            if isConnected, streamControls == nil {
                Text("Waiting for Video")
                    .font(.subheadline)
                    .foregroundStyle(.secondary)
                    .opacity(reveal == .hidden ? 1 : 0)
            }
        }
        .accessibilityElement(children: .combine)
    }

    /// Moves like the outline, with the same light passing over both.
    @ViewBuilder private var titleText: some View {
        let text = Text(title).font(.title3.weight(.medium))
        if state == .disconnected {
            text.foregroundStyle(.secondary).overlay {
                Wave(start: waveStart)
                    .frame(width: Self.outlineWidth)
                    .mask { text }
                    .accessibilityHidden(true)
            }
        } else if state == .connecting {
            pulsing(text.foregroundStyle(.white))
        } else {
            text.foregroundStyle(.white)
        }
    }

    private func pulsing(_ view: some View) -> some View {
        view.phaseAnimator([0.35, 1.0]) { view, opacity in
            view.opacity(opacity)
        } animation: { _ in
            .easeInOut(duration: 0.9)
        }
    }

    @ViewBuilder private var outline: some View {
        let image = Image("Goggles")
            .resizable()
            .scaledToFit()
            .frame(width: Self.outlineWidth)
            .foregroundStyle(.white)
        if state == .disconnected {
            image.opacity(0.25).overlay {
                if isOutlineShown { image.mask { Wave(start: waveStart) } }
            }
        } else if state == .connecting {
            pulsing(image)
        } else {
            image
        }
    }
}

/// Always on screen in debug builds.
private struct DebugLabel: View {
    var body: some View {
        Text("DEBUG")
            .font(.caption2.weight(.bold))
            .foregroundStyle(.orange)
            .padding(8)
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .bottomLeading)
            .allowsHitTesting(false)
    }
}

/// A soft band of light that moves from left to right, again and again.
struct Wave: View {
    let start: Date
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    private static let period = 2.6

    var body: some View {
        TimelineView(.animation(paused: reduceMotion)) { context in
            GeometryReader { proxy in
                let time = max(0, context.date.timeIntervalSince(start))
                let progress = time.truncatingRemainder(dividingBy: Self.period) / Self.period
                let band = proxy.size.width * 0.8
                LinearGradient(colors: [.clear, .white, .clear], startPoint: .leading, endPoint: .trailing)
                    .frame(width: band)
                    .offset(x: -band + (proxy.size.width + band) * progress)
            }
        }
        .opacity(reduceMotion ? 0 : 0.85)
    }
}

// MARK: - Viewer

struct ViewerView: View {
    @ObservedObject var video: VideoSink
    @ObservedObject var pip: PictureInPicture
    @Binding var isSettingsOpen: Bool
    @Binding var settingsButton: CGRect
    @AppStorage("fillScreen") private var fillScreen = false
    @AppStorage(VideoSettings.statsKey) private var showsStats = false
    @State private var showControls = true
    @State private var touches = 0

    private var isRecording: Bool { video.recordingSince != nil }

    var body: some View {
        ZStack {
            Color.clear
                .contentShape(Rectangle())
                .onTapGesture { showControls.toggle(); touches += 1 }
                .accessibilityLabel("Show or hide controls")
                .accessibilityAddTraits(.isButton)

            VStack {
                if let start = video.recordingSince { RecordingTime(start: start) }
                Spacer()
                if showControls {
                    HStack(spacing: 28) {
                        RecordButton(isRecording: isRecording) {
                            isRecording ? video.stopRecording() : video.startRecording()
                            touches += 1
                        }
                        Button {
                            fillScreen.toggle()
                            touches += 1
                        } label: {
                            Image(systemName: fillScreen ? "arrow.down.right.and.arrow.up.left"
                                                         : "arrow.up.left.and.arrow.down.right")
                                .font(.system(size: 19, weight: .medium))
                                .frame(width: 48, height: 48)
                        }
                        .accessibilityLabel(fillScreen ? "Fit video" : "Fill screen")
                        if PictureInPicture.isSupported {
                            Button {
                                pip.toggle()
                                touches += 1
                            } label: {
                                Image(systemName: pip.isActive ? "pip.exit" : "pip.enter")
                                    .font(.system(size: 19, weight: .medium))
                                    .frame(width: 48, height: 48)
                            }
                            .disabled(!pip.isPossible && !pip.isActive)
                            .accessibilityLabel(pip.isActive ? "Stop Picture in Picture" : "Picture in Picture")
                        }
                        SettingsButton(frame: $settingsButton, isOpen: isSettingsOpen) { isSettingsOpen = true }
                    }
                    .foregroundStyle(.white)
                    .padding(.horizontal, 18)
                    .padding(.vertical, 8)
                    .background(.ultraThinMaterial, in: Capsule())
                    .transition(.opacity.combined(with: .move(edge: .bottom)))
                }
            }
            .padding(.vertical, 16)
        }
        .overlay(alignment: .topLeading) {
            if showsStats {
                StatsOverlay(feed: video.feed)
                    .padding(12)
                    .padding(.top, isRecording ? 44 : 0)    // below the recording time
            }
        }
        .animation(.easeInOut(duration: 0.25), value: showControls)
        .onChange(of: isSettingsOpen) { touches += 1 }
        .task(id: touches) {
            guard showControls, !isSettingsOpen else { return }
            try? await Task.sleep(nanoseconds: 3_000_000_000)
            if !Task.isCancelled, !UIAccessibility.isVoiceOverRunning { showControls = false }
        }
    }
}

struct RecordButton: View {
    let isRecording: Bool
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            ZStack {
                Circle().strokeBorder(.white, lineWidth: 3)
                RoundedRectangle(cornerRadius: isRecording ? 5 : 18, style: .continuous)
                    .fill(.red)
                    .frame(width: isRecording ? 20 : 36, height: isRecording ? 20 : 36)
            }
            .frame(width: 48, height: 48)
        }
        .animation(.easeInOut(duration: 0.2), value: isRecording)
        .accessibilityLabel(isRecording ? "Stop recording" : "Record")
    }
}

struct RecordingTime: View {
    let start: Date

    var body: some View {
        HStack(spacing: 6) {
            Circle().fill(.red).frame(width: 8, height: 8)
            Text(start, style: .timer)
                .font(.subheadline.weight(.medium).monospacedDigit())
                .foregroundStyle(.white)
        }
        .fixedSize()
        .padding(.horizontal, 12)
        .padding(.vertical, 6)
        .background(.ultraThinMaterial, in: Capsule())
    }
}

struct Toast: View {
    let text: String

    var body: some View {
        Text(text)
            .font(.subheadline.weight(.medium))
            .foregroundStyle(.white)
            .padding(.horizontal, 16)
            .padding(.vertical, 10)
            .background(.ultraThinMaterial, in: Capsule())
            .frame(maxHeight: .infinity, alignment: .top)
            .padding(.top, 16)
            .transition(.opacity)
    }
}
