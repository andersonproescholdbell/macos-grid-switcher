import AppKit
import ScreenCaptureKit
import UniformTypeIdentifiers

struct Space: Identifiable, Equatable {
    let id: UInt64
    let uuid: String
    let fullscreen: Bool
    let label: String  // app name for fullscreen Spaces, "Desktop N" otherwise
    let detail: String // window title, or the apps on a desktop
}

/// The main display's Spaces in Mission Control order, plus instant switching between them.
final class SpaceTracker {
    private let cid = CGSMainConnectionID()
    private(set) var spaces: [Space] = []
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
        let windows = windowsBySpace()
        var desktopNumber = 0
        spaces = ((display?["Spaces"] as? [[String: Any]]) ?? []).compactMap { s in
            guard let id = s["id64"] as? UInt64 else { return nil }
            let uuid = (s["uuid"] as? String).flatMap { $0.isEmpty ? nil : $0 } ?? "main-desktop"
            let wins = (windows[id] ?? []).sorted { $0.area > $1.area }
            if (s["type"] as? Int) == 4 {
                return Space(id: id, uuid: uuid, fullscreen: true, label: wins.first?.owner ?? "Fullscreen", detail: wins.first?.title ?? "")
            }
            desktopNumber += 1
            var apps: [String] = []
            for w in wins where !apps.contains(w.owner) { apps.append(w.owner) }
            return Space(id: id, uuid: uuid, fullscreen: false, label: "Desktop \(desktopNumber)", detail: apps.joined(separator: ", "))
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

    private struct Win { let owner: String; let title: String; let area: Double }

    private func windowsBySpace() -> [UInt64: [Win]] {
        let infos = CGWindowListCopyWindowInfo([.optionAll, .excludeDesktopElements], kCGNullWindowID) as? [[String: Any]] ?? []
        var out: [UInt64: [Win]] = [:]
        for w in infos where (w[kCGWindowLayer as String] as? Int) == 0 {
            guard let number = w[kCGWindowNumber as String] as? Int,
                  let owner = w[kCGWindowOwnerName as String] as? String,
                  let b = w[kCGWindowBounds as String] as? [String: Double],
                  let width = b["Width"], let height = b["Height"], width > 200, height > 150 else { continue }
            let win = Win(owner: owner, title: w[kCGWindowName as String] as? String ?? "", area: width * height)
            for space in (CGSCopySpacesForWindows(cid, 7, [number] as CFArray) as? [UInt64]) ?? [] {
                out[space, default: []].append(win)
            }
        }
        return out
    }
}

/// Thumbnails are screenshots taken on each visit: macOS can't capture windows on other Spaces.
// ponytail: thumbnails of deleted Spaces stay on disk (a few KB each); prune if it ever matters.
final class Thumbnails: ObservableObject {
    @Published private(set) var images: [String: NSImage] = [:]
    private let dir = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
        .appendingPathComponent("SpaceGrid/thumbs", isDirectory: true)

    init() {
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        for url in (try? FileManager.default.contentsOfDirectory(at: dir, includingPropertiesForKeys: nil)) ?? [] where url.pathExtension == "png" {
            images[url.deletingPathExtension().lastPathComponent] = NSImage(contentsOf: url)
        }
    }

    /// Screenshot of the main display without our own windows. Fails quietly without Screen Recording permission.
    /// `stillCurrent` is checked after the capture: the image is dropped if you switched Spaces meanwhile.
    @MainActor func capture(uuid: String, stillCurrent: () -> Bool) async {
        guard let content = try? await SCShareableContent.excludingDesktopWindows(false, onScreenWindowsOnly: true),
              let display = content.displays.first(where: { $0.displayID == CGMainDisplayID() }) else { return }
        let ours = content.applications.filter { $0.processID == getpid() }
        let cfg = SCStreamConfiguration()
        cfg.width = 480
        cfg.height = 480 * display.height / max(display.width, 1)
        cfg.showsCursor = false
        let filter = SCContentFilter(display: display, excludingApplications: ours, exceptingWindows: [])
        guard let img = try? await SCScreenshotManager.captureImage(contentFilter: filter, configuration: cfg), stillCurrent() else { return }
        if let dest = CGImageDestinationCreateWithURL(dir.appendingPathComponent("\(uuid).png") as CFURL, UTType.png.identifier as CFString, 1, nil) {
            CGImageDestinationAddImage(dest, img, nil)
            CGImageDestinationFinalize(dest)
        }
        let image = NSImage(cgImage: img, size: NSSize(width: img.width, height: img.height))
        images[uuid] = image
    }
}
