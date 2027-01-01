import SwiftUI

/// Wi-Fi tuning, stream, decoder, Picture in Picture, smoothing, stats and USB protocol, shown inside the settings card.
struct AdvancedView: View {
    let back: () -> Void
    let close: () -> Void
    @AppStorage(LinkSource.key) private var source = LinkSource.usb
    @AppStorage(UsbProtocol.key) private var usbProtocol = UsbProtocol.automatic
    @AppStorage(WifiSettings.windowKey) private var window = WifiSettings().window
    @AppStorage(WifiSettings.packetsPerAckKey) private var packetsPerAck = WifiSettings().packetsPerAck
    @AppStorage(WifiSettings.patienceKey) private var patience = WifiSettings().patience
    @AppStorage(WifiSettings.resendsKey) private var resends = WifiSettings().resends
    @AppStorage(VideoSettings.decoderKey) private var decoder = VideoDecoder.automatic
    @AppStorage(VideoSettings.smoothingKey) private var isSmooth = false
    @AppStorage(VideoSettings.statsKey) private var showsStats = false
    @AppStorage(PictureInPicture.automaticKey) private var startsPiP = true
    @AppStorage(PictureInPicture.withoutVideoKey) private var pipWithoutVideo = false

    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            HStack {
                CardButton(symbol: "chevron.left", label: "Back", action: back)
                Spacer()
                CardButton(symbol: "xmark", label: "Close", action: close)
            }
            .overlay { Text("Advanced").font(.title3.weight(.semibold)) }

            if source == .wifi { wifiTuning }
            if source == .stream { StreamSettings() }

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
                if PictureInPicture.isSupported, source != .stream {
                    Toggle(isOn: $startsPiP) {
                        VStack(alignment: .leading, spacing: 2) {
                            Text("Start PiP Automatically")
                            note("When you leave the app")
                        }
                    }
                    .padding(.vertical, 11)
                    Rectangle().fill(.white.opacity(0.1)).frame(height: 1)
                    Toggle(isOn: $pipWithoutVideo) {
                        VStack(alignment: .leading, spacing: 2) {
                            Text("Show PiP Without Video")
                            note("Off closes it after 10 seconds without video")
                        }
                    }
                    .padding(.vertical, 11)
                    Rectangle().fill(.white.opacity(0.1)).frame(height: 1)
                }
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

            if source != .wifi {
                choice("USB Protocol", $usbProtocol, UsbProtocol.allCases, note: "Reconnects when changed") { $0.title }
                    .padding(.horizontal, 14)
                    .background(.white.opacity(0.08), in: RoundedRectangle(cornerRadius: 16, style: .continuous))
            }
        }
        .foregroundStyle(.white)
        .buttonStyle(.plain)
        .padding(18)
    }

    private var tuning: WifiSettings {
        WifiSettings(window: window, packetsPerAck: packetsPerAck, patience: patience, resends: resends)
    }

    private var wifiTuning: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack {
                Text("Wi-Fi Tuning").foregroundStyle(.secondary)
                Spacer()
                if tuning != WifiSettings() {
                    Button("Reset", action: resetWifi)
                }
            }
            .font(.subheadline)
            VStack(spacing: 0) {
                choice("Packet Window", $window, WifiSettings.windows, note: "Reconnects when changed") { "\($0)" }
                Rectangle().fill(.white.opacity(0.1)).frame(height: 1)
                choice("Confirm Every", $packetsPerAck, WifiSettings.ackSteps) { "\($0) packets" }
                Rectangle().fill(.white.opacity(0.1)).frame(height: 1)
                Toggle(isOn: $resends) {
                    VStack(alignment: .leading, spacing: 2) {
                        Text("Resend Lost Packets")
                        note("Off avoids waiting, but the picture breaks up")
                    }
                }
                .tint(.green)
                .padding(.vertical, 11)
                Rectangle().fill(.white.opacity(0.1)).frame(height: 1)
                choice("Wait Before Resend", $patience, WifiSettings.patienceSteps) { "\($0) ms" }
                    .disabled(!resends)
                    .opacity(resends ? 1 : 0.4)
            }
            .padding(.horizontal, 14)
            .background(.white.opacity(0.08), in: RoundedRectangle(cornerRadius: 16, style: .continuous))
        }
    }

    private func resetWifi() {
        let standard = WifiSettings()
        window = standard.window
        packetsPerAck = standard.packetsPerAck
        patience = standard.patience
        resends = standard.resends
    }

    private func choice<Value: Hashable>(_ title: String, _ selection: Binding<Value>, _ values: [Value],
                                         note text: String? = nil,
                                         label: @escaping (Value) -> String) -> some View {
        HStack {
            VStack(alignment: .leading, spacing: 2) {
                Text(title)
                if let text { note(text) }
            }
            Spacer()
            Picker(title, selection: selection) {
                ForEach(values, id: \.self) { Text(label($0)).tag($0) }
            }
            .pickerStyle(.menu)
            .labelsHidden()
            .tint(.white)
        }
        .padding(.vertical, 5)
    }

    private func note(_ text: String) -> some View {
        Text(text).font(.footnote).foregroundStyle(.secondary)
    }
}
