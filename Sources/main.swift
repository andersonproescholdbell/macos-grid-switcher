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
    private var captureGeneration = 0

    var live: Set<String> { Set(spaces.map(\.uuid)) }

    func start() {
        iss_set_overlay_detection_enabled(true)
        gestures.invertVertical = invertVertical
        gestures.shouldIntercept = { [unowned self] in
            mode == .active && currentCell() != nil && !iss_is_mission_control_active() && !iss_is_expose_active()
        }
        gestures.onSwipe = { [unowned self] in move($0) }

        let ws = NSWorkspace.shared.notificationCenter
        ws.addObserver(forName: NSWorkspace.activeSpaceDidChangeNotification, object: nil, queue: .main) { [unowned self] _ in spaceChanged() }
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

        spaceChanged()
    }

    func refresh() {
        tracker.refresh()
        spaces = tracker.spaces
        currentUUID = tracker.current?.uuid
        var l = layout
        l.sync(with: spaces)
        if l != layout { layout = l }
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
        let live = live
        if let j = layout.neighbor(of: i, dir, live: live), let target = spaces.first(where: { $0.uuid == layout.cells[j]?.uuid }) {
            gestures.expectSynthetic(steps: tracker.jump(to: target))
            currentUUID = target.uuid
            overlay.show(layout: layout, live: live, current: j, blocked: nil)
        } else {
            overlay.show(layout: layout, live: live, current: i, blocked: dir)
        }
    }

    /// Refresh, then screenshot the Space once the switch has settled (skipped if you have moved on).
    private func spaceChanged() {
        refresh()
        captureGeneration += 1
        let gen = captureGeneration
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.8) { [self] in
            guard gen == captureGeneration, !iss_is_mission_control_active(), !iss_is_expose_active(),
                  let uuid = tracker.current?.uuid else { return }
            Task { await thumbs.capture(uuid: uuid) { [self] in gen == self.captureGeneration && self.tracker.current?.uuid == uuid } }
        }
    }
}

final class AppDelegate: NSObject, NSApplicationDelegate {
    private let controller = Controller()
    private var statusItem: NSStatusItem!
    private let popover = NSPopover()
    private var window: NSWindow?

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

    /// The popover under the menu bar icon, or a window when macOS hides the icon (no room beside the notch).
    private func showEditor() {
        if let w = statusItem.button?.window, w.frame.height > 0 {
            if !popover.isShown { togglePopover() }
            return
        }
        controller.refresh()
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
        controller.refresh()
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
