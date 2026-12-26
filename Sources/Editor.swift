import AppKit
import SwiftUI

private let gap: CGFloat = 12
/// Thickness of the slots around the grid that add a row or column.
private let slotWidth: CGFloat = 24
private let iconSize: CGFloat = 32

private enum Drag {
    case space(Space)
    case app(App, from: Space)
}

private struct Spot: Equatable { var row, col: Int }

struct EditorView: View {
    @ObservedObject var c: Controller
    @ObservedObject var thumbs: Thumbnails

    /// What's being dragged. Drags only start in this view; a cancelled one leaves this set, which is harmless.
    @State private var drag: Drag?
    @State private var hover: Spot?      // grid cell or edge slot under the drag
    @State private var hoverTray: String? // tray card under the drag

    /// Smaller cards for tall grids, so the editor fits a laptop screen.
    private var cardWidth: CGFloat { c.layout.rows > 3 ? 120 : 168 }
    private var thumbHeight: CGFloat { cardWidth * 0.625 }
    /// The grid sets the window width; the tray scrolls within it.
    private var width: CGFloat { max(CGFloat(c.layout.cols) * (cardWidth + gap) + 2 * slotWidth + gap, 540) }

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            HStack(spacing: 16) {
                Text("Space Grid").font(.title3.bold())
                Spacer()
                settings
            }
            .frame(width: width)
            Text("Click a Space to go there. Drag it into the grid, or past an edge to make the grid bigger. "
                + "Drag an app icon to another desktop to move just that app.")
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
                .frame(width: width, alignment: .leading)
            if let status { banner(status) }
            if let error = c.moveError { banner(error) }

            VStack(spacing: gap) {
                ForEach(-1...c.layout.rows, id: \.self) { r in
                    HStack(spacing: gap) {
                        ForEach(-1...c.layout.cols, id: \.self) { col in
                            if (0..<c.layout.rows).contains(r) && (0..<c.layout.cols).contains(col) {
                                cell(r, col)
                            } else {
                                slot(r, col)
                            }
                        }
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
                            .frame(height: thumbHeight + 26 + iconSize)
                    }
                    ForEach(unplaced) { space in
                        card(space, targeted: hoverTray == space.uuid && canDropApp(on: space),
                             refused: hoverTray == space.uuid && refusesApp(space))
                            .dropDestination(for: String.self) { _, _ in
                                if case .space(let s) = drag { c.layout.remove(s.uuid); return true }
                                return dropApp(on: space)
                            } isTargeted: { on in
                                if on { hoverTray = space.uuid } else if hoverTray == space.uuid { hoverTray = nil }
                            }
                    }
                }
                .padding(.vertical, 4)
            }
            .frame(width: width, height: thumbHeight + 34 + iconSize)
            .dropDestination(for: String.self) { _, _ in
                guard case .space(let s) = drag else { return false }
                c.layout.remove(s.uuid)
                return true
            }
        }
        .padding(20)
        .fixedSize()
        .overlay {
            if let app = c.moving {
                HStack(spacing: 10) {
                    ProgressView().controlSize(.small)
                    Text("Moving \(app)...").font(.headline)
                }
                .padding(.horizontal, 18)
                .padding(.vertical, 12)
                .background(.regularMaterial, in: Capsule())
                .shadow(radius: 8)
            }
        }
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
            Text(text).fixedSize(horizontal: false, vertical: true)
            Spacer()
            if text == c.moveError {
                Button("Dismiss") { c.moveError = nil }
            } else if c.mode == .needsAccessibility {
                Button("Open Settings") {
                    NSWorkspace.shared.open(URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_Accessibility")!)
                }
            }
        }
        .padding(10)
        .frame(width: width)
        .background(.yellow.opacity(0.15), in: RoundedRectangle(cornerRadius: 8))
    }

    private var draggingSpace: Space? {
        if case .space(let s) = drag { s } else { nil }
    }

    private func canDropApp(on space: Space) -> Bool {
        if case .app(_, let from) = drag { !space.fullscreen && space.uuid != from.uuid } else { false }
    }

    /// `space` is nil for a cell or slot with no open Space. A refused drop says why.
    private func dropApp(on space: Space?) -> Bool {
        guard case .app(let app, let from) = drag, space?.uuid != from.uuid else { return false }
        guard let space, canDropApp(on: space) else {
            let place = space.map { "\($0.label) is a fullscreen app" } ?? "there's no desktop there"
            c.moveError = "Can't move \(app.name): \(place). Drop it on a desktop. To add one, open Mission Control and click +."
            return false
        }
        c.move(app, from: from, to: space)
        return true
    }

    /// An app is being dragged over something that can't take it.
    private func refusesApp(_ space: Space?) -> Bool {
        if case .app(_, let from) = drag { space?.uuid != from.uuid && !(space.map(canDropApp) ?? false) } else { false }
    }

    private func dropSpace(_ r: Int, _ col: Int) -> Bool {
        guard let s = draggingSpace, c.layout.canPlace(row: r, col: col) else { return false }
        c.layout.place(Cell(uuid: s.uuid, label: s.label), row: r, col: col)
        return true
    }

    private func target(_ spot: Spot) -> (Bool) -> Void {
        { on in if on { hover = spot } else if hover == spot { hover = nil } }
    }

    /// A slot past the edge of the grid. Dropping a Space here adds the row or column, which lights up while you hover.
    private func slot(_ r: Int, _ col: Int) -> some View {
        let spot = Spot(row: r, col: col)
        let newRow = r < 0 || r == c.layout.rows, newCol = col < 0 || col == c.layout.cols
        let usable = c.layout.cells.contains { $0 != nil } && c.layout.canPlace(row: r, col: col)
        let hovered = draggingSpace == nil ? nil : hover.flatMap { c.layout.canPlace(row: $0.row, col: $0.col) ? $0 : nil }
        let added = hovered.map { (newRow && $0.row == r) || (newCol && $0.col == col) } ?? false
        let refused = hover == spot && refusesApp(nil)
        let color: Color = refused ? .red : added ? .accentColor : .secondary.opacity(0.25)
        return RoundedRectangle(cornerRadius: 6)
            .fill(Color.accentColor.opacity(hovered == spot ? 0.45 : added ? 0.12 : 0))
            .overlay(RoundedRectangle(cornerRadius: 6).strokeBorder(color, style: StrokeStyle(lineWidth: 1.5, dash: [5, 4])))
            .overlay(Image(systemName: refused ? "nosign" : "plus").font(.caption).foregroundStyle(hovered == spot ? Color.primary : color))
            .frame(width: newCol ? slotWidth : cardWidth, height: newRow ? slotWidth : nil)
            .contentShape(Rectangle())
            .opacity(usable ? 1 : 0)
            .dropDestination(for: String.self) { _, _ in usable && (draggingSpace != nil ? dropSpace(r, col) : dropApp(on: nil)) } isTargeted: { target(spot)($0 && usable) }
            .accessibilityHidden(true)
    }

    @ViewBuilder
    private func cell(_ r: Int, _ col: Int) -> some View {
        let spot = Spot(row: r, col: col)
        let cell = c.layout.cells[r * c.layout.cols + col]
        let space = cell.flatMap { cell in c.spaces.first { $0.uuid == cell.uuid } }
        let targeted = hover == spot && (draggingSpace != nil || space.map(canDropApp) ?? false)
        let refused = hover == spot && refusesApp(space)
        Group {
            if let space {
                card(space, targeted: targeted, refused: refused)
            } else if let cell {
                placeholder(dashed: false, targeted: targeted, refused: refused) {
                    VStack(spacing: 6) {
                        Text(cell.label).font(.headline).lineLimit(1)
                        Text("Closed: acts as a wall").font(.caption).foregroundStyle(.secondary)
                        Button("Clear") { c.layout.remove(cell.uuid) }
                    }
                }
            } else {
                placeholder(dashed: true, targeted: targeted, refused: refused) {
                    Text(c.layout.cells.count == 1 ? "Drag a Space here" : "Empty").foregroundStyle(.tertiary)
                }
            }
        }
        .dropDestination(for: String.self) { _, _ in
            draggingSpace != nil ? dropSpace(r, col) : dropApp(on: space)
        } isTargeted: { target(spot)($0) }
    }

    private func card(_ space: Space, targeted: Bool, refused: Bool) -> some View {
        VStack(alignment: .leading, spacing: 4) {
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
                .overlay(Color.accentColor.opacity(targeted ? 0.35 : 0))
                .overlay { if refused { noEntry("Fullscreen app") } }
                .clipShape(RoundedRectangle(cornerRadius: 8))
                .overlay(RoundedRectangle(cornerRadius: 8).strokeBorder(Color.accentColor, lineWidth: targeted || space.uuid == c.currentUUID ? 3 : 0))
                Text(space.label).font(.headline).lineLimit(1)
            }
            .frame(width: cardWidth, alignment: .leading)
            .contentShape(Rectangle())
            .onTapGesture { c.jump(to: space) }
            .onDrag {
                drag = .space(space)
                return NSItemProvider(object: space.label as NSString)
            }
            .accessibilityElement(children: .combine)
            .accessibilityAddTraits(.isButton)
            .accessibilityAction { c.jump(to: space) }
            Group {
                if space.fullscreen {
                    Text(space.detail).font(.caption).foregroundStyle(.secondary).lineLimit(1)
                } else {
                    apps(space)
                }
            }
            .frame(width: cardWidth, height: iconSize, alignment: .topLeading)
        }
        .frame(width: cardWidth)
    }

    private func noEntry(_ why: String) -> some View {
        VStack(spacing: 4) {
            Image(systemName: "nosign").font(.title2)
            Text(why).font(.caption.bold())
        }
        .foregroundStyle(.white)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(Color.red.opacity(0.65))
    }

    /// One icon per app on a desktop. Drag it to another desktop, or use its menu, to move just that app.
    private func apps(_ space: Space) -> some View {
        let side = min(iconSize, cardWidth / CGFloat(max(space.apps.count, 1)) - 4)
        return HStack(spacing: 4) {
            ForEach(space.apps, id: \.self) { app in
                let icon = NSRunningApplication(processIdentifier: app.pid)?.icon ?? NSWorkspace.shared.icon(for: .application)
                Image(nsImage: icon).resizable().frame(width: side, height: side)
                    .help("\(app.name): drag to another desktop to move only this app")
                    .onDrag {
                        drag = .app(app, from: space)
                        return NSItemProvider(object: app.name as NSString)
                    }
                    .contextMenu {
                        ForEach(c.spaces.filter { !$0.fullscreen && $0.uuid != space.uuid }) { other in
                            Button("Move to \(other.label)") { c.move(app, from: space, to: other) }
                        }
                    }
                    .accessibilityLabel(app.name)
            }
        }
    }

    private func placeholder(dashed: Bool, targeted: Bool, refused: Bool, @ViewBuilder content: () -> some View) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            RoundedRectangle(cornerRadius: 8)
                .fill(Color.accentColor.opacity(targeted ? 0.35 : 0))
                .strokeBorder(targeted ? Color.accentColor : .secondary.opacity(0.5), style: StrokeStyle(lineWidth: 1.5, dash: dashed ? [6, 4] : []))
                .overlay(content())
                .overlay { if refused { noEntry("No desktop here") } }
                .clipShape(RoundedRectangle(cornerRadius: 8))
                .frame(width: cardWidth, height: thumbHeight)
            Text(" ").font(.headline)
            Color.clear.frame(height: iconSize)
        }
        .frame(width: cardWidth)
        .contentShape(Rectangle())
    }
}
