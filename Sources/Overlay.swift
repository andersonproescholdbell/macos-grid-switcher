import AppKit
import SwiftUI

final class OverlayModel: ObservableObject {
    @Published var layout = Layout()
    @Published var live: Set<String> = []
    @Published var current: Int?
    @Published var blocked: Direction?
    @Published var shake: CGFloat = 0
}

/// Minimap shown briefly after each swipe, on top of every Space including fullscreen apps.
final class Overlay {
    private let model = OverlayModel()
    private let panel: NSPanel
    private let hosting: NSHostingView<MinimapView>
    private var generation = 0

    init() {
        hosting = NSHostingView(rootView: MinimapView(model: model))
        panel = NSPanel(contentRect: .zero, styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: true)
        panel.level = .screenSaver
        panel.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .stationary, .ignoresCycle]
        panel.isOpaque = false
        panel.backgroundColor = .clear
        panel.hasShadow = false
        panel.ignoresMouseEvents = true
        panel.canHide = false // the app hides itself when you jump from the editor
        panel.contentView = hosting
    }

    func show(layout: Layout, live: Set<String>, current: Int?, blocked: Direction?) {
        model.layout = layout
        model.live = live
        model.current = current
        model.blocked = blocked
        if blocked != nil { withAnimation(.linear(duration: 0.3)) { model.shake += 1 } }

        let size = hosting.fittingSize
        if let area = NSScreen.main?.visibleFrame { // upper right, below the menu bar; the view has its own 10pt margin
            panel.setFrame(NSRect(x: area.maxX - size.width, y: area.maxY - size.height, width: size.width, height: size.height), display: true)
        }
        panel.alphaValue = 1
        panel.orderFrontRegardless()

        generation += 1
        let gen = generation
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.9) { [self] in
            guard gen == generation else { return }
            NSAnimationContext.runAnimationGroup({ $0.duration = 0.25; panel.animator().alphaValue = 0 }) { [self] in
                if gen == generation { panel.orderOut(nil) }
            }
        }
    }
}

struct MinimapView: View {
    @ObservedObject var model: OverlayModel

    var body: some View {
        let g = model.layout
        VStack(spacing: 6) {
            ForEach(0..<g.rows, id: \.self) { r in
                HStack(spacing: 6) {
                    ForEach(0..<g.cols, id: \.self) { c in
                        let i = r * g.cols + c
                        let filled = g.cells[i].map { model.live.contains($0.uuid) } ?? false
                        RoundedRectangle(cornerRadius: 4)
                            .fill(i == model.current ? Color.accentColor : Color.white.opacity(filled ? 0.35 : 0))
                            .overlay(RoundedRectangle(cornerRadius: 4).strokeBorder(Color.white.opacity(filled ? 0 : 0.18), lineWidth: 1))
                            .frame(width: 32, height: 20)
                    }
                }
            }
        }
        .padding(14)
        .background(.ultraThinMaterial, in: RoundedRectangle(cornerRadius: 14))
        .modifier(Nudge(direction: model.blocked, animatableData: model.shake))
        .padding(10) // room for the nudge
        .environment(\.colorScheme, .dark)
    }
}

/// Bumps the minimap toward a blocked direction and back.
struct Nudge: GeometryEffect {
    var direction: Direction?
    var animatableData: CGFloat

    func effectValue(size: CGSize) -> ProjectionTransform {
        guard let d = direction else { return ProjectionTransform() }
        let amount = 6 * sin(animatableData * .pi * 2)
        return ProjectionTransform(CGAffineTransform(translationX: CGFloat(d.delta.dc) * amount, y: CGFloat(d.delta.dr) * amount))
    }
}
