import AppKit
import SwiftTerm

/// Claude's working line ("✻ Discombobulating… (18s · ↓ 1.2k tokens ·
/// thought for 2s)") kept to one row. In a narrow window Claude wraps it onto
/// a second row (every tool call, while its hooks run, adds "running
/// PostToolUse hooks…"), and the line jumped a row up and back each time
/// (10.12). Over the rows of a wrapped line this view draws the same cells,
/// in Claude's colours, on the lowest row, where the line stands unwrapped,
/// and ends it with "…" where the row ends.
///
/// Its words are selected here (0.4.445): the terminal under it selected its
/// own two rows, and the highlight stayed under this view, so "Waiting for
/// API response" looked like a line that cannot be selected.
final class SpinnerLineView: NSView, CursorProviding {
    struct Cell: Equatable {
        var text: String
        var color: NSColor
        var bold: Bool
    }

    var cells: [Cell] = [] { didSet { if cells != oldValue { needsDisplay = true } } }
    var background = Palette.shade { didSet { if background != oldValue { needsDisplay = true } } }
    var font = NSFont.monospacedSystemFont(ofSize: 13, weight: .regular) { didSet { if font != oldValue { needsDisplay = true } } }
    var cellWidth: CGFloat = 8 { didSet { if cellWidth != oldValue { needsDisplay = true } } }
    var cellHeight: CGFloat = 16 { didSet { if cellHeight != oldValue { needsDisplay = true } } }

    /// The terminal the line belongs to: it keeps the keyboard and gets the
    /// wheel and the right click. Without it the view lets the mouse through.
    weak var terminal: TerminalView?
    /// The whole line, with what "…" stands for.
    private var whole: [Cell] = []
    /// The cells picked with the mouse, and their words when the mouse let go
    /// (the line's clock goes on under the selection).
    private(set) var picked: ClosedRange<Int>? { didSet { if picked != oldValue { needsDisplay = true } } }
    private(set) var pickedWords: String?
    private var pressed: Int?
    /// What a double click took: a drag from there goes on by whole words.
    private var seed: ClosedRange<Int>?
    /// Words were just picked here: a selection elsewhere in the window goes.
    var onSelected: (() -> Void)?

    func show(_ rows: [[Cell]], columns: Int) {
        whole = Self.joined(rows, columns: .max)
        cells = Self.joined(rows, columns: columns)
    }

    func deselect() {
        picked = nil
        pickedWords = nil
        pressed = nil
        seed = nil
    }

    /// The word a cell is part of; a space is a cell of its own.
    private func word(at i: Int) -> ClosedRange<Int> {
        guard cells.indices.contains(i), cells[i].text != " " else { return i...i }
        var from = i, to = i
        while from > 0, cells[from - 1].text != " " { from -= 1 }
        while to < cells.count - 1, cells[to + 1].text != " " { to += 1 }
        return from...to
    }

    /// The words of these cells; through the closing "…", all it stands for.
    func words(_ range: ClosedRange<Int>) -> String {
        guard range.lowerBound < cells.count else { return "" }
        let toEnd = range.upperBound >= cells.count - 1
        let end = toEnd ? whole.count : range.upperBound + 1
        guard range.lowerBound < end, end <= whole.count else { return "" }
        return whole[range.lowerBound..<end].map(\.text).joined().trimmingCharacters(in: .whitespaces)
    }

    private func cell(_ event: NSEvent) -> Int {
        let x = convert(event.locationInWindow, from: nil).x
        return min(max(0, Int((x / max(1, cellWidth)).rounded(.down))), max(0, cells.count - 1))
    }

    override func hitTest(_ point: NSPoint) -> NSView? {
        terminal == nil || cells.isEmpty ? nil : super.hitTest(point)
    }

    func cursor(atWindowPoint point: NSPoint) -> NSCursor? { terminal == nil ? nil : .iBeam }

    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }

    override func mouseDown(with event: NSEvent) {
        enclosingCanvasWindow?.pressedInside()
        deselect()
        if let terminal { window?.makeFirstResponder(terminal) }
        onSelected?()
        pressed = cell(event)
        // A double click takes the word, a triple one the line.
        if event.clickCount >= 3 {
            picked = 0...max(0, cells.count - 1)
            seed = picked
        } else if event.clickCount == 2, let at = pressed {
            seed = word(at: at)
            picked = cells[at].text == " " ? nil : seed
        }
        pickedWords = picked.map(words)
    }

    override func mouseDragged(with event: NSEvent) {
        guard let start = pressed else { return }
        let now = cell(event)
        if let seed {
            let end = word(at: now)
            picked = min(seed.lowerBound, end.lowerBound)...max(seed.upperBound, end.upperBound)
        } else {
            picked = min(start, now)...max(start, now)
        }
        pickedWords = picked.map(words)
    }

    override func rightMouseDown(with event: NSEvent) { terminal?.rightMouseDown(with: event) }
    override func rightMouseUp(with event: NSEvent) { terminal?.rightMouseUp(with: event) }
    override func scrollWheel(with event: NSEvent) { terminal?.scrollWheel(with: event) }

    override func draw(_ dirtyRect: NSRect) {
        background.setFill()
        bounds.fill()
        if let picked, picked.lowerBound < cells.count {
            let last = min(picked.upperBound, cells.count - 1)
            Palette.selection(light: false).withAlphaComponent(0.85).setFill()
            NSRect(x: CGFloat(picked.lowerBound) * cellWidth, y: 0, width: CGFloat(last - picked.lowerBound + 1) * cellWidth,
                   height: cellHeight).fill()
        }
        let bold = NSFontManager.shared.convert(font, toHaveTrait: .boldFontMask)
        // The baseline where SwiftTerm puts it: the descent over the row's bottom.
        let baseline = ceil(-font.descender)
        for (i, cell) in cells.enumerated() where !cell.text.trimmingCharacters(in: .whitespaces).isEmpty {
            let s = NSAttributedString(string: cell.text, attributes: [.font: cell.bold ? bold : font, .foregroundColor: cell.color])
            s.draw(at: NSPoint(x: CGFloat(i) * cellWidth, y: baseline + font.descender))
        }
    }

    /// The line's cells, row after row, as one row of at most `columns`: the
    /// spaces where Claude broke it become one (none after "(" and before
    /// ")": Claude breaks "(running …" right after the bracket), and a line
    /// still too long ends with "…" in the colour of its last letter.
    static func joined(_ rows: [[Cell]], columns: Int) -> [Cell] {
        var out: [Cell] = []
        for row in rows {
            let blank = { (c: Cell) in c.text.trimmingCharacters(in: .whitespaces).isEmpty }
            guard let last = row.lastIndex(where: { !blank($0) }) else { continue }
            let first = out.isEmpty ? 0 : (row.firstIndex(where: { !blank($0) }) ?? 0)
            if let tail = out.last, tail.text != "(", row[first].text != ")" {
                out.append(Cell(text: " ", color: tail.color, bold: false))
            }
            out += row[first...last]
        }
        guard columns > 1, out.count > columns else { return out }
        out = Array(out.prefix(columns - 1))
        // No "·" or space before the "…".
        while out.count > 1, let tail = out.last?.text.trimmingCharacters(in: .whitespaces), tail.isEmpty || tail == "·" {
            out.removeLast()
        }
        let ink = out.last?.color ?? .labelColor
        out.append(Cell(text: "…", color: ink, bold: false))
        return out
    }

    /// A row's cells as the terminal shows them, in the colours it draws.
    static func cells(of terminal: TerminalView, row: Int, look: TerminalLook) -> [Cell] {
        terminal.visibleRowCells(row).map { cell in
            var color = Self.color(cell.attribute.fg, terminal: terminal, look: look)
            if cell.attribute.style.contains(.dim) { color = color.withAlphaComponent(color.alphaComponent * 0.5) }
            return Cell(text: cell.text, color: color, bold: cell.attribute.style.contains(.bold))
        }
    }

    static func color(_ c: Attribute.Color, terminal: TerminalView, look: TerminalLook) -> NSColor {
        switch c {
        case .trueColor(let r, let g, let b):
            return NSColor(srgbRed: CGFloat(r) / 255, green: CGFloat(g) / 255, blue: CGFloat(b) / 255, alpha: 1) // color: data
        case .ansi256(let code):
            if Int(code) < look.palette.count {
                let p = look.palette[Int(code)]
                return NSColor(srgbRed: CGFloat(p.red) / 65535, green: CGFloat(p.green) / 65535, // color: data
                               blue: CGFloat(p.blue) / 65535, alpha: 1)
            }
            if code >= 232 {
                let v = CGFloat(8 + 10 * (Int(code) - 232)) / 255
                return NSColor(srgbRed: v, green: v, blue: v, alpha: 1) // color: data
            }
            let n = Int(code) - 16
            let step = { (i: Int) -> CGFloat in i == 0 ? 0 : CGFloat(55 + 40 * i) / 255 }
            return NSColor(srgbRed: step(n / 36), green: step(n / 6 % 6), blue: step(n % 6), alpha: 1) // color: data
        case .defaultColor:
            return terminal.nativeForegroundColor
        case .defaultInvertedColor:
            return terminal.nativeBackgroundColor
        }
    }
}
