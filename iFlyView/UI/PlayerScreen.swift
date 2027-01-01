import AVFoundation
import SwiftUI

/// Shows the player while a video is open.
struct PlayerOverlay: View {
    @ObservedObject var player: GogglesPlayer

    var body: some View {
        ZStack {
            if player.isOpen { PlayerScreen(player: player).transition(.opacity) }
        }
        .animation(.easeInOut(duration: 0.25), value: player.isOpen)
    }
}

/// Controls a video that plays on the goggles, with its picture on the phone too.
private struct PlayerScreen: View {
    @ObservedObject var player: GogglesPlayer
    @AppStorage(VideoSettings.statsKey) private var showsStats = false
    @Environment(\.scenePhase) private var phase
    @State private var showControls = true
    @State private var touches = 0
    /// Where the slider is held.
    @State private var scrubbing: Double?

    private var areControlsShown: Bool { showControls || !player.isPlaying || scrubbing != nil }

    var body: some View {
        ZStack {
            Color.black.ignoresSafeArea()
            PhonePicture(player: player.phone, preview: player.preview.layer, showsPreview: player.showsPreview)
                .ignoresSafeArea()
                .accessibilityHidden(true)
            Color.black.opacity(areControlsShown ? 0.45 : 0).ignoresSafeArea()
            Color.clear
                .contentShape(Rectangle())
                .onTapGesture { showControls.toggle(); touches += 1 }
                .accessibilityLabel("Show or hide controls")
                .accessibilityAddTraits(.isButton)
            center
            if areControlsShown {
                VStack {
                    HStack {
                        button("xmark", "Close", size: 19) {
                            player.close()
                            PickedMovie.remove()
                        }
                        Spacer()
                    }
                    Spacer()
                    if player.phase == .ready { timeline }
                }
                .padding(.horizontal, 12)
                .padding(.vertical, 8)
                .transition(.opacity)
            }
        }
        .foregroundStyle(.white)
        .overlay(alignment: .topTrailing) {
            if showsStats, !player.stats.isEmpty {
                Text(player.stats)
                    .font(.caption2.monospacedDigit())
                    .multilineTextAlignment(.trailing)
                    .foregroundStyle(.white)
                    .padding(12)
            }
        }
        .animation(.easeInOut(duration: 0.25), value: areControlsShown)
        .onChange(of: phase) { if phase == .background { player.pause() } }
        .task(id: touches) {
            guard showControls else { return }
            try? await Task.sleep(for: .seconds(3))
            if !Task.isCancelled, !UIAccessibility.isVoiceOverRunning { showControls = false }
        }
    }

    @ViewBuilder private var center: some View {
        switch player.phase {
        case .connecting:
            ProgressView().controlSize(.large).tint(.white)
        case .failed(let text):
            VStack(spacing: 16) {
                Text(text).multilineTextAlignment(.center)
                Button("Try Again") { player.retry() }
                    .buttonStyle(.bordered)
                    .tint(.white)
            }
            .padding(.horizontal, 60)
        case .ready:
            if areControlsShown {
                HStack(spacing: 44) {
                    button("gobackward.10", "Back 10 seconds", size: 28) { player.skip(by: -10) }
                    button(player.isPlaying ? "pause.fill" : "play.fill", player.isPlaying ? "Pause" : "Play",
                           size: 44) { player.togglePlaying() }
                    button("goforward.10", "Forward 10 seconds", size: 28) { player.skip(by: 10) }
                }
                .transition(.opacity)
            }
        }
    }

    private var timeline: some View {
        let shown = scrubbing ?? player.position
        return HStack(spacing: 12) {
            Text(Self.time(shown))
            Slider(value: Binding(get: { shown }, set: { scrubbing = $0 }), in: 0...max(0.1, player.duration)) {
                Text("Position")
            } onEditingChanged: { isHeld in
                if !isHeld, let target = scrubbing {
                    player.seek(to: target)
                    scrubbing = nil
                }
                touches += 1
            }
            .tint(.white)
            .accessibilityValue(Self.time(shown))
            Text(Self.time(player.duration))
        }
        .font(.footnote.monospacedDigit())
        .padding(.horizontal, 12)
    }

    private func button(_ symbol: String, _ label: String, size: CGFloat, action: @escaping () -> Void) -> some View {
        Button {
            action()
            showControls = true
            touches += 1
        } label: {
            Image(systemName: symbol)
                .font(.system(size: size, weight: .medium))
                .frame(width: size + 29, height: size + 29)
                .contentShape(Rectangle())
        }
        .accessibilityLabel(label)
    }

    private static func time(_ seconds: Double) -> String {
        let total = Int(seconds)
        let short = String(format: "%d:%02d", total / 60 % 60, total % 60)
        return total < 3600 ? short : String(format: "%d:%02d:%02d", total / 3600, total / 60 % 60, total % 60)
    }
}

private struct PhonePicture: UIViewRepresentable {
    let player: AVPlayer
    let preview: AVSampleBufferDisplayLayer
    let showsPreview: Bool

    final class LayerView: UIView {
        var preview: CALayer?
        override class var layerClass: AnyClass { AVPlayerLayer.self }

        override func layoutSubviews() {
            super.layoutSubviews()
            CATransaction.begin()
            CATransaction.setDisableActions(true)
            preview?.frame = bounds
            CATransaction.commit()
        }
    }

    func makeUIView(context: Context) -> LayerView {
        let view = LayerView()
        (view.layer as? AVPlayerLayer)?.player = player
        view.preview = preview
        view.layer.addSublayer(preview)
        view.isUserInteractionEnabled = false
        return view
    }

    func updateUIView(_ view: LayerView, context: Context) { preview.isHidden = !showsPreview }
}
