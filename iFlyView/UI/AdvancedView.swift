import SwiftUI

/// Connection, decoder, smoothing and stats, shown inside the settings card.
struct AdvancedView: View {
    let back: () -> Void
    let close: () -> Void
    @AppStorage(LinkSource.key) private var source = LinkSource.usb
    @AppStorage(VideoSettings.decoderKey) private var decoder = VideoDecoder.automatic
    @AppStorage(VideoSettings.smoothingKey) private var isSmooth = false
    @AppStorage(VideoSettings.statsKey) private var showsStats = false

    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            HStack {
                CardButton(symbol: "chevron.left", label: "Back", action: back)
                Spacer()
                CardButton(symbol: "xmark", label: "Close", action: close)
            }
            .overlay { Text("Advanced").font(.title3.weight(.semibold)) }

            VStack(alignment: .leading, spacing: 8) {
                Text("Connection")
                    .font(.subheadline)
                    .foregroundStyle(.secondary)
                Picker("Connection", selection: $source) {
                    ForEach(LinkSource.allCases) { Text($0.title).tag($0) }
                }
                .pickerStyle(.segmented)
                if source == .wifi { note("Experimental. Uses Bluetooth to find the goggles and join their Wi-Fi") }
            }

            VStack(alignment: .leading, spacing: 8) {
                Text("Decoder")
                    .font(.subheadline)
                    .foregroundStyle(.secondary)
                Picker("Decoder", selection: $decoder) {
                    ForEach(VideoDecoder.allCases) { Text($0.title).tag($0) }
                }
                .pickerStyle(.segmented)
                note("Changes at the next keyframe or connection")
            }

            VStack(spacing: 0) {
                Toggle(isOn: $isSmooth) {
                    VStack(alignment: .leading, spacing: 2) {
                        Text("Smooth Playback")
                        note("Adds about two frames of delay")
                    }
                }
                .padding(.vertical, 11)
                Rectangle().fill(.white.opacity(0.1)).frame(height: 1)
                Toggle("Stats for Nerds", isOn: $showsStats)
                    .padding(.vertical, 11)
            }
            .tint(.green)
            .padding(.horizontal, 14)
            .background(.white.opacity(0.08), in: RoundedRectangle(cornerRadius: 16, style: .continuous))
        }
        .foregroundStyle(.white)
        .buttonStyle(.plain)
        .padding(18)
    }

    private func note(_ text: String) -> some View {
        Text(text).font(.footnote).foregroundStyle(.secondary)
    }
}
