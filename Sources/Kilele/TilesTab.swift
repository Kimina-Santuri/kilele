import SwiftUI

/// The Windows tab's button: an icon, as the strip beside the camera has no room for another word.
struct TilesTabButton: View {
    @ObservedObject var model: NotchModel
    @ObservedObject var tiler: Tiler
    var body: some View {
        let selected = model.tab == .windows
        Button { model.tab = .windows; tiler.reload() } label: {
            Image(systemName: tiler.on ? "rectangle.split.2x1.fill" : "rectangle.split.2x1").font(.system(size: 12, weight: .semibold))
                .padding(.horizontal, 9).padding(.vertical, 5)
                .background(Capsule().fill(.white.opacity(selected ? 0.18 : 0)))
                .foregroundStyle(tiler.on ? AnyShapeStyle(.orange) : AnyShapeStyle(.white.opacity(selected ? 1 : 0.55)))
        }
        .buttonStyle(.plain).help("Arrange windows (⌃⌥T: tiling on or off)").accessibilityLabel("Windows")
    }
}

/// Layouts on the left, the windows they apply to on the right.
struct TilesTab: View {
    @ObservedObject var tiler: Tiler

    var body: some View {
        if !tiler.trusted {
            VStack(alignment: .leading, spacing: 10) {
                Text("Arranging windows needs Accessibility: System Settings › Privacy & Security › Accessibility › Kilele.").font(.system(size: 12)).foregroundStyle(.white.opacity(0.7))
                Button("Ask macOS") { tiler.allowed() }
            }
        } else {
            HStack(alignment: .top, spacing: 18) {
                VStack(alignment: .leading, spacing: 9) {
                    HStack(spacing: 7) { ForEach(TileLayout.allCases, id: \.self) { tile($0) } }
                    HStack(spacing: 10) {
                        Toggle("Keep tiled", isOn: Binding(get: { tiler.on }, set: { _ in tiler.toggle() })).toggleStyle(.switch).controlSize(.mini).tint(.orange)
                            .help("New, closed and dragged windows fall into place by themselves (⌃⌥T)")
                        Toggle("Border", isOn: $tiler.border).toggleStyle(.checkbox).help("A line round the window in use, while tiling is on")
                        Spacer(minLength: 0)
                        Button("Put back") { tiler.putBack() }.disabled(!tiler.canPutBack).help("Every window back where it was before")
                    }
                    HStack(spacing: 8) {
                        Text("Gap").foregroundStyle(.white.opacity(0.6))
                        Slider(value: $tiler.gap, in: 0...30, step: 2).controlSize(.mini)
                        Text("\(Int(tiler.gap))").monospacedDigit().frame(width: 18, alignment: .trailing).foregroundStyle(.white.opacity(0.6))
                    }
                    Text("⌃⌥ arrows: focus · with ⇧: swap · ⌃⌥ − = : resize\n⌃⌥↩ main · ⌃⌥L next layout · ⌃⌥F float app").font(.system(size: 10)).foregroundStyle(.white.opacity(tiler.on ? 0.6 : 0.35)).lineLimit(2)
                }
                .font(.system(size: 11)).frame(width: 330)
                list
            }
        }
    }

    func tile(_ l: TileLayout) -> some View {
        let chosen = tiler.layout == l
        return Button { tiler.arrange(l) } label: {
            Canvas { ctx, size in
                for (i, r) in l.frames(l == .pair ? 2 : 4, in: CGRect(origin: .zero, size: size), gap: 3, ratio: 0.55).enumerated() {
                    ctx.fill(Path(roundedRect: r, cornerRadius: 2), with: .color(chosen && i == 0 ? .orange : .white.opacity(chosen ? 0.75 : 0.45)))
                }
            }
            .frame(width: 58, height: 38)
            .background(RoundedRectangle(cornerRadius: 7, style: .continuous).fill(.white.opacity(chosen ? 0.16 : 0.07)))
        }
        .buttonStyle(.plain).help(l.title + (l == .pair ? ": the two windows in front" : ": every window on this desktop")).accessibilityLabel(l.title)
    }

    var list: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 3) {
                if tiler.items.isEmpty { Text("No windows on this desktop.").font(.system(size: 12)).foregroundStyle(.white.opacity(0.5)) }
                ForEach(tiler.items) { w in
                    HStack(spacing: 8) {
                        Button { tiler.makeMain(w.id) } label: {
                            VStack(alignment: .leading, spacing: 0) {
                                Text(w.app).font(.system(size: 11, weight: .semibold)).lineLimit(1)
                                if !w.title.isEmpty && w.title != w.app { Text(w.title).font(.system(size: 10)).foregroundStyle(.white.opacity(0.5)).lineLimit(1) }
                            }.frame(maxWidth: .infinity, alignment: .leading).contentShape(Rectangle())
                        }.buttonStyle(.plain).disabled(w.floats).help("Make this the main window")
                        Button { tiler.setFloating(w.bundle, !w.floats) } label: {
                            Text(w.floats ? "Left alone" : "Tiled").font(.system(size: 10, weight: .medium)).padding(.horizontal, 7).padding(.vertical, 2)
                                .background(Capsule().fill(w.floats ? .white.opacity(0.08) : .orange.opacity(0.3)))
                        }.buttonStyle(.plain).help(w.floats ? "Include \(w.app) in layouts" : "Leave \(w.app) where it is")
                    }
                    .opacity(w.floats ? 0.6 : 1)
                    .padding(.horizontal, 8).padding(.vertical, 4)
                    .background(RoundedRectangle(cornerRadius: 7, style: .continuous).fill(.white.opacity(0.06)))
                }
            }
        }.frame(maxWidth: .infinity)
    }
}
