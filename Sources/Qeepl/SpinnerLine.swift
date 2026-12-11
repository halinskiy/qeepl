import AppKit
import SwiftTerm

/// Claude's working line ("✻ Discombobulating… (18s · ↓ 1.2k tokens ·
/// thought for 2s)") kept to one row. In a narrow window Claude wraps it onto
/// a second row (every tool call, while its hooks run, adds "running
/// PostToolUse hooks…"), and the line jumped a row up and back each time
/// (10.12). Over the rows of a wrapped line this view draws the same cells,
/// in Claude's colours, on the lowest row, where the line stands unwrapped,
/// and ends it with "…" where the row ends.
final class SpinnerLineView: NSView {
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

    override func hitTest(_ point: NSPoint) -> NSView? { nil }

    override func draw(_ dirtyRect: NSRect) {
        background.setFill()
        bounds.fill()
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
