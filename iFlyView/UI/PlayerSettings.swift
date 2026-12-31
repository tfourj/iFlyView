import PhotosUI
import SwiftUI

/// Opens a video on the goggles and tests the cable. Experimental, needs the iFlyView mod on the goggles.
struct PlayerSettings: View {
    let close: () -> Void
    @EnvironmentObject private var player: GogglesPlayer
    @AppStorage("playerMegabits") private var megabits = 8
    @State private var item: PhotosPickerItem?
    @State private var isLoading = false

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text("Play on Goggles")
                .font(.subheadline)
                .foregroundStyle(.secondary)
            VStack(alignment: .leading, spacing: 0) {
                HStack {
                    Text("Bitrate")
                    Spacer()
                    Picker("Bitrate", selection: $megabits) {
                        ForEach(GogglesPlayer.bitrates, id: \.self) { Text("\($0) Mbit/s").tag($0) }
                    }
                    .pickerStyle(.menu)
                    .labelsHidden()
                    .tint(.white)
                }
                .padding(.vertical, 5)
                line
                if player.isTesting {
                    row("Stop", symbol: "stop.fill") { player.stopTest() }
                } else {
                    PhotosPicker(selection: $item, matching: .videos) {
                        label(isLoading ? "Loading Video" : "Choose Video", symbol: "film")
                    }
                    .disabled(isLoading)
                    line
                    row("Test Speed", symbol: "speedometer") { player.testSpeed() }
                }
            }
            .padding(.horizontal, 14)
            .background(.white.opacity(0.08), in: RoundedRectangle(cornerRadius: 16, style: .continuous))
            Text(player.testResult.isEmpty ? "Experimental, needs the iFlyView mod on the goggles"
                 : player.testResult)
                .font(.footnote.monospacedDigit())
                .foregroundStyle(.secondary)
        }
        .onAppear { megabits = min(megabits, GogglesPlayer.bitrates.last!) }
        .onChange(of: item) { _, new in
            guard let new else { return }
            item = nil
            isLoading = true
            Task {
                let movie = try? await new.loadTransferable(type: PickedMovie.self)
                isLoading = false
                guard let movie else { return }
                close()
                player.open(movie.url, megabits: megabits)
            }
        }
    }

    private var line: some View {
        Rectangle().fill(.white.opacity(0.1)).frame(height: 1)
    }

    private func row(_ title: String, symbol: String, action: @escaping () -> Void) -> some View {
        Button(action: action) { label(title, symbol: symbol) }
    }

    private func label(_ title: String, symbol: String) -> some View {
        HStack {
            Text(title)
            Spacer()
            Image(systemName: symbol).foregroundStyle(.secondary)
        }
        .padding(.vertical, 11)
        .contentShape(Rectangle())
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
