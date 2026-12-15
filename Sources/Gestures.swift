import CoreGraphics
import Foundation

// Private CGEvent fields for dock gestures (see vendor/iss/ISS.c).
private func field(_ n: UInt32) -> CGEventField { CGEventField(rawValue: n)! }
private let eventType = field(55), hidType = field(110), motion = field(123), progress = field(124)
private let velocityX = field(129), velocityY = field(130), phase = field(132)
private let kindGesture: Int64 = 29, kindDockControl: Int64 = 30, hidDockSwipe: Int64 = 23

/// Intercepts the system's 3-finger swipes (dock swipes): motion 1 is horizontal, 2 is vertical.
/// Whether a gesture is taken over is decided once, when it begins; otherwise it passes through untouched.
final class GestureInterceptor {
    var shouldIntercept: () -> Bool = { false }
    var onSwipe: (Direction) -> Void = { _ in }
    var invertVertical = false

    private(set) var tap: CFMachPort?
    private var tracking = false, fired = false, trackedMotion: Int64 = 0
    private var axis: Direction? // straight direction the Dock reported for this gesture
    private let touches = TouchTracker()
    /// Which finger direction means right / up, learned from straight swipes (follows natural scrolling and Invert Up/Down).
    private var flipX = UserDefaults.standard.object(forKey: "flipX") as? Bool
        ?? (UserDefaults.standard.object(forKey: "com.apple.swipescrolldirection") as? Bool ?? true)
    private var flipY = UserDefaults.standard.bool(forKey: "flipY")
    private var syntheticLeft = 0, syntheticAt = Date.distantPast

    /// Needs Accessibility permission; returns false until it's granted.
    func start() -> Bool {
        if tap != nil { return true }
        touches.start()
        let mask: CGEventMask = (1 << kindGesture) | (1 << kindDockControl)
        guard let t = CGEvent.tapCreate(tap: .cgSessionEventTap, place: .headInsertEventTap, options: .defaultTap,
                                        eventsOfInterest: mask, callback: { _, type, event, ref in
            Unmanaged<GestureInterceptor>.fromOpaque(ref!).takeUnretainedValue().handle(type, event)
        }, userInfo: Unmanaged.passUnretained(self).toOpaque()) else { return false }
        tap = t
        CFRunLoopAddSource(CFRunLoopGetMain(), CFMachPortCreateRunLoopSource(nil, t, 0), .commonModes)
        CGEvent.tapEnable(tap: t, enable: true)
        return true
    }

    /// Our own instant swipes come back through this tap looking like real ones; let them through.
    func expectSynthetic(steps: Int) {
        syntheticLeft += steps * (iss_requires_event_augmentation() ? 6 : 3) // 3 phases, each with a companion event on macOS 27
        syntheticAt = Date()
    }

    private func handle(_ type: CGEventType, _ event: CGEvent) -> Unmanaged<CGEvent>? {
        let pass = Unmanaged.passUnretained(event)
        if type == .tapDisabledByTimeout || type == .tapDisabledByUserInput {
            if let tap { CGEvent.tapEnable(tap: tap, enable: true) }
            syntheticLeft = 0
            return pass
        }
        let kind = event.getIntegerValueField(eventType)
        if syntheticLeft > 0 && Date().timeIntervalSince(syntheticAt) > 1 { syntheticLeft = 0 }
        if syntheticLeft > 0 && (kind == kindGesture || kind == kindDockControl) {
            syntheticLeft -= 1
            return pass
        }
        if kind == kindGesture { return tracking ? nil : pass }
        guard kind == kindDockControl, event.getIntegerValueField(hidType) == hidDockSwipe else { return pass }
        let m = event.getIntegerValueField(motion)
        guard m == 1 || m == 2 else { return pass }

        switch event.getIntegerValueField(phase) {
        case 1: // began
            // Fake swipes from other tools look identical on macOS 27; real ones have fingers on the trackpad.
            guard touches.fingersDown, shouldIntercept() else { return pass }
            (tracking, fired, trackedMotion, axis) = (true, false, m, nil)
            return nil
        case 2: // changed
            guard tracking else { return pass }
            consider(event.getDoubleValueField(progress), final: false)
            return nil
        case 4: // ended
            guard tracking else { return pass }
            consider(event.getDoubleValueField(velocityX), final: true)
            tracking = false
            // macOS 27: the Dock needs the real Ended event to close its gesture state. Zero it so nothing moves.
            event.setDoubleValueField(progress, value: 0)
            event.setDoubleValueField(velocityX, value: 0)
            event.setDoubleValueField(velocityY, value: 0)
            return pass
        case 8: // cancelled
            guard tracking else { return pass }
            tracking = false
            return nil
        default:
            return tracking ? nil : pass
        }
    }

    /// Fires once the fingers have travelled far enough to tell a diagonal from a straight swipe.
    private func consider(_ axisValue: Double, final: Bool) {
        guard !fired else { return }
        if axisValue != 0 {
            let positive = axisValue > 0
            axis = trackedMotion == 1 ? (positive ? .right : .left) : (positive != invertVertical ? .up : .down)
        }
        guard let axis else { return }
        let v = touches.vector ?? .zero
        if hypot(v.dx, v.dy) < diagonalMinTravel && !final { return }
        fired = true
        learn(axis, v)
        let dir = classifySwipe(v, axis: axis, flipX: flipX, flipY: flipY)
        DispatchQueue.main.async { self.onSwipe(dir) } // keep the tap callback fast
    }

    private func learn(_ axis: Direction, _ v: CGVector) {
        guard hypot(v.dx, v.dy) >= diagonalMinTravel else { return }
        let angle = atan2(abs(v.dy), abs(v.dx)) * 180 / .pi
        if trackedMotion == 1, angle < 20 {
            flipX = (axis == .right) != (v.dx > 0)
            UserDefaults.standard.set(flipX, forKey: "flipX")
        } else if trackedMotion == 2, angle > 70 {
            flipY = (axis == .up) != (v.dy > 0)
            UserDefaults.standard.set(flipY, forKey: "flipY")
        }
    }

}

// Calibration knobs: trackpad fraction the fingers must travel, and the angle band (from horizontal) that counts as diagonal.
let diagonalMinTravel: Double = 0.06
let diagonalAngles: ClosedRange<Double> = 25...65

/// 8-way direction from finger movement (`v`: trackpad fractions, +y up). Falls back to the Dock's straight `axis`.
func classifySwipe(_ v: CGVector, axis: Direction, flipX: Bool, flipY: Bool) -> Direction {
    guard hypot(v.dx, v.dy) >= diagonalMinTravel / 2 else { return axis }
    let angle = atan2(abs(v.dy), abs(v.dx)) * 180 / .pi
    guard diagonalAngles.contains(angle) else { return axis }
    return Direction(up: (v.dy > 0) != flipY, right: (v.dx > 0) != flipX)
}

/// Raw trackpad: movement of the 3-finger centroid since the fingers landed. The Dock only reports one axis.
final class TouchTracker {
    fileprivate static weak var current: TouchTracker?
    private let lock = NSLock()
    private var origin: CGPoint?, latest: CGPoint?, wasThree = false, liftedAt = Date.distantPast
    private var devices: CFArray?

    func start() {
        guard devices == nil else { return }
        TouchTracker.current = self
        let list: CFArray = MTDeviceCreateList()
        devices = list
        for i in 0..<CFArrayGetCount(list) {
            let dev = UnsafeMutableRawPointer(mutating: CFArrayGetValueAtIndex(list, i))
            MTRegisterContactFrameCallback(dev) { _, touches, n, _, _ in
                guard let tracker = TouchTracker.current else { return 0 }
                if n == 3, let t = touches {
                    let x = (t[0].normalized.pos.x + t[1].normalized.pos.x + t[2].normalized.pos.x) / 3
                    let y = (t[0].normalized.pos.y + t[1].normalized.pos.y + t[2].normalized.pos.y) / 3
                    tracker.update(CGPoint(x: Double(x), y: Double(y)))
                } else {
                    tracker.update(nil)
                }
                return 0
            }
            MTDeviceStart(dev, 0)
        }
    }

    /// Kept after the fingers lift, because the Dock's Ended event can arrive after that.
    var vector: CGVector? {
        lock.lock(); defer { lock.unlock() }
        guard let o = origin, let l = latest else { return nil }
        return CGVector(dx: l.x - o.x, dy: l.y - o.y)
    }

    /// 3 fingers on the trackpad now, or lifted a moment ago (the Dock can report a gesture just after lift-off).
    var fingersDown: Bool {
        lock.lock(); defer { lock.unlock() }
        return wasThree || Date().timeIntervalSince(liftedAt) < 0.3
    }

    private func update(_ p: CGPoint?) {
        lock.lock(); defer { lock.unlock() }
        guard let p else {
            if wasThree { liftedAt = Date() }
            wasThree = false
            return
        }
        if !wasThree { origin = p; wasThree = true }
        latest = p
    }
}
