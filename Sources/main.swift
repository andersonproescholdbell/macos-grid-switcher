import AppKit
import ServiceManagement
import SwiftUI

final class Controller: ObservableObject {
    enum Mode { case active, externalDisplay, needsAccessibility, disabled }

    @Published var layout = Layout.load() { didSet { if layout != oldValue { layout.save() } } }
    @Published private(set) var spaces: [Space] = []
    @Published private(set) var currentUUID: String?
    @Published private(set) var mode = Mode.needsAccessibility
    @Published var enabled = !UserDefaults.standard.bool(forKey: "disabled") {
        didSet { UserDefaults.standard.set(!enabled, forKey: "disabled"); updateMode() }
    }
    @Published var invertVertical = UserDefaults.standard.bool(forKey: "invertVertical") {
        didSet { UserDefaults.standard.set(invertVertical, forKey: "invertVertical"); gestures.invertVertical = invertVertical }
    }

    var openAtLogin: Bool {
        get { SMAppService.mainApp.status == .enabled }
        set {
            objectWillChange.send()
            try? newValue ? SMAppService.mainApp.register() : SMAppService.mainApp.unregister()
        }
    }

    let thumbs = Thumbnails()
    private let tracker = SpaceTracker()
    private let gestures = GestureInterceptor()
    private let overlay = Overlay()
    private var retries = 0
    private var closedAt: [String: Date] = [:] // fullscreen Spaces that just closed
    /// Why the last app move failed, shown in the editor.
    @Published var moveError: String?
    /// The app being moved right now.
    @Published private(set) var moving: String?
    /// Keep the editor in view, and out of the way of the mouse, while an app moves.
    var pinEditor: () -> Void = {}
    var unpinEditor: () -> Void = {}
    /// Closes the editor and gives focus back, before jumping from it.
    var dismissEditor: () -> Void = {}

    var live: Set<String> { Set(spaces.map(\.uuid)) }

    func start() {
        iss_set_overlay_detection_enabled(true)
        gestures.invertVertical = invertVertical
        gestures.shouldIntercept = { [unowned self] in
            mode == .active && currentCell() != nil && !iss_is_mission_control_active() && !iss_is_expose_active()
        }
        gestures.onSwipe = { [unowned self] in move($0) }

        let ws = NSWorkspace.shared.notificationCenter
        ws.addObserver(forName: NSWorkspace.activeSpaceDidChangeNotification, object: nil, queue: .main) { [unowned self] _ in
            retries = 0
            refresh()
            overlay.refront()
            // macOS can drop a closed fullscreen Space from its list a beat after the switch. If we landed off the grid,
            // look again, so the desktop that replaced it can take its cell; then say so if it's still off the grid.
            guard tracker.current.map({ layout.index(of: $0.uuid) == nil }) ?? true else { return }
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.5) { [self] in refresh() }
            DispatchQueue.main.asyncAfter(deadline: .now() + 1.5) { [self] in refresh(announce: true) }
        }
        NotificationCenter.default.addObserver(forName: NSApplication.didChangeScreenParametersNotification, object: nil, queue: .main) { [unowned self] _ in
            refresh()
            updateMode()
        }

        if !CGPreflightScreenCaptureAccess() { CGRequestScreenCaptureAccess() }
        let prompt = kAXTrustedCheckOptionPrompt.takeUnretainedValue() as String
        _ = AXIsProcessTrustedWithOptions([prompt: true] as CFDictionary)
        // The event tap can only be created once Accessibility is granted.
        Timer.scheduledTimer(withTimeInterval: 2, repeats: true) { [unowned self] timer in
            if gestures.start() { timer.invalidate(); updateMode() }
        }.fire()

        refreshEditor()
    }

    /// Current Spaces and fresh previews, for when the editor opens.
    func refreshEditor() {
        refresh()
        thumbs.refresh(spaces, windows: tracker.windows)
    }

    /// `announce`: after a Space change, say so when the new Space isn't in the grid (macOS swipes apply there).
    func refresh(announce: Bool = false) {
        let old = spaces
        tracker.refresh()
        spaces = tracker.spaces
        let now = Date(), nowIDs = Set(spaces.map(\.uuid))
        for s in old where s.fullscreen && !nowIDs.contains(s.uuid) { closedAt[s.uuid] = now }
        let recent = { (d: [String: Date]) in Set(d.filter { now.timeIntervalSince($0.value) < 5 }.keys) }
        currentUUID = tracker.current?.uuid
        var l = layout
        l.sync(with: spaces, recentlyClosed: recent(closedAt), current: tracker.current?.uuid)
        if l != layout { layout = l }
        // A re-created fullscreen Space is matched to its old cell by app name, but its window may not be listed yet
        // right after the switch. Look again shortly, so it gets its cell back without another Space change.
        if spaces.contains(where: { $0.fullscreen && layout.index(of: $0.uuid) == nil }), retries < 20 {
            retries += 1
            NSLog("SpaceGrid retry %d: fullscreen labels %@", retries, "\(spaces.filter(\.fullscreen).map(\.label))")
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.15) { [self] in refresh(announce: announce) }
            return
        }
        if announce, mode == .active, let cur = tracker.current, layout.index(of: cur.uuid) == nil {
            overlay.show(layout: layout, live: live, current: nil, blocked: nil, note: "Not in grid")
        }
    }

    private func updateMode() {
        let builtInOnly = NSScreen.screens.count == 1 && CGDisplayIsBuiltin(CGMainDisplayID()) != 0
        mode = !enabled ? .disabled : gestures.tap == nil ? .needsAccessibility : builtInOnly ? .active : .externalDisplay
        NSLog("SpaceGrid mode: %@", "\(mode)")
    }

    private func currentCell() -> Int? {
        guard let cur = tracker.current else { return nil }
        return layout.index(of: cur.uuid)
    }

    private func move(_ dir: Direction) {
        guard let i = currentCell() else { return }
        if let j = layout.neighbor(of: i, dir, live: live), let target = spaces.first(where: { $0.uuid == layout.cells[j]?.uuid }) {
            go(to: target)
        } else {
            overlay.show(layout: layout, live: live, current: i, blocked: dir)
        }
    }

    /// Jump to a Space clicked in the editor, whether or not it's in the grid.
    func jump(to space: Space) {
        guard mode == .active else { return } // the banner says why
        dismissEditor()
        // Let the editor close and focus return first, so the app on the new Space gets the keyboard.
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.15) { [self] in go(to: space) }
    }

    /// Moves one app's windows from a desktop to another, then comes back. The editor stays open.
    func move(_ app: App, from source: Space, to target: Space) {
        guard mode == .active, moving == nil, !source.fullscreen, !target.fullscreen, source.id != target.id,
              let a = spaces.firstIndex(of: source), let b = spaces.firstIndex(of: target), let start = tracker.current else { return }
        let ids = (tracker.windows[source.id] ?? []).filter { $0.pid == app.pid && $0.isMain }.map(\.id)
        let path = (a < b ? Array(spaces[a...b]) : spaces[b...a].reversed()).map(\.id)
        moving = app.name
        moveError = nil
        pinEditor()
        DispatchQueue.global(qos: .userInitiated).asyncAfter(deadline: .now() + 0.15) { [self] in
            var failure: Error?
            // macOS ignores a swipe sent while the drop that started this is still finishing, so try again if nothing happens.
            func visit(_ s: Space) -> Bool {
                for _ in 0..<5 {
                    DispatchQueue.main.sync {
                        tracker.settle()
                        gestures.expectSynthetic(steps: tracker.jump(to: s))
                    }
                    if Mover.waitUntilActive(s.id, timeout: 0.5) { usleep(150_000); return true }
                }
                return false
            }
            for id in ids.reversed() where failure == nil { // back to front, so the front window ends up in front
                do {
                    guard visit(source) else {
                        NSLog("SpaceGrid move: could not reach the source %llu, on %llu", source.id, CGSGetActiveSpace(CGSMainConnectionID()))
                        throw Mover.Failure.noSwitch
                    }
                    try Mover.carry(window: id, pid: app.pid, path: path, right: a < b)
                } catch { failure = error }
            }
            _ = visit(start)
            DispatchQueue.main.async { [self] in
                tracker.settle()
                moving = nil
                refresh()
                let there = Set((tracker.windows[target.id] ?? []).map(\.id))
                NSLog("SpaceGrid move %@: windows %@, on target %@, failure %@", app.name, "\(ids)", "\(there.intersection(ids))", "\(String(describing: failure))")
                if failure as? Mover.Failure == .noSwitch {
                    moveError = "Couldn't switch desktops. Turn on \"Move left/right a space\" (Ctrl+arrow) in Keyboard Shortcuts > Mission Control."
                } else if failure != nil || !there.isSuperset(of: ids) {
                    moveError = "Couldn't move every \(app.name) window to \(target.label)."
                }
                unpinEditor()
            }
        }
    }

    private func go(to target: Space) {
        gestures.expectSynthetic(steps: tracker.jump(to: target))
        currentUUID = target.uuid
        let cell = layout.index(of: target.uuid)
        overlay.show(layout: layout, live: live, current: cell, blocked: nil, note: cell == nil ? "Not in grid" : nil)
    }
}

final class AppDelegate: NSObject, NSApplicationDelegate, NSPopoverDelegate {
    private let controller = Controller()
    private var statusItem: NSStatusItem!
    private let popover = NSPopover()
    private var window: NSWindow?
    private var clickMonitor: Any? // set while the editor is open after an app move
    private var unpin: (() -> Void)?

    func applicationDidFinishLaunching(_ notification: Notification) {
        statusItem = NSStatusBar.system.statusItem(withLength: NSStatusItem.squareLength)
        statusItem.button?.image = NSImage(systemSymbolName: "square.grid.3x3", accessibilityDescription: "Space Grid")
        statusItem.button?.target = self
        statusItem.button?.action = #selector(togglePopover)
        let hosting = NSHostingController(rootView: EditorView(c: controller, thumbs: controller.thumbs))
        hosting.sizingOptions = .preferredContentSize
        popover.contentViewController = hosting
        // The developer check launches in the background, where a transient popover closes at once.
        popover.behavior = CommandLine.arguments.contains("--open-editor") ? .applicationDefined : .transient
        popover.delegate = self
        controller.dismissEditor = { [unowned self] in
            popover.close()
            window?.orderOut(nil)
            NSApp.hide(nil)
        }
        controller.pinEditor = { [unowned self] in pinEditor() }
        controller.unpinEditor = { [unowned self] in unpinEditor() }
        controller.start()
        if CommandLine.arguments.contains("--open-editor") { // developer check
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.5) { self.showEditor() }
        }
    }

    /// Opening the app again (Spotlight, Finder) while it runs shows the editor.
    func applicationShouldHandleReopen(_ sender: NSApplication, hasVisibleWindows flag: Bool) -> Bool {
        showEditor()
        return false
    }

    /// During an app move the editor stays in view on every Space, above the windows being moved, and lets the mouse through:
    /// it may cover the title bar the move has to grab.
    private func pinEditor() {
        guard let w = popover.isShown ? popover.contentViewController?.view.window : window, w.isVisible else { return }
        if let clickMonitor { NSEvent.removeMonitor(clickMonitor) } // left from an earlier move; it would catch our own clicks
        clickMonitor = nil
        let (spaces, level) = (w.collectionBehavior, w.level)
        popover.behavior = .applicationDefined
        w.collectionBehavior = [.canJoinAllSpaces, .stationary, .fullScreenAuxiliary]
        w.level = max(level, .floating)
        w.ignoresMouseEvents = true
        unpin = { [unowned self] in
            w.collectionBehavior = spaces
            w.level = level
            w.ignoresMouseEvents = false
            guard w.isVisible else { return } // closed meanwhile
            w.orderFrontRegardless()
            // We're in the background now, where a transient popover would close at once, so close it on a click elsewhere.
            if popover.isShown {
                clickMonitor = NSEvent.addGlobalMonitorForEvents(matching: [.leftMouseDown, .rightMouseDown]) { [unowned self] _ in popover.close() }
            }
        }
    }

    private func unpinEditor() {
        unpin?()
        unpin = nil
        controller.refreshEditor()
    }

    func popoverDidClose(_ notification: Notification) {
        if let clickMonitor { NSEvent.removeMonitor(clickMonitor) }
        clickMonitor = nil
        popover.behavior = .transient
    }

    /// The popover under the menu bar icon, or a window when macOS hides the icon (no room beside the notch).
    private func showEditor() {
        if let w = statusItem.button?.window, w.frame.height > 0 {
            if !popover.isShown { togglePopover() }
            return
        }
        controller.refreshEditor()
        if window == nil {
            let w = NSWindow(contentViewController: NSHostingController(rootView: EditorView(c: controller, thumbs: controller.thumbs)))
            w.title = "Space Grid"
            w.styleMask = [.titled, .closable]
            w.titleVisibility = .hidden // the editor shows its own title
            w.collectionBehavior = [.moveToActiveSpace, .fullScreenAuxiliary]
            w.isReleasedWhenClosed = false
            w.center()
            window = w
        }
        NSApp.activate(ignoringOtherApps: true)
        window?.makeKeyAndOrderFront(nil)
    }

    @objc private func togglePopover() {
        guard let button = statusItem.button else { return }
        if popover.isShown { popover.performClose(nil); return }
        controller.refreshEditor()
        NSApp.activate(ignoringOtherApps: true)
        popover.show(relativeTo: button.bounds, of: button, preferredEdge: .minY)
    }
}

if CommandLine.arguments.contains("--self-test") {
    layoutSelfTest()
    exit(0)
}

let app = NSApplication.shared
let delegate = AppDelegate()
app.delegate = delegate
app.setActivationPolicy(.accessory)
app.run()
