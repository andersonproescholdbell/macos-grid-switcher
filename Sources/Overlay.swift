import AppKit
import SwiftUI

final class OverlayModel: ObservableObject {
    @Published var layout = Layout()
    @Published var live: Set<String> = []
    @Published var current: Int?
    @Published var blocked: Direction?
    @Published var shake: CGFloat = 0
    @Published var note: String?
    @Published var cue: Double = 0 // 1 right after a blocked swipe, fades to 0
}

/// Minimap shown briefly after each swipe, on top of every Space including fullscreen apps.
final class Overlay {
    private let model = OverlayModel()
    private var panel: NSPanel? // made fresh for each showing: a long-lived one can end up stuck on a single Space
    private let hosting: NSHostingView<MinimapView>
    private var generation = 0

    init() {
        hosting = NSHostingView(rootView: MinimapView(model: model))
    }

    private func makePanel() -> NSPanel {
        let panel = NSPanel(contentRect: .zero, styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: true)
        panel.level = .screenSaver
        panel.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .stationary, .ignoresCycle]
        panel.isOpaque = false
        panel.backgroundColor = .clear
        panel.hasShadow = false
        panel.ignoresMouseEvents = true
        panel.canHide = false // the app hides itself when you jump from the editor
        panel.isReleasedWhenClosed = false
        panel.contentView = hosting
        return panel
    }

    /// Our own swipe changes Space right after `show`; order the panel front again once the new Space is active.
    func refront() {
        if let panel, panel.isVisible { panel.orderFrontRegardless() }
    }

    func show(layout: Layout, live: Set<String>, current: Int?, blocked: Direction?, note: String? = nil) {
        model.note = note
        model.layout = layout
        model.live = live
        model.current = current
        model.blocked = blocked
        if blocked != nil {
            model.cue = 1
            withAnimation(.linear(duration: 0.3)) { model.shake += 1 }
            withAnimation(.easeOut(duration: 1.0).delay(0.1)) { model.cue = 0 }
        } else {
            model.cue = 0
        }

        let panel = self.panel ?? makePanel()
        self.panel = panel
        let size = hosting.fittingSize
        // The menu bar display is screens[0]; NSScreen.main follows keyboard focus, which is unreliable in fullscreen Spaces.
        if let area = NSScreen.screens.first?.visibleFrame { // upper right, below the menu bar; the view has its own 10pt margin
            panel.setFrame(NSRect(x: area.maxX - size.width, y: area.maxY - size.height, width: size.width, height: size.height), display: true)
        }
        panel.alphaValue = 1
        panel.orderFrontRegardless()
        NSLog("SpaceGrid overlay: frame=%@ blocked=%@", NSStringFromRect(panel.frame), "\(String(describing: blocked))")

        generation += 1
        let gen = generation
        DispatchQueue.main.asyncAfter(deadline: .now() + (blocked == nil ? 0.9 : 1.3)) { [self] in
            guard gen == generation else { return }
            NSAnimationContext.runAnimationGroup({ $0.duration = 0.25; panel.animator().alphaValue = 0 }) { [self] in
                guard gen == generation else { return }
                panel.orderOut(nil)
                panel.contentView = nil
                self.panel = nil
            }
        }
    }
}

struct MinimapView: View {
    @ObservedObject var model: OverlayModel

    var body: some View {
        let g = model.layout
        VStack(spacing: 6) {
            if let note = model.note {
                Text(note).font(.caption).foregroundStyle(.secondary)
            }
            ForEach(0..<g.rows, id: \.self) { r in
                HStack(spacing: 6) {
                    ForEach(0..<g.cols, id: \.self) { c in
                        let i = r * g.cols + c
                        let filled = g.cells[i].map { model.live.contains($0.uuid) } ?? false
                        let hit = model.blocked.flatMap { d in model.current.map { ($0 / g.cols + d.delta.dr, $0 % g.cols + d.delta.dc) } }
                        let isBlockedCell = hit.map { $0.0 == r && $0.1 == c } ?? false
                        RoundedRectangle(cornerRadius: 4)
                            .fill(i == model.current ? Color.accentColor : Color.white.opacity(filled ? 0.35 : 0))
                            .overlay(RoundedRectangle(cornerRadius: 4).fill(Color.red.opacity(isBlockedCell ? 0.7 * model.cue : 0)))
                            .overlay(RoundedRectangle(cornerRadius: 4).strokeBorder(Color.white.opacity(filled ? 0 : 0.18), lineWidth: 1))
                            .frame(width: 32, height: 20)
                    }
                }
            }
        }
        .padding(14)
        .background(.ultraThinMaterial, in: RoundedRectangle(cornerRadius: 14))
        .overlay(EdgeCue(direction: model.blocked).opacity(model.cue))
        .modifier(Nudge(direction: model.blocked, animatableData: model.shake))
        .padding(10) // room for the nudge
        .environment(\.colorScheme, .dark)
    }
}

/// Red bar on the side (or corner) of the minimap that the blocked swipe pointed at.
struct EdgeCue: View {
    var direction: Direction?

    var body: some View {
        GeometryReader { geo in
            if let d = direction {
                let (dx, dy) = (CGFloat(d.delta.dc), CGFloat(d.delta.dr))
                let horizontalOnly = dy == 0, verticalOnly = dx == 0
                Capsule()
                    .fill(Color.red)
                    .frame(width: verticalOnly ? geo.size.width * 0.5 : 4, height: horizontalOnly ? geo.size.height * 0.5 : 4)
                    .position(x: geo.size.width / 2 + dx * geo.size.width / 2, y: geo.size.height / 2 + dy * geo.size.height / 2)
            }
        }
    }
}

/// Bumps the minimap toward a blocked direction and back.
struct Nudge: GeometryEffect {
    var direction: Direction?
    var animatableData: CGFloat

    func effectValue(size: CGSize) -> ProjectionTransform {
        guard let d = direction else { return ProjectionTransform() }
        let amount = 10 * sin(animatableData * .pi * 2)
        return ProjectionTransform(CGAffineTransform(translationX: CGFloat(d.delta.dc) * amount, y: CGFloat(d.delta.dr) * amount))
    }
}
