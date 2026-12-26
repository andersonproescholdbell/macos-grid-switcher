import AppKit

/// An app with windows on a desktop.
struct App: Hashable {
    let pid: pid_t
    let name: String
}

struct Space: Identifiable, Equatable {
    let id: UInt64
    let uuid: String
    let fullscreen: Bool
    let label: String  // app name for fullscreen Spaces, "Desktop N" otherwise
    let detail: String // window title, or the apps on a desktop
    var apps: [App] = [] // on a desktop, biggest window first; empty for fullscreen Spaces

    /// Label of a fullscreen Space whose window isn't listed (yet).
    static let unnamed = "Fullscreen"
}

/// A window that is showing on some Space (not minimized, hidden or closed).
struct Win {
    let id: UInt32
    let pid: pid_t
    let owner: String
    let title: String
    let layer: Int    // 0 for app windows, negative for desktop icons and wallpaper
    let frame: CGRect // global, top-left origin

    var area: CGFloat { frame.width * frame.height }
    /// Big enough to be a window the user knows about, not a helper.
    var isMain: Bool { layer == 0 && frame.width > 200 && frame.height > 150 }
}

/// The main display's Spaces in Mission Control order, plus instant switching between them.
final class SpaceTracker {
    private let cid = CGSMainConnectionID()
    private(set) var spaces: [Space] = []
    private(set) var windows: [UInt64: [Win]] = [:] // by Space id, front to back
    private var predicted: (id: UInt64, at: Date)?

    /// CGS lags right after our own switch, so trust where we sent ourselves for a moment.
    var currentID: UInt64 {
        if let p = predicted, Date().timeIntervalSince(p.at) < 0.6 { return p.id }
        return CGSGetActiveSpace(cid)
    }

    var current: Space? {
        let id = currentID
        return spaces.first { $0.id == id }
    }

    func refresh() {
        let displays = (CGSCopyManagedDisplaySpaces(cid, nil) as? [[String: Any]]) ?? []
        let mainID = CGDisplayCreateUUIDFromDisplayID(CGMainDisplayID()).map { CFUUIDCreateString(nil, $0.takeRetainedValue()) as String }
        let display = displays.first { ($0["Display Identifier"] as? String)?.caseInsensitiveCompare(mainID ?? "") == .orderedSame }
            ?? displays.first
        let byID = allWindows()
        windows = [:]
        var desktopNumber = 0
        spaces = ((display?["Spaces"] as? [[String: Any]]) ?? []).compactMap { s in
            guard let id = s["id64"] as? UInt64 else { return nil }
            let uuid = (s["uuid"] as? String).flatMap { $0.isEmpty ? nil : $0 } ?? "main-desktop"
            let showing = windowIDs(on: id).compactMap { byID[$0] }
            windows[id] = showing
            let wins = showing
                .filter(\.isMain)
                .sorted { $0.area > $1.area }
            if (s["type"] as? Int) == 4 {
                return Space(id: id, uuid: uuid, fullscreen: true, label: wins.first?.owner ?? Space.unnamed, detail: wins.first?.title ?? "")
            }
            desktopNumber += 1
            var apps: [App] = []
            for w in wins where !apps.contains(where: { $0.pid == w.pid }) { apps.append(App(pid: w.pid, name: w.owner)) }
            return Space(id: id, uuid: uuid, fullscreen: false, label: "Desktop \(desktopNumber)", detail: apps.map(\.name).joined(separator: ", "), apps: apps)
        }
    }

    /// Posts instant swipes to reach `target`. Returns how many were posted.
    func jump(to target: Space) -> Int {
        let cur = currentID
        guard let from = spaces.firstIndex(where: { $0.id == cur }),
              let to = spaces.firstIndex(where: { $0.id == target.id }), from != to else { return 0 }
        let dir = to > from ? ISSDirectionRight : ISSDirectionLeft
        for _ in 0..<abs(to - from) { iss_post_switch(dir) }
        predicted = (target.id, Date())
        return abs(to - from)
    }

    /// Forget where `jump` sent us, once the real Space is known.
    func settle() { predicted = nil }

    private func allWindows() -> [UInt32: Win] {
        let infos = CGWindowListCopyWindowInfo(.optionAll, kCGNullWindowID) as? [[String: Any]] ?? []
        var out: [UInt32: Win] = [:]
        for w in infos {
            guard let layer = w[kCGWindowLayer as String] as? Int, layer <= 0,
                  let id = w[kCGWindowNumber as String] as? UInt32,
                  let pid = w[kCGWindowOwnerPID as String] as? pid_t,
                  let owner = w[kCGWindowOwnerName as String] as? String,
                  let bounds = w[kCGWindowBounds as String] as? NSDictionary,
                  let frame = CGRect(dictionaryRepresentation: bounds), frame.width >= 100, frame.height >= 100 else { continue }
            out[id] = Win(id: id, pid: pid, owner: owner, title: w[kCGWindowName as String] as? String ?? "", layer: layer, frame: frame)
        }
        return out
    }

    /// Ids of the windows showing on a Space, in true front-to-back order (CGWindowList isn't, for other Spaces).
    private func windowIDs(on space: UInt64) -> [UInt32] {
        var setTags: UInt64 = 0, clearTags: UInt64 = 0
        let visibleOnly: UInt32 = 2
        return (CGSCopyWindowsWithOptionsAndTags(cid, 0, [space] as CFArray, visibleOnly, &setTags, &clearTags) as? [UInt32]) ?? []
    }
}

/// A picture of every Space, drawn from its windows, so no visit is needed. Kept in memory only.
/// Uses the window server's own capture call: ScreenCaptureKit fails for fullscreen apps on other Spaces.
final class Thumbnails: ObservableObject {
    @Published private(set) var images: [String: NSImage] = [:]
    private var busy = false

    /// Redraws all previews in the background. Does nothing without Screen Recording permission.
    func refresh(_ spaces: [Space], windows: [UInt64: [Win]]) {
        guard !busy, CGPreflightScreenCaptureAccess() else { return }
        busy = true
        let screen = CGDisplayBounds(CGMainDisplayID())
        DispatchQueue.global(qos: .userInitiated).async {
            var fresh: [String: NSImage] = [:]
            for space in spaces {
                fresh[space.uuid] = Self.draw(windows[space.id] ?? [], screen: screen)
            }
            DispatchQueue.main.async { [fresh] in
                self.images = fresh
                self.busy = false
            }
        }
    }

    private static func draw(_ windows: [Win], screen: CGRect) -> NSImage? {
        let scale = 480 / screen.width
        let size = CGSize(width: 480, height: (screen.height * scale).rounded())
        guard let ctx = CGContext(data: nil, width: Int(size.width), height: Int(size.height), bitsPerComponent: 8, bytesPerRow: 0,
                                  space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else { return nil }
        ctx.interpolationQuality = .high
        ctx.setFillColor(.black)
        ctx.fill(CGRect(origin: .zero, size: size))
        for w in windows.reversed() { // back to front
            var id = w.id
            let options: UInt32 = 1 << 11 | 1 << 9 // whole window even if clipped; 1x resolution
            guard let img = (CGSHWCaptureWindowList(CGSMainConnectionID(), &id, 1, options) as? [CGImage])?.first else { continue }
            ctx.draw(img, in: CGRect(x: (w.frame.minX - screen.minX) * scale, y: (screen.maxY - w.frame.maxY) * scale,
                                     width: w.frame.width * scale, height: w.frame.height * scale))
        }
        return ctx.makeImage().map { NSImage(cgImage: $0, size: size) }
    }
}
