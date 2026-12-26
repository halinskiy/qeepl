import AppKit

/// The canvas is a grid (0.4.21, WGrid-style): every window covers whole
/// cells, one gap apart. A cell is the classic terminal (760x520); notes
/// take one cell, PDFs one by two, web pages two by two. Windows only ever
/// land in cells: spawned next to other windows, snapped on drop (dropping
/// onto another window swaps the two), resized by whole cells.
enum CanvasGrid {
    static let cell = NSSize(width: 760, height: 520)
    static let gapChoices: [CGFloat] = [0, 4, 8, 16]
    /// Window Gap's range in Settings (points).
    static let gapRange: ClosedRange<CGFloat> = 0...16
    private static let gapKey = "GridGap"

    /// A gap from outside (the other Mac): finite and within Window Gap's range.
    static func clampGap(_ g: CGFloat) -> CGFloat? {
        guard g.isFinite else { return nil }
        return min(max(g.rounded(), gapRange.lowerBound), gapRange.upperBound)
    }

    // The gap is read for every frame and slot (it is their default
    // argument; a free-cell search reads it thousands of times): kept in
    // memory, read again after any change to the settings (26.12).
    private static let chosenSetting = CachedDefault<CGFloat> {
        guard let v = UserDefaults.standard.object(forKey: gapKey) as? Double else { return 4 }
        return CGFloat(v)
    }
    private static let nodeSetting = CachedDefault<CGFloat> {
        guard let v = UserDefaults.standard.object(forKey: nodeGapKey) as? Double else { return defaultNodeGap }
        return clampNodeGap(CGFloat(v))
    }

    /// The gap the person chose (Settings > Window Gap).
    static var chosenGap: CGFloat { chosenSetting.value }

    /// Room for the lines between windows in Nodes mode (0.4.480): 64 until
    /// the person moves Window Gap in Nodes (0.4.514; before, the slider
    /// set only the Default gap, which Nodes never used). 40…88 from
    /// 0.4.516, 64 in the middle (Kostya 25.12); under 40 the unlink knob
    /// (34 pt) would lie on the windows.
    static let nodeGapRange: ClosedRange<CGFloat> = 40...88
    static let defaultNodeGap: CGFloat = 64
    private static let nodeGapKey = "NodeGap"

    static var nodeGap: CGFloat {
        get { nodeSetting.value }
        set {
            UserDefaults.standard.set(Double(clampNodeGap(newValue)), forKey: nodeGapKey)
            nodeSetting.forget()
        }
    }

    static func clampNodeGap(_ g: CGFloat) -> CGFloat {
        guard g.isFinite else { return defaultNodeGap }
        return min(max(g.rounded(), nodeGapRange.lowerBound), nodeGapRange.upperBound)
    }

    /// Space between neighbouring windows: the chosen gap, or in Nodes mode
    /// the Nodes gap. Setting it sets the chosen gap (Default).
    static var gap: CGFloat {
        get { DockMode.isNodes ? max(chosenGap, nodeGap) : chosenGap }
        set {
            UserDefaults.standard.set(Double(newValue), forKey: gapKey)
            chosenSetting.forget()
        }
    }

    static var pitch: NSSize { NSSize(width: cell.width + gap, height: cell.height + gap) }

    /// A frame placed at the gap `from`, on the same cells at the gap `to`;
    /// a frame off the cells (in the hand) keeps its offset from them.
    /// A frame or gap that is not a number (from the other Mac) is left as
    /// it is: its caller's `sanitizedFrame` takes care of it.
    static func regapped(_ f: NSRect, from: CGFloat, to: CGFloat = gap) -> NSRect {
        guard from != to, from >= 0, from.isFinite,
              [f.minX, f.minY, f.width, f.height].allSatisfy(\.isFinite) else { return f }
        let s = slot(nearest: f, gap: from)
        let a = frame(s, gap: from), b = frame(s, gap: to)
        return NSRect(x: b.minX + f.minX - a.minX, y: b.minY + f.minY - a.minY,
                      width: b.width + f.width - a.width, height: b.height + f.height - a.height)
    }

    /// The other Mac's frame of a window at the gap here (0.4.523). Its
    /// frame messages say the gap they were placed at (`gap`): while Window
    /// Gap is dragged they come a step or two late, and 200 000 pt from the
    /// origin a point of gap is a few hundred points, so its windows flew
    /// off a cell or two at every step. Older Macs send no gap.
    static func peerFrame(_ f: NSRect, _ msg: [String: Any]) -> NSRect {
        guard let g = (msg["gap"] as? NSNumber).map({ CGFloat($0.doubleValue) }) else { return f }
        return regapped(f, from: g)
    }

    struct Slot: Hashable {
        var col: Int
        var row: Int
        var cols: Int
        var rows: Int
    }

    static func frame(_ s: Slot, gap g: CGFloat = gap) -> NSRect {
        let px = cell.width + g, py = cell.height + g
        return NSRect(x: CGFloat(s.col) * px, y: CGFloat(s.row) * py,
                      width: CGFloat(s.cols) * px - g, height: CGFloat(s.rows) * py - g)
    }

    /// Cells across the world, with room to spare: no real frame is further.
    private static let cellLimit = (CanvasViewController.worldSize / min(cell.width, cell.height)).rounded(.up) + 1

    /// A count of cells as an `Int`. A number from the other Mac (1e300,
    /// infinity, NaN) trapped in `Int(…)` and ended Qeepl (26.12 re-review):
    /// held to the world, NaN as 0.
    private static func cells(_ v: CGFloat) -> Int {
        guard v.isFinite else { return 0 }
        return Int(min(max(v.rounded(), -cellLimit), cellLimit))
    }

    /// Cells a frame of this size covers (at least one each way).
    static func span(of size: NSSize, gap g: CGFloat = gap) -> (cols: Int, rows: Int) {
        let px = cell.width + g, py = cell.height + g
        return (max(1, cells((size.width + g) / px)),
                max(1, cells((size.height + g) / py)))
    }

    /// The slot closest to a free-form frame, keeping its span.
    static func slot(nearest f: NSRect, span: (cols: Int, rows: Int)? = nil,
                     gap g: CGFloat = gap) -> Slot {
        let sp = span ?? self.span(of: f.size, gap: g)
        let px = cell.width + g, py = cell.height + g
        return Slot(col: cells(f.minX / px), row: cells(f.minY / py),
                    cols: sp.cols, rows: sp.rows)
    }

    /// Default span of a new window.
    static func span(for kind: PaneKind) -> (cols: Int, rows: Int) {
        switch kind {
        case .terminal, .remote, .note: return (1, 1)
        }
    }

    static func size(for kind: PaneKind) -> NSSize {
        let sp = span(for: kind)
        return frame(Slot(col: 0, row: 0, cols: sp.cols, rows: sp.rows)).size
    }

    /// True when `s` overlaps none of `taken` (cell rectangles).
    static func isFree(_ s: Slot, taken: [Slot]) -> Bool {
        guard s.col >= 0, s.row >= 0,
              frame(s).maxX <= CanvasViewController.worldSize,
              frame(s).maxY <= CanvasViewController.worldSize else { return false }
        return !taken.contains { overlaps($0, s) }
    }

    static func overlaps(_ a: Slot, _ b: Slot) -> Bool {
        a.col < b.col + b.cols && b.col < a.col + a.cols
            && a.row < b.row + b.rows && b.row < a.row + a.rows
    }

    /// The free slot of this span nearest to `target` (ring search).
    static func nearestFree(to target: Slot, taken: [Slot]) -> Slot {
        if isFree(target, taken: taken) { return target }
        for radius in 1...400 {
            var best: Slot?
            var bestDist = Int.max
            for dc in -radius...radius {
                for dr in -radius...radius where max(abs(dc), abs(dr)) == radius {
                    var s = target
                    s.col += dc
                    s.row += dr
                    let d = dc * dc + dr * dr
                    if d < bestDist, isFree(s, taken: taken) {
                        best = s
                        bestDist = d
                    }
                }
            }
            if let best { return best }
        }
        return target
    }
}

/// A setting read very often, kept in memory: read from UserDefaults once,
/// and again after any change to them in this process. Their change notice
/// comes at once, on the writing thread, so a write from anywhere (Settings,
/// a profile, a test writing UserDefaults itself) is seen by the next read.
final class CachedDefault<Value> {
    private let read: () -> Value
    private let lock = NSLock()
    private var cached: Value?
    private var generation = 0
    private var observer: NSObjectProtocol?

    init(_ read: @escaping () -> Value) {
        self.read = read
        observer = NotificationCenter.default.addObserver(forName: UserDefaults.didChangeNotification,
                                                          object: nil, queue: nil) { [weak self] _ in self?.forget() }
    }

    var value: Value {
        lock.lock()
        if let v = cached { lock.unlock(); return v }
        let g = generation
        lock.unlock()
        let v = read()
        lock.lock()
        // A change while it was read: the next read reads again.
        if generation == g { cached = v }
        lock.unlock()
        return v
    }

    func forget() {
        lock.lock()
        cached = nil
        generation &+= 1
        lock.unlock()
    }
}
