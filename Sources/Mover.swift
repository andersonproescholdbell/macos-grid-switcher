import AppKit

/// Carries windows to another desktop the way a person does: hold the title bar, press Ctrl+arrow, let go.
/// macOS blocks the direct calls for other apps' windows, and it ignores our instant swipes while the mouse is held.
/// Blocks for a moment per step, so call it off the main thread.
enum Mover {
    enum Failure: Error { case noWindow, covered, stuck, noSwitch }

    /// `path`: Space ids from the window's Space (which must be active) to the target, in Mission Control order.
    static func carry(window id: UInt32, pid: pid_t, path: [UInt64], right: Bool) throws {
        let app = AXUIElementCreateApplication(pid)
        guard let window = (attribute(app, kAXWindowsAttribute) as? [AXUIElement])?.first(where: { windowID($0) == id }),
              let frame = frame(of: window) else { throw Failure.noWindow }
        AXUIElementPerformAction(window, kAXRaiseAction as CFString)
        AXUIElementSetAttributeValue(app, kAXFrontmostAttribute as CFString, kCFBooleanTrue)
        usleep(200_000)

        // Just right of the zoom button is title bar even in apps with tabs or toolbars up there.
        var grab = CGPoint(x: frame.midX, y: frame.minY + 8)
        if let zoom = attribute(window, kAXZoomButtonAttribute), let f = Self.frame(of: zoom as! AXUIElement) {
            grab = CGPoint(x: f.maxX + 5, y: f.midY)
        }
        // Our own editor may be on top, but it lets the mouse through during a move.
        var hit: AXUIElement?, hitPID: pid_t = 0
        AXUIElementCopyElementAtPosition(AXUIElementCreateSystemWide(), Float(grab.x), Float(grab.y), &hit)
        if let hit { AXUIElementGetPid(hit, &hitPID) }
        guard hitPID == pid || hitPID == getpid() else { throw Failure.covered }

        let cursor = CGEvent(source: nil)?.location ?? grab
        var last = grab
        mouse(.mouseMoved, grab)
        mouse(.leftMouseDown, grab)
        defer {
            mouse(.leftMouseUp, last)
            usleep(200_000) // let the drop land before anything else switches Space
            var origin = frame.origin, size = frame.size // undo the few points of drag; some windows resize when dragged off an edge
            if let v = AXValueCreate(.cgPoint, &origin) { AXUIElementSetAttributeValue(window, kAXPositionAttribute as CFString, v) }
            if let v = AXValueCreate(.cgSize, &size) { AXUIElementSetAttributeValue(window, kAXSizeAttribute as CFString, v) }
            CGWarpMouseCursorPosition(cursor)
        }
        usleep(40_000)
        // Drag down until the window follows: macOS holds a window back at the screen's side edges, but never downwards.
        var following = false
        for step in 1...30 where !following {
            last.y += 2
            mouse(.leftMouseDragged, last)
            if step >= 6 { following = Self.frame(of: window).map { $0.origin != frame.origin } ?? false }
        }
        guard following else { throw Failure.stuck }

        for i in path.indices.dropFirst() {
            pressControlArrow(right: right)
            guard waitUntilActive(path[i]) else {
                for back in path[..<(i - 1)].reversed() { // don't drop the window halfway
                    pressControlArrow(right: !right)
                    _ = waitUntilActive(back)
                }
                NSLog("SpaceGrid carry: no switch to %llu, on %llu", path[i], CGSGetActiveSpace(CGSMainConnectionID()))
                throw Failure.noSwitch
            }
            usleep(150_000)
        }
    }

    static func waitUntilActive(_ space: UInt64, timeout: Double = 1.5) -> Bool {
        for _ in 0..<Int(timeout * 100) {
            if CGSGetActiveSpace(CGSMainConnectionID()) == space { return true }
            usleep(10_000)
        }
        return false
    }

    private static func attribute(_ e: AXUIElement, _ name: String) -> AnyObject? {
        var v: AnyObject?
        AXUIElementCopyAttributeValue(e, name as CFString, &v)
        return v
    }

    private static func windowID(_ e: AXUIElement) -> UInt32? {
        var id: UInt32 = 0
        return _AXUIElementGetWindow(e, &id) == .success ? id : nil
    }

    private static func frame(of e: AXUIElement) -> CGRect? {
        guard let p = attribute(e, kAXPositionAttribute), let s = attribute(e, kAXSizeAttribute) else { return nil }
        var frame = CGRect.zero
        AXValueGetValue(p as! AXValue, .cgPoint, &frame.origin)
        AXValueGetValue(s as! AXValue, .cgSize, &frame.size)
        return frame
    }

    private static func mouse(_ type: CGEventType, _ p: CGPoint) {
        CGEvent(mouseEventSource: nil, mouseType: type, mouseCursorPosition: p, mouseButton: .left)?.post(tap: .cghidEventTap)
        usleep(20_000)
    }

    /// Control goes down and up as its own key. Setting only the flag on the arrow leaves Control stuck for the whole
    /// session, which turns every later click into a right-click.
    private static func pressControlArrow(right: Bool) {
        let control: CGKeyCode = 59, arrow: CGKeyCode = right ? 124 : 123
        let held: CGEventFlags = [.maskControl, .maskSecondaryFn, .maskNumericPad] // what a real arrow key sends
        for (code, down, flags) in [(control, true, .maskControl), (arrow, true, held), (arrow, false, held), (control, false, [])]
            as [(CGKeyCode, Bool, CGEventFlags)] {
            let e = CGEvent(keyboardEventSource: CGEventSource(stateID: .hidSystemState), virtualKey: code, keyDown: down)
            e?.flags = flags
            e?.post(tap: .cghidEventTap)
            usleep(20_000)
        }
    }
}
