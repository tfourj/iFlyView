import PhotosUI
import ReplayKit
import SwiftUI

/// What can be shown on the goggles, on the home screen in Stream mode.
struct StreamControls: View {
    @ObservedObject var player: GogglesPlayer
    @ObservedObject var screen: ScreenShare
    @ObservedObject var mod: GogglesMod
    let isConnected: Bool
    @AppStorage(StreamBitrate.key) private var megabits = StreamBitrate.standard
    @State private var item: PhotosPickerItem?
    @State private var isLoading = false
    @State private var picker = BroadcastPicker()

    private var isReady: Bool { isConnected && mod.status == .running }

    var body: some View {
        VStack(spacing: 12) {
            if isConnected { modStatus }
            HStack(spacing: 12) {
                // Otherwise Photos can convert the video, which may lower its frame rate.
                PhotosPicker(selection: $item, matching: .videos, preferredItemEncoding: .current) {
                    label(isLoading ? "Loading Video" : "Play Video", symbol: "film")
                }
                .disabled(!isReady || isLoading || screen.isActive)
                Button(action: picker.open) {
                    label(screen.isActive ? "Stop Sharing" : "Share Screen",
                          symbol: screen.isActive ? "stop.fill" : "rectangle.on.rectangle")
                }
                .disabled(!isReady && !screen.isActive)
            }
            .buttonStyle(.plain)
            if !screen.status.isEmpty {
                Text(screen.status)
                    .font(.footnote.monospacedDigit())
                    .multilineTextAlignment(.center)
                    .foregroundStyle(.secondary)
            }
        }
        .background { picker.frame(width: 1, height: 1).opacity(0.01).accessibilityHidden(true) }
        .onChange(of: item) { _, new in
            guard let new else { return }
            item = nil
            isLoading = true
            Task {
                let movie = try? await new.loadTransferable(type: PickedMovie.self)
                isLoading = false
                if let movie { player.open(movie.url, megabits: megabits) }
            }
        }
    }

    private var modStatus: some View {
        VStack(spacing: 4) {
            switch mod.status {
            case .checking:
                Text("Looking for the iFlyView Mod").foregroundStyle(.secondary)
            case .running:
                Label("iFlyView Mod Running", systemImage: "checkmark.circle.fill").foregroundStyle(.green)
            case .silent:
                Label("iFlyView Mod Not Running", systemImage: "exclamationmark.triangle.fill")
                    .foregroundStyle(.orange)
                Text("If it's installed, start it on the goggles, under Mods.")
                    .font(.footnote)
                    .foregroundStyle(.secondary)
            }
        }
        .font(.subheadline)
        .multilineTextAlignment(.center)
        .accessibilityElement(children: .combine)
    }

    private func label(_ title: String, symbol: String) -> some View {
        Label(title, systemImage: symbol)
            .font(.subheadline.weight(.medium))
            .padding(.horizontal, 16)
            .frame(height: 44)
            .background(.white.opacity(0.12), in: Capsule())
            .contentShape(Capsule())
    }
}

/// iOS starts and stops sharing the screen only from its own button, which `open` presses.
private struct BroadcastPicker: UIViewRepresentable {
    private let view = RPSystemBroadcastPickerView(frame: CGRect(x: 0, y: 0, width: 44, height: 44))

    func makeUIView(context: Context) -> RPSystemBroadcastPickerView {
        view.preferredExtension = Bundle.main.bundleIdentifier.map { $0 + ".ScreenShare" }
        view.showsMicrophoneButton = false
        return view
    }

    func updateUIView(_ view: RPSystemBroadcastPickerView, context: Context) {}

    func open() {
        for case let button as UIButton in view.subviews { button.sendActions(for: .touchUpInside) }
    }
}

/// A copy of the chosen video, which replaces the one before.
struct PickedMovie: Transferable {
    let url: URL

    private static let folder = FileManager.default.temporaryDirectory.appending(path: "PickedMovie")

    static func remove() { try? FileManager.default.removeItem(at: folder) }

    static var transferRepresentation: some TransferRepresentation {
        FileRepresentation(importedContentType: .movie) { received in
            remove()
            try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
            let url = folder.appending(path: received.file.lastPathComponent)
            try FileManager.default.copyItem(at: received.file, to: url)
            return PickedMovie(url: url)
        }
    }
}
