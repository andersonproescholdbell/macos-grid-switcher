import AppKit
import SwiftUI

private let cardWidth: CGFloat = 168
private let thumbHeight: CGFloat = 105

struct EditorView: View {
    @ObservedObject var c: Controller
    @ObservedObject var thumbs: Thumbnails

    /// The grid sets the window width; the tray scrolls within it.
    private var width: CGFloat { CGFloat(max(c.layout.cols, 3)) * (cardWidth + 12) - 12 }

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            HStack(spacing: 16) {
                Text("Space Grid").font(.title3.bold())
                Spacer()
                Stepper("Rows: \(c.layout.rows)", value: size(\.rows), in: 1...5)
                Stepper("Columns: \(c.layout.cols)", value: size(\.cols), in: 1...5)
                settings
            }
            .frame(width: width)
            Text("Click a Space to go there. Drag Spaces into cells; empty cells are walls.")
                .foregroundStyle(.secondary)
            if let status { banner(status) }

            VStack(spacing: 12) {
                ForEach(0..<c.layout.rows, id: \.self) { r in
                    HStack(spacing: 12) {
                        ForEach(0..<c.layout.cols, id: \.self) { col in cell(r * c.layout.cols + col) }
                    }
                }
            }
            .frame(width: width)

            Divider()
            Text("Not in grid").font(.headline)
            ScrollView(.horizontal) {
                HStack(spacing: 12) {
                    let unplaced = c.spaces.filter { c.layout.index(of: $0.uuid) == nil }
                    if unplaced.isEmpty {
                        Text("Every Space is placed. Drag one here to take it out of the grid.")
                            .foregroundStyle(.secondary)
                            .frame(height: thumbHeight + 40)
                    }
                    ForEach(unplaced) { space in card(space).draggable(space.uuid) }
                }
                .padding(.vertical, 4)
            }
            .frame(width: width, height: thumbHeight + 48)
            .dropDestination(for: String.self) { uuids, _ in
                uuids.forEach { c.layout.remove($0) }
                return true
            }
        }
        .padding(20)
        .fixedSize()
    }

    private var settings: some View {
        Menu {
            Toggle("Enabled", isOn: $c.enabled)
            Toggle("Invert Up/Down", isOn: $c.invertVertical)
            Toggle("Open at Login", isOn: Binding(get: { c.openAtLogin }, set: { c.openAtLogin = $0 }))
            Divider()
            Button("Quit Space Grid") { NSApp.terminate(nil) }
        } label: {
            Image(systemName: "gearshape")
        }
        .menuStyle(.borderlessButton)
        .menuIndicator(.hidden)
        .fixedSize()
        .help("Settings")
    }

    private var status: String? {
        switch c.mode {
        case .active: nil
        case .externalDisplay: "Paused while an external display is connected. Swipes work as usual."
        case .needsAccessibility: "Space Grid needs Accessibility permission to read your swipes."
        case .disabled: "Space Grid is off. Turn it on in Settings."
        }
    }

    private func banner(_ text: String) -> some View {
        HStack {
            Image(systemName: "exclamationmark.circle")
            Text(text)
            Spacer()
            if c.mode == .needsAccessibility {
                Button("Open Settings") {
                    NSWorkspace.shared.open(URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_Accessibility")!)
                }
            }
        }
        .padding(10)
        .frame(width: width)
        .background(.yellow.opacity(0.15), in: RoundedRectangle(cornerRadius: 8))
    }

    private func size(_ key: WritableKeyPath<Layout, Int>) -> Binding<Int> {
        Binding(get: { c.layout[keyPath: key] }, set: { value in
            var l = c.layout
            l[keyPath: key] = value
            c.layout.resize(rows: l.rows, cols: l.cols)
        })
    }

    @ViewBuilder
    private func cell(_ i: Int) -> some View {
        let cell = c.layout.cells[i]
        let space = cell.flatMap { cell in c.spaces.first { $0.uuid == cell.uuid } }
        Group {
            if let space {
                card(space).draggable(space.uuid)
            } else if let cell {
                placeholder(dashed: false) {
                    VStack(spacing: 6) {
                        Text(cell.label).font(.headline)
                        Text("Closed: acts as a wall").font(.caption).foregroundStyle(.secondary)
                        Button("Clear") { c.layout.cells[i] = nil }
                    }
                }
            } else {
                placeholder(dashed: true) { Text("Empty").foregroundStyle(.tertiary) }
            }
        }
        .dropDestination(for: String.self) { uuids, _ in
            guard let uuid = uuids.first, let s = c.spaces.first(where: { $0.uuid == uuid }) else { return false }
            c.layout.place(Cell(uuid: s.uuid, label: s.label), at: i)
            return true
        }
    }

    private func card(_ space: Space) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            Group {
                if let image = thumbs.images[space.uuid] {
                    Image(nsImage: image).resizable().aspectRatio(contentMode: .fill)
                } else {
                    Image(systemName: space.fullscreen ? "macwindow" : "menubar.dock.rectangle")
                        .font(.largeTitle)
                        .foregroundStyle(.secondary)
                        .frame(maxWidth: .infinity, maxHeight: .infinity)
                        .background(.quaternary)
                }
            }
            .frame(width: cardWidth, height: thumbHeight)
            .clipShape(RoundedRectangle(cornerRadius: 8))
            .overlay(RoundedRectangle(cornerRadius: 8).strokeBorder(Color.accentColor, lineWidth: space.uuid == c.currentUUID ? 3 : 0))
            Text(space.label).font(.headline).lineLimit(1)
            Text(space.detail.isEmpty ? " " : space.detail).font(.caption).foregroundStyle(.secondary).lineLimit(1)
        }
        .frame(width: cardWidth)
        .contentShape(Rectangle())
        .onTapGesture { c.jump(to: space) }
        .accessibilityElement(children: .combine)
        .accessibilityAddTraits(.isButton)
        .accessibilityAction { c.jump(to: space) }
    }

    private func placeholder(dashed: Bool, @ViewBuilder content: () -> some View) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            RoundedRectangle(cornerRadius: 8)
                .strokeBorder(.secondary.opacity(0.5), style: StrokeStyle(lineWidth: 1.5, dash: dashed ? [6, 4] : []))
                .overlay(content())
                .frame(width: cardWidth, height: thumbHeight)
            Text(" ").font(.headline)
            Text(" ").font(.caption)
        }
        .frame(width: cardWidth)
        .contentShape(Rectangle())
    }
}
