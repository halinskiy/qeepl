import AppKit
import SwiftTerm

/// Letters typed into a copy of the other Mac's terminal show at once, as in
/// mosh (29.11): the host echoes each one a round trip later, and typing felt
/// laggy. A guess is drawn at the terminal's cursor and dropped as soon as
/// the host's screen shows the same letters before its cursor, or when no
/// confirmation came in about two round trips (`giveUpAfter`). Pastes,
/// control keys and wide characters are never guessed.
@MainActor
final class LocalEcho {
    private unowned let terminal: TerminalView
    let view = LocalEchoView()
    private(set) var pending: [Character] = []
    /// Where the first letter still unconfirmed goes: the cursor's cell when
    /// typing began, moved on by the letters the host has shown since.
    private var anchor: (row: Int, col: Int)?
    private var clearWork: DispatchWorkItem?
    /// A second, or longer when the link is slower: over a relay the host
    /// answered after 2 s, and the guess was gone a second before the letters came.
    static var giveUpAfter: TimeInterval { patience(roundTrip: RemoteClient.shared.roundTrip) }
    static func patience(roundTrip: TimeInterval?) -> TimeInterval {
        min(6, max(1, (roundTrip ?? 0) * 2 + 0.5))
    }
    /// The terminal's cursor cell (row from the top, column): SwiftTerm's
    /// caret view, which the terminal moves when it draws.
    lazy var cursor: () -> (row: Int, col: Int)? = { [unowned self] in self.cursorCell() }

    init(terminal: TerminalView, in host: NSView) {
        self.terminal = terminal
        view.isHidden = true
        host.addSubview(view, positioned: .above, relativeTo: terminal)
    }

    /// Keys the person typed here, on their way to the host.
    func typed(_ data: ArraySlice<UInt8>) {
        if data.count == 1, data.first == 0x7F || data.first == 0x08 {
            if !pending.isEmpty { pending.removeLast() } else { reset() }
            return draw()
        }
        guard data.count <= 32, !data.contains(where: { $0 < 0x20 || $0 == 0x7F }),
              let text = String(bytes: data, encoding: .utf8),
              text.allSatisfy(Self.isNarrow) else { return reset() }
        if pending.isEmpty {
            guard let cell = cursor() else { return }
            anchor = cell
        }
        pending.append(contentsOf: text)
        scheduleGiveUp()
        draw()
    }

    /// The host's output arrived: the letters it now shows where the guess
    /// stood are real, the rest stays a guess. Read off the row itself: the
    /// caret view moves only when the terminal next draws.
    func hostOutput() {
        guard !pending.isEmpty, var anchor else { return }
        let line = Array(terminal.visibleRowsText(anchor.row..<(anchor.row + 1)).first ?? "")
        var k = 0
        while k < pending.count, anchor.col + k < line.count, line[anchor.col + k] == pending[k] { k += 1 }
        guard k > 0 else { return draw() }
        pending.removeFirst(k)
        anchor.col += k
        self.anchor = anchor
        if pending.isEmpty { clearWork?.cancel() }
        draw()
    }

    func reset() {
        pending = []
        anchor = nil
        clearWork?.cancel()
        draw()
    }

    /// Letters one cell wide: Latin, Cyrillic, digits and punctuation.
    static func isNarrow(_ c: Character) -> Bool {
        c.unicodeScalars.allSatisfy { $0.value >= 0x20 && $0.value < 0x1100 }
    }

    private func scheduleGiveUp() {
        clearWork?.cancel()
        let work = DispatchWorkItem { [weak self] in self?.reset() }
        clearWork = work
        DispatchQueue.main.asyncAfter(deadline: .now() + Self.giveUpAfter, execute: work)
    }

    /// SwiftTerm's caret view sits on the cursor's cell.
    private var caret: NSView? {
        terminal.subviews.first { String(describing: type(of: $0)) == "CaretView" }
    }

    private func cursorCell() -> (row: Int, col: Int)? {
        // On the GPU SwiftTerm draws the cursor itself and leaves its caret view behind.
        if terminal.isUsingMetalRenderer {
            let c = terminal.terminalStateSnapshot().cursor
            return (c.row, c.col)
        }
        guard let caret, caret.frame.width > 0, caret.frame.height > 0 else { return nil }
        let w = caret.frame.width, h = caret.frame.height
        let col = Int((caret.frame.minX / w).rounded())
        let row = Int(((terminal.bounds.height - caret.frame.maxY) / h).rounded())
        return (row, col)
    }

    /// The guess where its letters go, in the terminal's own font and colours.
    func draw() {
        guard !pending.isEmpty, let anchor, let host = view.superview, terminal.isUsingMetalRenderer || caret != nil else {
            view.isHidden = true
            return
        }
        let cell = terminal.isUsingMetalRenderer ? TerminalCell.size(terminal)
            : caret.map { $0.frame.height > 0 ? $0.frame.size : NSSize(width: 8, height: 16) } ?? TerminalCell.size(terminal)
        let at = NSRect(x: CGFloat(anchor.col) * cell.width, y: terminal.bounds.height - CGFloat(anchor.row + 1) * cell.height,
                        width: cell.width * CGFloat(pending.count + 1), height: cell.height)
        let rect = terminal.convert(at, to: host)
        view.frame = rect
        view.letters = pending
        view.cell = NSSize(width: rect.width / CGFloat(pending.count + 1), height: rect.height)
        view.font = terminal.font
        view.ink = terminal.nativeForegroundColor
        view.paper = terminal.nativeBackgroundColor
        view.isHidden = false
        view.needsDisplay = true
    }
}

/// The guessed letters and a cursor after them.
final class LocalEchoView: NSView {
    var letters: [Character] = []
    var cell = NSSize(width: 8, height: 16)
    var font = NSFont.monospacedSystemFont(ofSize: 13, weight: .regular)
    var ink = Palette.ink
    var paper = Palette.shade

    override var isFlipped: Bool { true }
    override func hitTest(_ point: NSPoint) -> NSView? { nil }

    override func draw(_ dirtyRect: NSRect) {
        paper.setFill()
        bounds.fill()
        let attrs: [NSAttributedString.Key: Any] = [.font: font, .foregroundColor: ink]
        let baseline = (cell.height - (font.ascender - font.descender)) / 2
        for (i, c) in letters.enumerated() {
            NSAttributedString(string: String(c), attributes: attrs)
                .draw(at: NSPoint(x: CGFloat(i) * cell.width, y: baseline))
        }
        // The cursor moves on with the letters.
        ink.withAlphaComponent(0.85).setFill()
        NSRect(x: CGFloat(letters.count) * cell.width, y: 0, width: cell.width, height: cell.height).fill()
    }
}
