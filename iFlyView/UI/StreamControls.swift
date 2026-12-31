import PhotosUI
import ReplayKit
import SwiftUI

/// What can be shown on the goggles, on the home screen in Stream mode.
struct StreamControls: View {
    @ObservedObject var player: GogglesPlayer
    @ObservedObject var screen: ScreenShare
    let isConnected: Bool
    @AppStorage(StreamBitrate.key) private var megabits = StreamBitrate.standard
    @State private var item: PhotosPickerItem?
    @State private var isLoading = false
    @State private var picker = BroadcastPicker()

    var body: some View {
        VStack(spacing: 12) {
            HStack(spacing: 12) {
                PhotosPicker(selection: $item, matching: .videos) {
                    label(isLoading ? "Loading Video" : "Play Video", symbol: "film")
                }
                .disabled(!isConnected || isLoading || screen.isActive)
                Button(action: picker.open) {
                    label(screen.isActive ? "Stop Sharing" : "Share Screen",
                          symbol: screen.isActive ? "stop.fill" : "rectangle.on.rectangle")
                }
                .disabled(!isConnected && !screen.isActive)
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
