import SwiftUI

/// The app's icon, version, developer and source, shown inside the settings card.
struct AboutView: View {
    let back: () -> Void
    let close: () -> Void

    private static let repository = URL(string: "https://github.com/tfourj/iFlyView")!

    @State private var logsRow = CGRect.zero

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
                Text(AppVersion.name).font(.title3.weight(.semibold))
                Text(AppVersion.display)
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

                divider
                Link(destination: Self.repository) { row("GitHub", symbol: "arrow.up.right") }
                divider
                Button { shareLogs() } label: { row("Save Logs", symbol: "square.and.arrow.up") }
                    .onGeometryChange(for: CGRect.self) { $0.frame(in: .global) } action: { logsRow = $0 }
            }
            .padding(.horizontal, 14)
            .background(.white.opacity(0.08), in: RoundedRectangle(cornerRadius: 16, style: .continuous))
        }
        .foregroundStyle(.white)
        .buttonStyle(.plain)
        .padding(18)
    }

    private var divider: some View {
        Rectangle().fill(.white.opacity(0.1)).frame(height: 1)
    }

    private func row(_ title: String, symbol: String) -> some View {
        HStack {
            Text(title)
            Spacer()
            Image(systemName: symbol)
                .font(.footnote.weight(.semibold))
                .foregroundStyle(.secondary)
        }
        .padding(.vertical, 13)
        .contentShape(Rectangle())
    }

    private func shareLogs() {
        let scenes = UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }
        guard let root = scenes.first?.keyWindow?.rootViewController, root.presentedViewController == nil,
              let file = try? AppLog.export() else { return }
        let sheet = UIActivityViewController(activityItems: [file], applicationActivities: nil)
        sheet.popoverPresentationController?.sourceView = root.view     // needed on iPad
        sheet.popoverPresentationController?.sourceRect = logsRow
        root.present(sheet, animated: true)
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
