import SwiftUI

/// Opens Settings and reports where it is, so that the card can grow out of it.
struct SettingsButton: View {
    @Binding var frame: CGRect
    let isOpen: Bool
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            Image(systemName: "gearshape")
                .font(.system(size: 19, weight: .medium))
                .foregroundStyle(.white)
                .frame(width: 48, height: 48)
                .contentShape(Rectangle())
        }
        .opacity(isOpen ? 0 : 1)
        .onGeometryChange(for: CGRect.self) { $0.frame(in: .global) } action: { frame = $0 }
        .accessibilityLabel("Settings")
    }
}

private enum SettingsPage { case main, advanced, about }

/// The settings card. It grows from the button's frame and shrinks back into it.
struct SettingsOverlay: View {
    /// The button, in global coordinates.
    let source: CGRect
    /// Set while goggles can be searched for on Wi-Fi.
    let findGoggles: (() -> Void)?
    let onClosed: () -> Void

    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var isExpanded = false
    @State private var contentHeight: CGFloat = 0
    @State private var heights: [SettingsPage: CGFloat] = [:]
    @State private var page = SettingsPage.main

    private static let margin: CGFloat = 12
    private static let maxWidth: CGFloat = 380

    var body: some View {
        GeometryReader { proxy in
            let origin = proxy.frame(in: .global).origin
            let start = source.offsetBy(dx: -origin.x, dy: -origin.y)
            let end = cardFrame(from: start, in: proxy.size)
            let isLarge = isExpanded || reduceMotion
            let frame = isLarge ? end : start

            Color.black.opacity(isExpanded ? 0.4 : 0)
                .ignoresSafeArea()
                .contentShape(Rectangle())
                .onTapGesture(perform: close)
                .accessibilityHidden(true)

            card(size: end.size, isLarge: isLarge)
                .frame(width: frame.width, height: frame.height)
                .background(.ultraThinMaterial)
                .clipShape(RoundedRectangle(cornerRadius: isLarge ? 28 : start.height / 2, style: .continuous))
                .overlay {
                    RoundedRectangle(cornerRadius: isLarge ? 28 : start.height / 2, style: .continuous)
                        .strokeBorder(.white.opacity(0.12), lineWidth: 1)
                }
                .opacity(isExpanded || !reduceMotion ? 1 : 0)
                .position(x: frame.midX, y: frame.midY)
                .accessibilityAddTraits(.isModal)
                .accessibilityAction(.escape, close)
        }
        .onChange(of: contentHeight) { old, _ in
            guard old == 0 else { return }      // its size is known: open
            withAnimation(animation) { isExpanded = true }
        }
    }

    private var animation: Animation {
        reduceMotion ? .easeInOut(duration: 0.2) : .spring(duration: 0.42, bounce: 0.16)
    }

    private func close() {
        guard isExpanded else { return }
        withAnimation(animation, completionCriteria: .logicallyComplete) {
            isExpanded = false
        } completion: {
            onClosed()
        }
    }

    private func show(_ new: SettingsPage) {
        withAnimation(animation) {
            page = new
            // A page that is still on its way out comes back without reporting its height again.
            if let height = heights[new] { contentHeight = height }
        }
    }

    /// Follows the page that is shown. Another one can still be on its way out.
    private func resize(to height: CGFloat, for sender: SettingsPage) {
        heights[sender] = height
        guard sender == page else { return }
        if isExpanded {
            withAnimation(animation) { contentHeight = height }
        } else {
            contentHeight = height
        }
    }

    private func pageTransition(from edge: Edge) -> AnyTransition {
        reduceMotion ? .opacity : .move(edge: edge).combined(with: .opacity)
    }

    /// Next to the button: the nearer the button is to an edge, the more the card lines up with that edge.
    private func cardFrame(from button: CGRect, in space: CGSize) -> CGRect {
        let width = max(0, min(Self.maxWidth, space.width - 2 * Self.margin))
        let height = max(0, min(contentHeight, space.height - 2 * Self.margin))
        func place(_ center: CGFloat, _ length: CGFloat, _ total: CGFloat) -> CGFloat {
            let ideal = center - length * (total > 0 ? center / total : 0.5)
            return min(max(ideal, Self.margin), max(Self.margin, total - length - Self.margin))
        }
        return CGRect(x: place(button.midX, width, space.width), y: place(button.midY, height, space.height),
                      width: width, height: height)
    }

    /// Laid out at its final size, so nothing reflows while the card grows.
    private func card(size: CGSize, isLarge: Bool) -> some View {
        ZStack {
            ScrollView {
                ZStack(alignment: .top) {
                    switch page {
                    case .main:
                        SettingsContent(show: show, findGoggles: findGoggles, close: close)
                            .onGeometryChange(for: CGFloat.self) { $0.size.height } action: { resize(to: $0, for: .main) }
                            .transition(pageTransition(from: .leading))
                    case .advanced:
                        AdvancedView(back: { show(.main) }, close: close)
                            .onGeometryChange(for: CGFloat.self) { $0.size.height } action: { resize(to: $0, for: .advanced) }
                            .transition(pageTransition(from: .trailing))
                    case .about:
                        AboutView(back: { show(.main) }, close: close)
                            .onGeometryChange(for: CGFloat.self) { $0.size.height } action: { resize(to: $0, for: .about) }
                            .transition(pageTransition(from: .trailing))
                    }
                }
            }
            .scrollBounceBehavior(.basedOnSize)
            .frame(width: size.width, height: size.height)
            .scaleEffect(isLarge ? 1 : 0.6)
            .opacity(isExpanded ? 1 : 0)
            .animation(isExpanded ? .easeOut(duration: 0.2).delay(0.1) : .easeOut(duration: 0.12), value: isExpanded)

            Image(systemName: "gearshape")
                .font(.system(size: 19, weight: .medium))
                .foregroundStyle(.white)
                .opacity(isLarge ? 0 : 1)
                .animation(isExpanded ? .easeOut(duration: 0.08) : .easeIn(duration: 0.15).delay(0.12), value: isExpanded)
                .accessibilityHidden(true)
        }
    }
}

/// A small round button in the card's top row.
struct CardButton: View {
    let symbol: String
    let label: String
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            Image(systemName: symbol)
                .font(.system(size: 13, weight: .bold))
                .foregroundStyle(.secondary)
                .frame(width: 32, height: 32)
                .background(.white.opacity(0.1), in: Circle())
                .frame(width: 44, height: 44)
                .contentShape(Rectangle())
        }
        .padding(-6)
        .accessibilityLabel(label)
    }
}

private struct SettingsContent: View {
    let show: (SettingsPage) -> Void
    let findGoggles: (() -> Void)?
    let close: () -> Void
    @AppStorage(ScreenOrientation.key) private var orientation = ScreenOrientation.landscape
    @AppStorage("fillScreen") private var fillScreen = false
    @AppStorage(LinkSource.key) private var source = LinkSource.usb

    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            HStack {
                Text("Settings").font(.title3.weight(.semibold))
                Spacer()
                HStack(spacing: 12) {
                    if let findGoggles {
                        CardButton(symbol: "wifi", label: "Find Goggles") {
                            findGoggles()
                            close()
                        }
                    }
                    CardButton(symbol: "info", label: "About", action: { show(.about) })
                    CardButton(symbol: "xmark", label: "Close", action: close)
                }
            }

            VStack(alignment: .leading, spacing: 8) {
                Text("Orientation")
                    .font(.subheadline)
                    .foregroundStyle(.secondary)
                OrientationPicker(selection: $orientation)
            }

            VStack(alignment: .leading, spacing: 8) {
                HStack {
                    Text("Connection")
                    Spacer()
                    if source == .wifi { Text("Experimental") }
                }
                .font(.subheadline)
                .foregroundStyle(.secondary)
                Picker("Connection", selection: $source) {
                    ForEach(LinkSource.allCases) { Text($0.title).tag($0) }
                }
                .pickerStyle(.segmented)
            }

            VStack(spacing: 0) {
                Toggle("Fill Screen", isOn: $fillScreen)
                    .tint(.green)
                    .padding(.vertical, 11)
                Rectangle().fill(.white.opacity(0.1)).frame(height: 1)
                Button { show(.advanced) } label: {
                    HStack {
                        Text("Advanced")
                        Spacer()
                        Image(systemName: "chevron.right")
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
}

private struct OrientationPicker: View {
    @Binding var selection: ScreenOrientation
    @Namespace private var highlight

    var body: some View {
        HStack(spacing: 4) {
            ForEach(ScreenOrientation.allCases) { option in
                let isSelected = option == selection
                Button {
                    withAnimation(.spring(duration: 0.3, bounce: 0.15)) { selection = option }
                } label: {
                    VStack(spacing: 6) {
                        Image(systemName: option.symbol)
                            .font(.system(size: 20))
                            .frame(height: 26)
                        Text(option.title).font(.footnote.weight(.medium))
                    }
                    .foregroundStyle(isSelected ? Color.black : Color.white)
                    .frame(maxWidth: .infinity)
                    .padding(.vertical, 10)
                    .background {
                        if isSelected {
                            RoundedRectangle(cornerRadius: 13, style: .continuous)
                                .fill(.white)
                                .matchedGeometryEffect(id: "selection", in: highlight)
                        }
                    }
                    .contentShape(Rectangle())
                }
                .accessibilityAddTraits(isSelected ? .isSelected : [])
            }
        }
        .padding(4)
        .background(.white.opacity(0.08), in: RoundedRectangle(cornerRadius: 17, style: .continuous))
        .sensoryFeedback(.selection, trigger: selection)
    }
}
