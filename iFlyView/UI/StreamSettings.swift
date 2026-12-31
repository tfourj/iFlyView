import SwiftUI

/// Bitrate and speed test for Stream mode, in Advanced.
struct StreamSettings: View {
    @EnvironmentObject private var player: GogglesPlayer
    @AppStorage(StreamBitrate.key) private var megabits = StreamBitrate.standard

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text("Stream")
                .font(.subheadline)
                .foregroundStyle(.secondary)
            VStack(spacing: 0) {
                HStack {
                    Text("Bitrate")
                    Spacer()
                    Picker("Bitrate", selection: $megabits) {
                        ForEach(StreamBitrate.choices, id: \.self) { Text("\($0) Mbit/s").tag($0) }
                    }
                    .pickerStyle(.menu)
                    .labelsHidden()
                    .tint(.white)
                }
                .padding(.vertical, 5)
                Rectangle().fill(.white.opacity(0.1)).frame(height: 1)
                Button { player.isTesting ? player.stopTest() : player.testSpeed() } label: {
                    HStack {
                        Text(player.isTesting ? "Stop" : "Test Speed")
                        Spacer()
                        Image(systemName: player.isTesting ? "stop.fill" : "speedometer").foregroundStyle(.secondary)
                    }
                    .padding(.vertical, 11)
                    .contentShape(Rectangle())
                }
            }
            .padding(.horizontal, 14)
            .background(.white.opacity(0.08), in: RoundedRectangle(cornerRadius: 16, style: .continuous))
            if !player.testResult.isEmpty {
                Text(player.testResult)
                    .font(.footnote.monospacedDigit())
                    .foregroundStyle(.secondary)
            }
        }
        .onAppear { megabits = StreamBitrate.current }
    }
}
