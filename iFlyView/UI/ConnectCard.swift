import SwiftUI

/// Leads through joining the goggles' Wi-Fi, shown on the home screen when goggles are nearby.
struct ConnectCard: View {
    @ObservedObject var helper: ConnectHelper

    var body: some View {
        HStack(spacing: 14) {
            icon.frame(width: 32)
            VStack(alignment: .leading, spacing: 2) {
                Text(title).font(.headline)
                if let text { Text(text).font(.footnote).foregroundStyle(.secondary) }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .accessibilityElement(children: .combine)
            if let action {
                Button(action.title, action: action.run)
                    .font(.subheadline.weight(.semibold))
                    .padding(.horizontal, 14)
                    .frame(minHeight: 36)
                    .background(.white.opacity(0.16), in: Capsule())
            }
            CardButton(symbol: "xmark", label: "Close", action: helper.dismiss)
        }
        .foregroundStyle(.white)
        .buttonStyle(.plain)
        .padding(14)
        .background(.ultraThinMaterial, in: RoundedRectangle(cornerRadius: 22, style: .continuous))
        .frame(maxWidth: 440)
        .padding(.horizontal, 16)
        .animation(.easeInOut(duration: 0.25), value: helper.step)
    }

    @ViewBuilder private var icon: some View {
        switch helper.step {
        case .searching, .connecting, .waitingForWifi, .joining: ProgressView().tint(.white)
        case .needsApproval: Image(systemName: "power").font(.title2).symbolEffect(.pulse)
        case .failed: Image(systemName: "exclamationmark.triangle").font(.title2)
        default: Image(systemName: "wifi").font(.title2)
        }
    }

    private var title: String {
        switch helper.step {
        case .idle, .found: return helper.name
        case .searching: return "Looking for Goggles"
        case .connecting: return "Connecting"
        case .needsApproval: return "Hold the Power Button"
        case .waitingForWifi: return "Waiting for the Goggles' Wi-Fi"
        case .joining: return "Joining Wi-Fi"
        case .manual(let name, _): return "Join \(name)"
        case .failed(let reason): return reason
        }
    }

    private var text: String? {
        switch helper.step {
        case .found: return "Nearby"
        case .needsApproval: return "Press it on the goggles for 2 seconds"
        case .manual(_, let password): return "Paste the password in iOS Settings > Wi-Fi: \(password)"
        default: return nil
        }
    }

    private var action: (title: String, run: () -> Void)? {
        switch helper.step {
        case .found: return ("Connect", helper.connect)
        case .failed: return ("Try Again", helper.connect)
        case .manual(_, let password): return ("Copy", { UIPasteboard.general.string = password })
        default: return nil
        }
    }
}
