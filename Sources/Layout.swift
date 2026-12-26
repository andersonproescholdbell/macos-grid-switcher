import CoreGraphics
import Foundation

enum Direction {
    case left, right, up, down, upLeft, upRight, downLeft, downRight

    var delta: (dr: Int, dc: Int) {
        switch self {
        case .left: (0, -1)
        case .right: (0, 1)
        case .up: (-1, 0)
        case .down: (1, 0)
        case .upLeft: (-1, -1)
        case .upRight: (-1, 1)
        case .downLeft: (1, -1)
        case .downRight: (1, 1)
        }
    }

    init(up: Bool?, right: Bool?) {
        switch (up, right) {
        case (true, true): self = .upRight
        case (true, false): self = .upLeft
        case (false, true): self = .downRight
        case (false, false): self = .downLeft
        case (true, nil): self = .up
        case (false, nil): self = .down
        case (nil, false): self = .left
        default: self = .right
        }
    }
}

struct Cell: Codable, Equatable {
    var uuid: String
    /// Last known name. Shown while the Space is closed, and used to put a re-created fullscreen Space back in its cell.
    var label: String
    /// Set when a desktop took the cell of a fullscreen app that was just closed: the app's name, so the cell goes back to it.
    var holdFor: String?
}

/// The grid is always just big enough for what's in it: it grows when a Space is dropped past an edge, and empty edges go away.
/// Which Space sits in which grid cell. An empty cell, or a cell whose Space no longer exists, is a wall.
struct Layout: Codable, Equatable {
    static let maxSide = 5
    var rows = 1
    var cols = 1
    var cells: [Cell?] = [nil]

    func index(of uuid: String) -> Int? { cells.firstIndex { $0?.uuid == uuid } }

    /// The adjacent cell in `dir` if it holds a live Space; nil means the move is blocked.
    func neighbor(of i: Int, _ dir: Direction, live: Set<String>) -> Int? {
        let r = i / cols + dir.delta.dr, c = i % cols + dir.delta.dc
        guard (0..<rows).contains(r), (0..<cols).contains(c) else { return nil }
        let j = r * cols + c
        guard let cell = cells[j], live.contains(cell.uuid) else { return nil }
        return j
    }

    /// Moves a Space to a row and column, which may be one past an edge: that adds a row or column there.
    /// Dragging cell to cell swaps; dropping from the tray sends the occupant back to the tray.
    mutating func place(_ cell: Cell, row: Int, col: Int) {
        guard canPlace(row: row, col: col) else { return }
        reframe(rows: min(row, 0)..<max(row + 1, rows), cols: min(col, 0)..<max(col + 1, cols))
        let i = max(row, 0) * cols + max(col, 0)
        let displaced = cells[i]
        if let from = index(of: cell.uuid) { cells[from] = displaced }
        cells[i] = cell
        trim()
    }

    func canPlace(row: Int, col: Int) -> Bool {
        let fits = { (i: Int, n: Int) in (0..<n).contains(i) || ((i == -1 || i == n) && n < Self.maxSide) }
        return fits(row, rows) && fits(col, cols)
    }

    mutating func remove(_ uuid: String) {
        if let i = index(of: uuid) { cells[i] = nil }
        trim()
    }

    /// Drops empty rows and columns at the edges. Empty ones in the middle stay: they're walls.
    mutating func trim() {
        let used = cells.indices.filter { cells[$0] != nil }
        let r = used.map { $0 / cols }, c = used.map { $0 % cols }
        reframe(rows: (r.min() ?? 0)..<(r.max() ?? 0) + 1, cols: (c.min() ?? 0)..<(c.max() ?? 0) + 1)
    }

    /// Makes the grid cover these rows and columns of the current one; new cells are empty.
    private mutating func reframe(rows newRows: Range<Int>, cols newCols: Range<Int>) {
        cells = newRows.flatMap { r in
            newCols.map { c in (0..<rows).contains(r) && (0..<cols).contains(c) ? cells[r * cols + c] : nil }
        }
        (rows, cols) = (newRows.count, newCols.count)
    }

    /// Keeps cells in step with the Spaces that exist:
    /// - refreshes labels of live Spaces (never with the placeholder name);
    /// - puts a fullscreen Space that came back with a new uuid into its old cell, matched by app name;
    /// - puts the desktop you're on into the cell of a fullscreen app closed a moment ago (that's where its window lands
    ///   when you unfullscreen), and hands the cell back when that app goes fullscreen again.
    // ponytail: matches by app name only, so two closed fullscreen windows of one app can swap cells.
    mutating func sync(with spaces: [Space], recentlyClosed: Set<String> = [], current: String? = nil) {
        let live = Set(spaces.map(\.uuid))
        for s in spaces {
            if let i = index(of: s.uuid), s.label != Space.unnamed { cells[i]?.label = s.label }
        }
        for s in spaces where s.fullscreen && s.label != Space.unnamed && index(of: s.uuid) == nil {
            let i = cells.firstIndex { $0?.holdFor == s.label || $0?.holdFor == Space.unnamed }
                ?? cells.firstIndex { c in c.map { !live.contains($0.uuid) && ($0.label == s.label || $0.label == Space.unnamed) } ?? false }
            if let i { cells[i] = Cell(uuid: s.uuid, label: s.label) }
        }
        for s in spaces where !s.fullscreen && index(of: s.uuid) == nil && s.uuid == current {
            if let i = cells.firstIndex(where: { c in c.map { recentlyClosed.contains($0.uuid) && !live.contains($0.uuid) } ?? false }) {
                cells[i] = Cell(uuid: s.uuid, label: s.label, holdFor: cells[i]?.label)
            }
        }
    }

    static func load() -> Layout {
        guard var l = UserDefaults.standard.data(forKey: "layout").flatMap({ try? JSONDecoder().decode(Layout.self, from: $0) }),
              l.rows > 0, l.cols > 0, l.cells.count == l.rows * l.cols else { return Layout() }
        l.trim() // grids saved when the size was set by hand can have empty edges
        return l
    }

    func save() { UserDefaults.standard.set(try? JSONEncoder().encode(self), forKey: "layout") }
}

/// Run with `SpaceGrid --self-test`.
func layoutSelfTest() {
    let a = Cell(uuid: "a", label: "A"), b = Cell(uuid: "b", label: "B"), c = Cell(uuid: "c", label: "Code")
    var g = Layout(rows: 3, cols: 3, cells: Array(repeating: nil, count: 9))
    // a b .
    // . c .
    // . . .
    g.cells[0] = a; g.cells[1] = b; g.cells[4] = c
    let live: Set = ["a", "b", "c"]
    precondition(g.neighbor(of: 0, .right, live: live) == 1)
    precondition(g.neighbor(of: 1, .right, live: live) == nil, "empty cell is a wall")
    precondition(g.neighbor(of: 1, .down, live: live) == 4)
    precondition(g.neighbor(of: 0, .up, live: live) == nil, "grid edge")
    precondition(g.neighbor(of: 0, .left, live: live) == nil, "grid edge")
    precondition(g.neighbor(of: 4, .left, live: live) == nil)
    precondition(g.neighbor(of: 1, .down, live: ["a", "b"]) == nil, "closed Space is a wall")
    precondition(g.neighbor(of: 0, .downRight, live: live) == 4, "diagonal")
    precondition(g.neighbor(of: 4, .upLeft, live: live) == 0, "diagonal")
    precondition(g.neighbor(of: 4, .upRight, live: live) == nil, "diagonal into empty cell")
    precondition(g.neighbor(of: 1, .upRight, live: live) == nil, "diagonal off the edge")

    var swap = g
    swap.place(a, row: 1, col: 1)
    precondition(swap.cells == [c, b, nil, a] && swap.cols == 2, "cell to cell swaps, empty edges go away")
    let d = Cell(uuid: "d", label: "D")
    var fromTray = g
    fromTray.place(d, row: 0, col: 1)
    precondition(fromTray.cells[1] == d && fromTray.index(of: "b") == nil, "occupant goes back to tray")

    var grow = Layout()
    grow.place(a, row: 0, col: 0)
    precondition(grow == Layout(rows: 1, cols: 1, cells: [a]), "first Space fills the single cell")
    grow.place(b, row: 0, col: 1)
    precondition(grow == Layout(rows: 1, cols: 2, cells: [a, b]), "grows right")
    grow.place(c, row: -1, col: -1)
    precondition(grow == Layout(rows: 2, cols: 3, cells: [c, nil, nil, nil, a, b]), "grows up and left at a corner")
    grow.place(c, row: 2, col: 2)
    precondition(grow == Layout(rows: 2, cols: 2, cells: [a, b, nil, c]), "leaving an edge shrinks it")
    grow.remove("a"); grow.remove("b"); grow.remove("c")
    precondition(grow == Layout(), "back to one empty cell")
    let full = Layout(rows: 1, cols: 5, cells: [a, b, c, d, a])
    precondition(!full.canPlace(row: 0, col: 5) && !full.canPlace(row: 0, col: -1) && full.canPlace(row: 1, col: 0), "at most 5 wide")

    var reopened = g
    reopened.sync(with: [Space(id: 1, uuid: "a", fullscreen: false, label: "A", detail: ""),
                         Space(id: 2, uuid: "b", fullscreen: false, label: "B", detail: ""),
                         Space(id: 3, uuid: "c2", fullscreen: true, label: "Code", detail: "")])
    precondition(reopened.cells[4]?.uuid == "c2", "re-created fullscreen Space returns to its cell")

    // Unfullscreen: a new desktop takes the cell; fullscreen again: the app gets it back.
    let desk = Space(id: 4, uuid: "d1", fullscreen: false, label: "Desktop 2", detail: "")
    let base = [Space(id: 1, uuid: "a", fullscreen: false, label: "A", detail: ""), Space(id: 2, uuid: "b", fullscreen: false, label: "B", detail: "")]
    var held = g
    held.sync(with: base + [desk], recentlyClosed: ["c"], current: "d1")
    precondition(held.cells[4]?.uuid == "d1" && held.cells[4]?.holdFor == "Code", "new desktop takes the closed fullscreen cell")
    held.sync(with: base + [desk, Space(id: 5, uuid: "c3", fullscreen: true, label: "Code", detail: "")])
    precondition(held.cells[4]?.uuid == "c3" && held.index(of: "d1") == nil, "fullscreen app takes its cell back")
    var unnamed = g
    unnamed.cells[4] = Cell(uuid: "c", label: Space.unnamed)
    unnamed.sync(with: base + [Space(id: 6, uuid: "c4", fullscreen: true, label: "Code", detail: "")])
    precondition(unnamed.cells[4]?.uuid == "c4", "a cell saved without an app name still matches")
    // classifySwipe: natural horizontal scrolling (flipX), fingers-up = up (no flipY)
    let cls = { (dx: Double, dy: Double, axis: Direction) in classifySwipe(CGVector(dx: dx, dy: dy), axis: axis, flipX: true, flipY: false) }
    precondition(cls(-0.2, 0.01, .right) == .right, "straight swipe keeps the Dock's direction")
    precondition(cls(-0.15, 0.15, .right) == .upRight, "fingers up-left = up-right with natural scrolling")
    precondition(cls(0.12, -0.15, .down) == .downLeft)
    precondition(cls(0.01, 0.01, .up) == .up, "too little travel: trust the Dock")
    print("self-test ok")
}
