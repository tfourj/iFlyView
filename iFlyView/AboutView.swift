import SwiftUI

/// The app's icon, version, developer and source, shown inside the settings card.
struct AboutView: View {
    let back: () -> Void
    let close: () -> Void

    private static let repository = URL(string: "https://github.com/tfourj/iFlyView")!

    private static let version: String = {
        let info = Bundle.main.infoDictionary ?? [:]
        var version = info["CFBundleShortVersionString"] as? String ?? "?"
        var build = info["CFBundleVersion"] as? String ?? "?"
        if version.hasPrefix("100.") {      // TestFlight builds
            version = info["DISPLAY_VERSION"] as? String ?? version
            build = info["DISPLAY_BUILD"] as? String ?? build
        }
        let isFinal = (info["APP_FINAL"] as? String)?.lowercased() == "true"
        return isFinal ? "v\(version)" : "v\(version) (\(build))"
    }()

    var body: some View {
        VStack(spacing: 18) {
            HStack {
                CardButton(symbol: "chevron.left", label: "Back", action: back)
                Spacer()
                CardButton(symbol: "xmark", label: "Close", action: close)
            }
            .overlay(alignment: .top) { icon }
            .padding(.bottom, 46)

            VStack(spacing: 3) {
                Text("iFlyView").font(.title3.weight(.semibold))
                Text(Self.version)
                    .font(.subheadline.monospacedDigit())
                    .foregroundStyle(.secondary)
            }
            .accessibilityElement(children: .combine)

            VStack(spacing: 0) {
                HStack {
                    Text("Developer")
                    Spacer()
                    Text("TfourJ").foregroundStyle(.secondary)
                }
                .padding(.vertical, 13)
                .accessibilityElement(children: .combine)

                Rectangle().fill(.white.opacity(0.1)).frame(height: 1)

                Link(destination: Self.repository) {
                    HStack {
                        Text("GitHub")
                        Spacer()
                        Image(systemName: "arrow.up.right")
                            .font(.footnote.weight(.semibold))
                            .foregroundStyle(.secondary)
                    }
                    .padding(.vertical, 13)
                    .contentShape(Rectangle())
                }
            }
            .padding(.horizontal, 14)
            .background(.white.opacity(0.08), in: RoundedRectangle(cornerRadius: 16, style: .continuous))
        }
        .foregroundStyle(.white)
        .buttonStyle(.plain)
        .padding(18)
    }

    private var icon: some View {
        RoundedRectangle(cornerRadius: 18, style: .continuous)
            .fill(.black)
            .strokeBorder(.white.opacity(0.14), lineWidth: 1)
            .overlay {
                Image("Goggles")
                    .resizable()
                    .scaledToFit()
                    .frame(width: 60)
                    .foregroundStyle(.white)
            }
            .frame(width: 78, height: 78)
            .accessibilityHidden(true)
    }
}
