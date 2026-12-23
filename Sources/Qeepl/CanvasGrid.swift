import AppKit

/// The canvas is a grid (0.4.21, WGrid-style): every window covers whole
/// cells, one gap apart. A cell is the classic terminal (760x520); notes
/// take one cell, PDFs one by two, web pages two by two. Windows only ever
/// land in cells: spawned next to other windows, snapped on drop (dropping
/// onto another window swaps the two), resized by whole cells.
enum CanvasGrid {
    static let cell = NSSize(width: 760, height: 520)
    static let gapChoices: [CGFloat] = [0, 4, 8, 16]
    private static let gapKey = "GridGap"

    /// The gap the person chose (Settings > Window Gap).
    static var chosenGap: CGFloat {
        guard let v = UserDefaults.standard.object(forKey: gapKey) as? Double else { return 4 }
        return CGFloat(v)
    }

    /// Room for the lines between windows in Nodes mode (0.4.480).
    static let nodeGap: CGFloat = 64

    /// Space between neighbouring windows: the chosen gap, widened in Nodes
    /// mode. Setting it sets the chosen gap.
    static var gap: CGFloat {
        get { DockMode.isNodes ? max(chosenGap, nodeGap) : chosenGap }
        set { UserDefaults.standard.set(Double(newValue), forKey: gapKey) }
    }

    static var pitch: NSSize { NSSize(width: cell.width + gap, height: cell.height + gap) }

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

    /// Cells a frame of this size covers (at least one each way).
    static func span(of size: NSSize, gap g: CGFloat = gap) -> (cols: Int, rows: Int) {
        let px = cell.width + g, py = cell.height + g
        return (max(1, Int(((size.width + g) / px).rounded())),
                max(1, Int(((size.height + g) / py).rounded())))
    }

    /// The slot closest to a free-form frame, keeping its span.
    static func slot(nearest f: NSRect, span: (cols: Int, rows: Int)? = nil,
                     gap g: CGFloat = gap) -> Slot {
        let sp = span ?? self.span(of: f.size, gap: g)
        let px = cell.width + g, py = cell.height + g
        return Slot(col: Int((f.minX / px).rounded()), row: Int((f.minY / py).rounded()),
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
