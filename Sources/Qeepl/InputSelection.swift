import AppKit
import SwiftTerm

/// ⌘A and Shift+arrows select what is typed in Claude's box, and Backspace,
/// Delete or a new letter takes the selection out (29.11). Claude's box has
/// no selection of its own: Qeepl draws it over the terminal and deletes with
/// keys Claude knows. All of the box goes with Ctrl+K, Ctrl+U, Backspace and
/// Delete round by round (never Ctrl+C: a second one would quit Claude).
@MainActor
final class InputSelection {
    private unowned let terminal: TerminalView
    let view = InputSelectionView()
    var send: (Data) -> Void = { _ in }
    /// The whole box (⌘A): its rows, where each one's words start and end.
    private var box: [(row: Int, start: Int, end: Int, text: String)]?
    /// Shift+arrows: letters of Claude's text from the cursor, negative to its left.
    private var span = 0
    /// Where the cursor stood in Claude's text when Shift+arrows began, and the box then.
    private var anchor: (offset: Int, layout: BoxLayout)?

    /// "[Image #N]" in the box: orange under the pointer, a click opens it.
    let tags = InputTagView()

    /// What the box held before each ⌘Z, newest last: ⌘⇧Z puts it back.
    var redoTexts: [String] = []
    /// When the person last typed or undid here: ⌘Z goes to the box only
    /// when that is newer than the canvas's last step.
    var touchedAt = Date.distantPast
    /// A picture is put back by pasting its file's path, which only works
    /// where Claude runs: false for a terminal of the other Mac.
    var pastesFiles = true

    init(terminal: TerminalView, in host: NSView) {
        self.terminal = terminal
        view.isHidden = true
        host.addSubview(view, positioned: .above, relativeTo: terminal)
        tags.frame = host.bounds
        tags.autoresizingMask = [.width, .height]
        tags.owner = self
        host.addSubview(tags, positioned: .above, relativeTo: view)
    }

    // MARK: The mouse's selection in the box

    /// The real cursor: Claude keeps it at the caret of its box.
    private func cursor() -> (row: Int, col: Int)? {
        let c = terminal.terminalStateSnapshot().cursor
        return (c.row, c.col)
    }

    /// The mouse's words in the box: from a cell to a cell (`toCol` one past
    /// the last letter) and how many letters of Claude's text lie between,
    /// counting the space or line break where a row wraps.
    struct Picked: Equatable {
        var fromRow: Int, fromCol: Int, toRow: Int, toCol: Int, letters: Int
        /// All of the box, from its first letter to its last.
        var wholeBox = false
    }

    private func mouseSpan() -> Picked? {
        // SwiftTerm's own selection, or the words Qeepl holds after a redraw
        // of the row made SwiftTerm let go of it (`heldWords`).
        let held = (terminal as? PaneTerminalView)?.heldWords
        let screen = self.screen
        guard let picked = terminal.selectionActive ? terminal.getSelection() : held,
              let rows = Self.boxRows(screen), let cursor = cursor() else { return nil }
        return Self.picked(picked, screen: screen, box: rows, width: terminal.terminalDimensions.cols - 4, near: cursor)
    }

    /// Where the selected words stand in the box. On one row: the occurrence
    /// nearest the cursor. Over several rows (03.12: a drag over a long
    /// prompt was not taken out at all): the rows of the screen the words
    /// were taken from, cut to the box when the drag went past its edges.
    nonisolated static func picked(_ text: String, screen: [String], box rows: [(row: Int, start: Int, end: Int, text: String)],
                                   width: Int, near cursor: (row: Int, col: Int)) -> Picked? {
        guard let first = rows.first, let last = rows.last else { return nil }
        // Letters of Claude's text before each row: a row that is not full
        // wrapped at a space or ended at a line break, one letter either way
        // (the same reading as `joinRows`).
        var base: [Int] = [0]
        for r in rows.dropLast() { base.append(base[base.count - 1] + r.text.count + (r.text.count >= width ? 0 : 1)) }
        func offset(_ row: Int, _ col: Int) -> Int {
            let i = row - first.row
            return base[i] + min(max(col, rows[i].start), rows[i].end) - rows[i].start
        }
        func result(_ from: (row: Int, col: Int), _ to: (row: Int, col: Int)) -> Picked? {
            var a = from, b = to
            if a.row < first.row { a = (first.row, first.start) }
            if b.row > last.row { b = (last.row, last.end) }
            guard a.row <= b.row, a.row >= first.row, b.row <= last.row else { return nil }
            let letters = offset(b.row, b.col) - offset(a.row, a.col)
            guard letters > 0 else { return nil }
            let whole = offset(a.row, a.col) == 0 && offset(b.row, b.col) == offset(last.row, last.end)
            return Picked(fromRow: a.row, fromCol: max(a.col, rows[a.row - first.row].start),
                          toRow: b.row, toCol: min(b.col, rows[b.row - first.row].end), letters: letters, wholeBox: whole)
        }
        let pieces = text.trimmingCharacters(in: .newlines).replacingOccurrences(of: "\r\n", with: "\n").components(separatedBy: "\n")
        let full = rows.map { r in (r.row, r.start, String(Array(screen[r.row]).prefix(r.end))) }
        if pieces.count == 1 {
            guard let span = span(of: text, in: full, near: cursor) else { return nil }
            return result((span.row, span.from), (span.row, span.to))
        }
        func rtrim(_ s: String) -> [Character] {
            var c = Array(s)
            while let l = c.last, l == " " || l == "\u{A0}" { c.removeLast() }
            return c
        }
        let k = pieces.count - 1
        var best: (from: (row: Int, col: Int), to: (row: Int, col: Int), d: Int)?
        for top in 0..<max(0, screen.count - k) {
            let head = rtrim(screen[top]), p0 = rtrim(pieces[0])
            guard p0.count <= head.count, Array(head.suffix(p0.count)) == p0 else { continue }
            let middle = (1..<k).allSatisfy {
                rtrim(screen[top + $0]).drop { $0 == " " }.elementsEqual(rtrim(pieces[$0]).drop { $0 == " " })
            }
            guard middle else { continue }
            let tail = Array(screen[top + k]), pl = rtrim(pieces[k])
            let toCol: Int
            if pl.count <= tail.count, Array(tail.prefix(pl.count)) == pl {
                toCol = pl.count
            } else {
                // The drag began left of the row's own indent.
                let bare = Array(pl.drop { $0 == " " }), indent = tail.prefix { $0 == " " }.count
                guard indent + bare.count <= tail.count, Array(tail[indent..<(indent + bare.count)]) == bare else { continue }
                toCol = indent + bare.count
            }
            let d = abs(top + k - cursor.row)
            if best == nil || d < best!.d { best = ((top, head.count - p0.count), (top + k, toCol), d) }
        }
        return best.flatMap { result($0.from, $0.to) }
    }

    /// Where the selected words stand in the box: one row, the occurrence
    /// nearest the cursor, never Claude's "❯ " in front.
    nonisolated static func span(of picked: String, in rows: [(row: Int, start: Int, text: String)], near cursor: (row: Int, col: Int))
        -> (row: Int, from: Int, to: Int)? {
        let needle = Array(picked.trimmingCharacters(in: .newlines))
        guard !needle.isEmpty, !needle.contains("\n") else { return nil }
        var best: (row: Int, from: Int, to: Int, d: Int)?
        for line in rows {
            let full = Array(line.text)
            guard needle.count <= full.count else { continue }
            for i in 0...(full.count - needle.count) where full[i..<(i + needle.count)].elementsEqual(needle) {
                let from = max(i, line.start), to = i + needle.count
                guard to > from else { continue }
                let d = abs(line.row - cursor.row) * 10_000 + abs(to - cursor.col)
                if best == nil || d < best!.d { best = (line.row, from, to, d) }
            }
        }
        return best.map { ($0.row, $0.from, $0.to) }
    }

    /// From the cursor on the selection's row: to its end with arrows, then
    /// as many Backspaces as it has letters.
    nonisolated static func deletion(cursorCol: Int, span: (row: Int, from: Int, to: Int)) -> Data {
        deletion(cursorCol: cursorCol, toCol: span.to, letters: span.to - span.from)
    }

    /// From the cursor on the row where the selection ends: to its end with
    /// arrows, then a Backspace for each of its letters (Claude's Backspace
    /// goes over a wrap to the row above by itself).
    nonisolated static func deletion(cursorCol: Int, toCol: Int, letters: Int) -> Data {
        let move = toCol - cursorCol
        var bytes = Data(String(repeating: move > 0 ? "\u{1B}[C" : "\u{1B}[D", count: abs(move)).utf8)
        bytes += Data(repeating: 0x7F, count: letters)
        return bytes
    }

    private func deleteMouseSelection(_ span: Picked) {
        terminal.selectNone()
        (terminal as? PaneTerminalView)?.dropHeldSelection()
        guard let cursor = cursor(), let rows = Self.boxRows(screen), rows.contains(where: { $0.row == cursor.row }) else {
            return Log.info("simple", "mouse selection in the box: the cursor is not in it")
        }
        // The whole box goes the way ⌘A takes it out: with no counting.
        if span.wholeBox {
            box = rows
            deleteSelection()
            return clear()
        }
        if cursor.row == span.toRow {
            return send(Self.deletion(cursorCol: cursor.col, toCol: span.toCol, letters: span.letters))
        }
        // Another row of the box first (never past its first or last row, so
        // no history); the column there is known once Claude moved it.
        let up = span.toRow < cursor.row
        send(Data(String(repeating: up ? "\u{1B}[A" : "\u{1B}[B", count: abs(span.toRow - cursor.row)).utf8))
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.15) { [weak self] in
            guard let self, let now = self.cursor(), now.row == span.toRow else { return }
            self.send(Self.deletion(cursorCol: now.col, toCol: span.toCol, letters: span.letters))
        }
    }

    // MARK: A click in the box (30.11)

    /// A click on Claude's box puts its cursor there. Claude has no mouse of
    /// its own, so the cursor goes with arrows: Up or Down to the row first
    /// (between the box's own rows, never past them, so no history), then
    /// Left or Right once Claude has moved it. Past the end of a row is its end.
    @discardableResult
    func moveCursor(toRow row: Int, col: Int) -> Bool {
        guard let rows = Self.boxRows(screen), let line = rows.first(where: { $0.row == row }),
              let cursor = cursor(), Self.movable(rows, cursor: cursor) else { return false }
        let target = min(max(col, line.start), line.end)
        if cursor.row == row {
            if target != cursor.col { send(Self.arrows(target - cursor.col)) }
            return true
        }
        let up = row < cursor.row
        send(Data(String(repeating: up ? "\u{1B}[A" : "\u{1B}[B", count: abs(row - cursor.row)).utf8))
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.15) { [weak self] in
            guard let self, let now = self.cursor(), now.row == row, now.col != target else { return }
            self.send(Self.arrows(target - now.col))
        }
        return true
    }

    /// Whether a click on this row would move Claude's cursor.
    func canMoveCursor(toRow row: Int) -> Bool {
        guard let rows = Self.boxRows(screen), rows.contains(where: { $0.row == row }), let cursor = cursor() else { return false }
        return Self.movable(rows, cursor: cursor)
    }

    /// The cursor is in the box, and the box has words: the grey hint of an
    /// empty box is not text to move in.
    nonisolated static func movable(_ rows: [(row: Int, start: Int, end: Int, text: String)], cursor: (row: Int, col: Int)) -> Bool {
        guard rows.contains(where: { $0.row == cursor.row }) else { return false }
        return !(rows.count == 1 && cursor.col == rows[0].start && isHint(rows[0].text))
    }

    /// Right for a positive count, Left for a negative one.
    nonisolated static func arrows(_ count: Int) -> Data {
        Data(String(repeating: count > 0 ? "\u{1B}[C" : "\u{1B}[D", count: abs(count)).utf8)
    }

    // MARK: Pictures in the box

    nonisolated private static let tagPattern = try! NSRegularExpression(pattern: #"\[Image #(\d+)\]"#)
    /// The same across a wrap: Claude breaks "[Image #38]" at its space and
    /// the space goes, so the rows joined read "[Image#38]".
    nonisolated private static let wrappedTagPattern = try! NSRegularExpression(pattern: #"\[Image ?#(\d+)\]"#)

    /// The tags of the box's rows read as one text: each with its pieces, one
    /// per row it lies on (03.12: a tag wrapped onto the next row opened on
    /// neither half, and its picture was forgotten as no longer in the box).
    static func boxTags(_ box: [(row: Int, start: Int, end: Int, text: String)]) -> [(n: Int, pieces: [(text: String, row: Int, col: Int)])] {
        var chars: [Character] = []
        var places: [(row: Int, col: Int)] = []
        for line in box {
            var text = Array(line.text)
            while text.last == " " { text.removeLast() }
            for (i, ch) in text.enumerated() {
                chars.append(ch)
                places.append((line.row, line.start + i))
            }
        }
        let joined = String(chars)
        var out: [(Int, [(String, Int, Int)])] = []
        for m in wrappedTagPattern.matches(in: joined, range: NSRange(location: 0, length: (joined as NSString).length)) {
            guard let whole = Range(m.range, in: joined), let digits = Range(m.range(at: 1), in: joined), let n = Int(joined[digits]) else { continue }
            let lo = joined.distance(from: joined.startIndex, to: whole.lowerBound)
            let hi = joined.distance(from: joined.startIndex, to: whole.upperBound)
            var pieces: [(String, Int, Int)] = []
            for i in lo..<hi {
                if let last = pieces.last, last.1 == places[i].row {
                    pieces[pieces.count - 1].0.append(chars[i])
                } else {
                    pieces.append((String(chars[i]), places[i].row, places[i].col))
                }
            }
            out.append((n, pieces))
        }
        return out
    }

    struct PictureTag {
        let n: Int
        let text: String
        /// In the tag view, exactly over the tag's cells.
        let rect: NSRect
        /// The baseline of its letters there, and each letter's left edge.
        let baseline: CGFloat
        let columns: [CGFloat]
    }

    /// Where the tags are on the screen, read at most ten times a second
    /// (hit tests come in bursts); placed afresh on every call, so the
    /// ground stays under the letters while the terminal moves.
    private var tagCache: (at: CFTimeInterval, cells: [(n: Int, text: String, row: Int, col: Int)])?
    func pictureTags() -> [PictureTag] {
        let now = CACurrentMediaTime()
        let cells: [(n: Int, text: String, row: Int, col: Int)]
        if let c = tagCache, now - c.at < 0.1 { cells = c.cells } else {
            cells = readPictureTags()
            tagCache = (now, cells)
        }
        guard !terminal.isHidden, tags.superview != nil else { return [] }
        let cell = TerminalCell.size(terminal)
        let base = TerminalCell.baseline(terminal)
        return cells.map { t in
            let r = NSRect(x: CGFloat(t.col) * cell.width, y: terminal.bounds.height - CGFloat(t.row + 1) * cell.height,
                           width: CGFloat(t.text.count) * cell.width, height: cell.height)
            let inView = terminal.convert(r, to: tags)
            let columns = (0..<t.text.count).map { terminal.convert(NSPoint(x: r.minX + CGFloat($0) * cell.width, y: r.minY), to: tags).x }
            let baseline = terminal.convert(NSPoint(x: r.minX, y: r.minY + base), to: tags).y
            return PictureTag(n: t.n, text: t.text, rect: inView, baseline: baseline, columns: columns)
        }
    }

    /// Every piece of every tag; a wrapped tag gives one per row. Columns:
    /// letters before it, the box has no wide ones in front of a tag as a rule.
    private func readPictureTags() -> [(n: Int, text: String, row: Int, col: Int)] {
        guard !terminal.isHidden, let rows = Self.boxRows(screen) else { return [] }
        return Self.boxTags(rows).flatMap { tag in tag.pieces.map { (tag.n, $0.text, $0.row, $0.col) } }
    }

    /// The session asked at most every few seconds: it is looked up in the
    /// process table, and the screen is read several times a second.
    private var session: (at: CFTimeInterval, id: String?)?
    private func claudeSession() -> String? {
        let now = CACurrentMediaTime()
        if let s = session, now - s.at < 3 { return s.id }
        let id = (terminal as? PaneTerminalView)?.claudeSession?()
        session = (now, id)
        return id
    }

    /// Pictures pasted here go to the numbers Claude gave them: Claude's own
    /// file of the number first, else the pastes watched here, in order.
    func matchPictures(_ rows: [String]? = nil) {
        guard let term = terminal as? PaneTerminalView else { return }
        // A number no longer in the box is forgotten (the prompt went, or a
        // new session of Claude counts from 1 again), unless ⌘⇧Z may type it
        // back. Kept, a new picture under the same number opened the old one,
        // long gone, and the next tag took the new picture (01.12, a server:
        // "[Image #2]" did not open, "[Image #3]" opened the picture of #2).
        let numbers = boxTagNumbers(rows)
        if !term.pictureTags.isEmpty, Self.boxRows(rows ?? screen) != nil {
            let shown = Set(numbers)
            let waiting = Set(redoTexts.flatMap(Self.tagNumbers(in:)))
            for n in term.pictureTags.keys where !shown.contains(n) && !waiting.contains(n) {
                term.pictureTags[n] = nil
                term.claudeFileTags[n] = nil
            }
        }
        guard !numbers.isEmpty else { return }
        let session = claudeSession()
        let now = Date()
        for n in Set(numbers).sorted() {
            // Claude's file is what Claude sends: it wins over a guess.
            if let session, term.claudeFileTags[n] != session,
               let data = ClaudePictures.data(session: session, number: n) {
                let fresh = term.pictureTags[n] == nil
                term.pictureTags[n] = SimpleImages.shared.add(data)
                term.claudeFileTags[n] = session
                // The paste it came from leaves the queue with it, so it is
                // not handed to the next number.
                if fresh, let i = term.pastedPictures.firstIndex(where: { n > $0.after }) { term.pastedPictures.remove(at: i) }
                continue
            }
            guard term.pictureTags[n] == nil else { continue }
            // A paste that waited too long never got its tag: dropped, not
            // handed to this one.
            term.pastedPictures.removeAll { now.timeIntervalSince($0.at) > PaneTerminalView.pasteForgottenAfter }
            guard let first = term.pastedPictures.first else { continue }
            // A tag that was in the box before the paste is not this picture.
            guard n > first.after else { continue }
            term.pictureTags[n] = first.key
            term.pastedPictures.removeFirst()
        }
    }

    /// The numbers of the "[Image #N]" in a text.
    static func tagNumbers(in text: String) -> [Int] {
        let ns = text as NSString
        return tagPattern.matches(in: text, range: NSRange(location: 0, length: ns.length))
            .compactMap { Int(ns.substring(with: $0.range(at: 1))) }
    }

    /// Claude's numbers of the pictures in the box.
    func boxTagNumbers(_ rows: [String]? = nil) -> [Int] {
        guard let box = Self.boxRows(rows ?? screen) else { return [] }
        return Self.boxTags(box).map(\.n)
    }

    var terminalFont: NSFont { terminal.font }

    /// The pictures of the box's tags, in their order, with their keys.
    func boxPictures() -> [(n: Int, image: NSImage, key: String?)] {
        matchPictures()
        guard let term = terminal as? PaneTerminalView else { return [] }
        // One per tag, a wrapped one has a piece on each row.
        var seen = Set<Int>()
        let shown = pictureTags().filter { seen.insert($0.n).inserted }
        let newest = shown.map(\.n).max()
        return shown.compactMap { t in
            if let key = term.pictureTags[t.n], let image = SimpleImages.shared.image(key) { return (t.n, image, key) }
            // Pasted before this Qeepl watched pastes: the newest tag is most
            // likely what is on the pasteboard still.
            guard t.n == newest, let image = NSImage(pasteboard: .general), image.size.width > 0 else { return nil }
            return (t.n, image, nil)
        }
    }

    func openPicture(_ n: Int, from tag: NSRect) {
        guard let window = tags.window else { return }
        // All the box's pictures, in their order, as the conversation shows a
        // prompt's (29.11): ← → go between them before the prompt is sent.
        let gallery = boxPictures()
        guard let at = gallery.firstIndex(where: { $0.n == n }) else { return Log.info("simple", "no picture for [Image #\(n)]") }
        // Each grows out of its tag, in its own proportions.
        func start(_ i: Int) -> NSRect? {
            guard gallery.indices.contains(i), let t = pictureTags().first(where: { $0.n == gallery[i].n }) else { return nil }
            let image = gallery[i].image
            let h = TerminalCell.size(terminal).height * 3
            let w = h * image.size.width / max(1, image.size.height)
            return tags.convert(NSRect(x: t.rect.midX - w / 2, y: t.rect.midY - h / 2, width: w, height: h), to: nil)
        }
        guard let from = start(at) ?? Optional(tags.convert(tag, to: nil)) else { return }
        ImageLightbox.show(gallery: gallery.map(\.image), keys: gallery.map(\.key), at: at, from: from, in: window) { [weak self] i in
            self?.tags.window == nil ? nil : start(i)
        }
    }

    var isActive: Bool { box != nil || span != 0 }

    /// ⌘A, ⌘C, ⌘V on any layout: the letter itself, or its key when the
    /// layout gives a letter that is not Latin (03.12: on the Russian layout
    /// ⌘A came as "ф", the box let it go and the canvas took it).
    nonisolated static func isKey(_ e: NSEvent, _ letter: String, keyCode: UInt16) -> Bool {
        let text = e.charactersIgnoringModifiers?.lowercased() ?? ""
        if text == letter { return true }
        if let scalar = text.unicodeScalars.first, (32...126).contains(scalar.value) { return false }
        return e.keyCode == keyCode
    }

    /// A key for this terminal; true when it was taken here.
    func handle(_ e: NSEvent) -> Bool {
        let mods = e.modifierFlags.intersection([.command, .option, .control, .shift])
        // Esc while prompts wait in Claude's queue: they come back into the
        // box and Claude stops, as Claude itself used to do (03.12: 2.1.336
        // sends the queue the moment its turn stops, so a prompt sent by
        // mistake could no longer be taken back).
        if e.keyCode == 53, mods.isEmpty, !isActive, takeBackQueued(stop: true) { return true }
        // Ctrl+Return is Claude's "send now", and Claude says so under every
        // queued prompt, but this terminal sends it as a plain Return unless
        // the program asks for the kitty keys, which Claude does not: the
        // prompt only queued (03.12).
        if e.keyCode == 36 || e.keyCode == 76, mods == .control, sendNow() { return true }
        if mods == .command, Self.isKey(e, "a", keyCode: 0) { return selectAll() }
        // Nothing picked in the box (a stale empty span): ⌘C goes on to the
        // words selected elsewhere, the simple view's above all.
        if mods == .command, Self.isKey(e, "c", keyCode: 8), isActive, copySelection() { return true }
        // ⌘X cuts what ⌘A, Shift or the mouse selected in the box, as Cut on the right-click card does
        // (08.12: it only dropped the selection).
        if mods == .command, Self.isKey(e, "x", keyCode: 7), canCut {
            cutForCard()
            return true
        }
        // Shift with the arrows selects as in any Mac text: a letter, with
        // Option a word, with ⌘ to the edge of the row (03.12: Shift+Option
        // only moved Claude's cursor).
        if e.keyCode == 123 || e.keyCode == 124 {
            let left = e.keyCode == 123
            switch mods {
            case .shift: return extend(left ? .letter(-1) : .letter(1))
            case [.shift, .option]: return extend(left ? .wordLeft : .wordRight)
            case [.shift, .command]: return extend(left ? .rowStart : .rowEnd)
            default: break
            }
        }
        // ⌘V (words) or Ctrl+V (Claude's picture) over a selection in the box:
        // the selection goes first and the paste takes its place (30.11: the
        // paste went in after the selected words, which stayed).
        let pasting = (mods == .command || mods == .control) && Self.isKey(e, "v", keyCode: 9)
        if !isActive, pasting, let span = mouseSpan() {
            let sameRow = span.wholeBox || span.toRow == cursor()?.row
            deleteMouseSelection(span)
            if sameRow { return false }  // the deletion is sent already: the paste follows it
            // On another row the deletion waits for Claude's cursor: so does the paste.
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.35) { [weak self] in
                guard let self else { return }
                if mods == .control { self.send(Data([0x16])) } else { self.terminal.paste(self) }
            }
            return true
        }
        // Words selected with the mouse in the box (the terminal's own
        // selection): Backspace and Delete take them out too (29.11).
        if !isActive, mods.isEmpty || mods == .shift, let span = mouseSpan() {
            if e.keyCode == 51 || e.keyCode == 117 {
                deleteMouseSelection(span)
                return true
            }
            if span.wholeBox || span.toRow == cursor()?.row, let c = e.characters, !c.isEmpty,
               c.unicodeScalars.allSatisfy({ $0.value >= 0x20 && $0.value != 0x7F && !(0xF700...0xF8FF).contains($0.value) }) {
                deleteMouseSelection(span)
                return false  // the letter goes on in its place
            }
        }
        guard isActive else { return false }
        switch e.keyCode {
        case 51, 117:  // Backspace, Delete: the selection goes, nothing else
            deleteSelection()
            clear()
            return true
        default:
            // A letter or a paste takes the selection's place; arrows, Esc and
            // the rest just drop it and go on to Claude.
            // The rounds that erase the whole box go one at a time, so what takes the selection's
            // place waits for the last of them, or they would erase it too.
            let wait = box.map { Double($0.count + 2) * Self.roundGap + 0.08 }
            if pasting {
                deleteSelection()
                if let wait {
                    clear()
                    DispatchQueue.main.asyncAfter(deadline: .now() + wait) { [weak self] in
                        guard let self else { return }
                        if mods == .control { self.send(Data([0x16])) } else { self.terminal.paste(self) }
                    }
                    return true
                }
            } else if !mods.contains(.command), !mods.contains(.control), let c = e.characters, !c.isEmpty,
               c.unicodeScalars.allSatisfy({ $0.value >= 0x20 && $0.value != 0x7F && !(0xF700...0xF8FF).contains($0.value) }) {
                deleteSelection()
                if let wait {
                    clear()
                    DispatchQueue.main.asyncAfter(deadline: .now() + wait) { [weak self] in self?.send(Data(c.utf8)) }
                    return true
                }
            }
            clear()
            return false
        }
    }

    func clear() {
        box = nil
        span = 0
        anchor = nil
        view.isHidden = true
    }

    // MARK: ⌘Z and ⌘⇧Z

    /// The person typed here: what was undone stays undone.
    func noteTyping() {
        touchedAt = Date()
        redoTexts.removeAll()
        redone = false
    }

    /// The last thing here was ⌘⇧Z: its emptying of the box sits in
    /// Claude's history as a step of its own.
    private var redone = false

    /// Claude's box is on the screen.
    var showsBox: Bool { !terminal.isHidden && Self.boxRows(screen) != nil }

    /// ⌘Z: Claude's own undo (Ctrl+_), which brings a pasted picture back
    /// with its number (29.11: one Backspace took a screenshot out for good).
    /// What the box held goes on the redo list first.
    func undo() {
        touchedAt = Date()
        clear()
        let wasRedone = redone
        redone = false
        let before = boxText()
        if let before {
            redoTexts.append(before)
            if redoTexts.count > 100 { redoTexts.removeFirst() }
        }
        send(Data([0x1F]))
        // Right after ⌘⇧Z the first step back is the empty box it typed
        // into: one more, so ⌘Z lands where the box was before the redo.
        guard wasRedone, before?.isEmpty == false else { return }
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.25) { [weak self] in
            guard let self, self.boxText() == "" else { return }
            self.send(Data([0x1F]))
        }
    }

    /// ⌘⇧Z: Claude has no redo, so the box is emptied and what it held
    /// before the last ⌘Z is typed back; pictures are pasted again from
    /// their files, as a dragged-in picture is.
    func redo() {
        touchedAt = Date()
        clear()
        guard let target = redoTexts.last else { return }
        matchPictures()
        let pictures = (terminal as? PaneTerminalView)?.pictureTags ?? [:]
        guard let pieces = Self.pieces(of: target, pictures: pictures), pastesFiles || !pieces.contains(where: \.isPicture) else {
            Log.info("simple", "redo in the box: a pasted text or a picture it cannot paste again")
            return
        }
        redoTexts.removeLast()
        redone = true
        let rows = Self.boxRows(screen)?.count ?? 1
        let round = Data([0x0B, 0x15, 0x7F]) + Data("\u{1B}[3~".utf8)
        send((0..<(rows + 2)).reduce(Data()) { d, _ in d + round })
        typeBack(pieces[...])
    }

    enum Piece: Equatable {
        case text(String)
        case picture(String)
        var isPicture: Bool { if case .picture = self { return true } else { return false } }
    }

    /// The box's words split at its pictures, each picture by its key; nil
    /// when a part cannot be typed back (a "[Pasted text #N]", a picture
    /// pasted before Qeepl watched).
    nonisolated static func pieces(of text: String, pictures: [Int: String]) -> [Piece]? {
        if text.contains("[Pasted text #") { return nil }
        var out: [Piece] = []
        let ns = text as NSString
        var at = 0
        for m in tagPattern.matches(in: text, range: NSRange(location: 0, length: ns.length)) {
            guard let n = Int(ns.substring(with: m.range(at: 1))), let key = pictures[n] else { return nil }
            if m.range.location > at { out.append(.text(ns.substring(with: NSRange(location: at, length: m.range.location - at)))) }
            out.append(.picture(key))
            at = NSMaxRange(m.range)
        }
        if at < ns.length { out.append(.text(ns.substring(from: at))) }
        return out
    }

    /// One piece after another, each once Claude has taken the one before
    /// (a pasted path turns into "[Image #N]" a moment later). Text goes as
    /// keys in short runs, a long one at once would land as a "[Pasted text]";
    /// a line break is Ctrl+J, Claude's new line.
    private func typeBack(_ rest: ArraySlice<Piece>) {
        guard let piece = rest.first else { return }
        let next = rest.dropFirst()
        switch piece {
        case .text(let words):
            var chunk = ""
            var chunks: [String] = []
            for ch in words {
                chunk.append(ch)
                if chunk.count >= 200 { chunks.append(chunk); chunk = "" }
            }
            if !chunk.isEmpty { chunks.append(chunk) }
            for (i, c) in chunks.enumerated() {
                DispatchQueue.main.asyncAfter(deadline: .now() + 0.15 + Double(i) * 0.05) { [weak self] in
                    self?.send(Data(c.replacingOccurrences(of: "\r", with: "\n").utf8))
                }
            }
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.2 + Double(chunks.count) * 0.05) { [weak self] in self?.typeBack(next) }
        case .picture(let key):
            guard let data = SimpleImages.shared.data(key) else { return typeBack(next) }
            let dir = FileManager.default.temporaryDirectory.appendingPathComponent("qeepl-pictures", isDirectory: true)
            try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
            let file = dir.appendingPathComponent(String(key.prefix(16)) + ".png")
            if !FileManager.default.fileExists(atPath: file.path) { try? data.write(to: file) }
            (terminal as? PaneTerminalView)?.rememberPaste(key)
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.15) { [weak self] in
                self?.send(Data(("\u{1B}[200~" + file.path + "\u{1B}[201~").utf8))
                DispatchQueue.main.asyncAfter(deadline: .now() + 0.6) { self?.typeBack(next) }
            }
        }
    }

    /// The words in the box as typed: rows Claude wrapped are joined (at the
    /// space it took, or straight on where a long word broke), real line
    /// breaks kept. Nil without a box; "" when it shows its grey hint.
    func boxText() -> String? {
        guard let rows = Self.boxRows(screen), let first = rows.first else { return nil }
        // SwiftTerm keeps cell styles to itself, so the grey hint of an empty
        // box is known by its words and the caret at its start.
        if rows.count == 1, let c = cursor(), c.row == first.row, c.col == first.start, Self.isHint(first.text) { return "" }
        return Self.joinRows(rows.map(\.text), width: terminal.terminalDimensions.cols - 4)
    }

    /// Nothing typed: an empty row, or one grey line with the cursor at its
    /// start (any of Claude's hints, or the prompt it suggests).
    var boxIsEmpty: Bool {
        guard let rows = Self.boxRows(screen), rows.count == 1 else { return false }
        if rows[0].text.isEmpty { return true }
        return cursor().map { $0.row == rows[0].row && $0.col == rows[0].start } ?? false
    }

    /// The command Enter runs now, with "/" typed: the box's words, but with
    /// a command half typed the one Claude's list under the box has picked
    /// ("/mod" runs "/model"), and without Claude's grey hint of its
    /// arguments ("/model [model]"): both stood in the conversation as if
    /// sent (12.12, Kostya: "/mod" looked sent as a prompt).
    func commandToRun() -> String? {
        guard let typed = boxText()?.trimmingCharacters(in: .whitespacesAndNewlines),
              typed.hasPrefix("/"), !typed.contains("\n") else { return nil }
        return Self.commandToRun(typed: typed, screen: screen)
    }

    nonisolated static func commandToRun(typed: String, screen rows: [String]) -> String {
        var words = typed.replacingOccurrences(of: #"\s+[\[<][^\]>]*[\]>]$"#, with: "", options: .regularExpression)
            .trimmingCharacters(in: .whitespaces)
        guard !words.contains(" "), let upper = ClaudeScreen.ruleRow(rows),
              let lower = ((upper + 1)..<rows.count).first(where: { ClaudeScreen.isRule(rows[$0]) }) else { return words }
        for row in rows[(lower + 1)...].prefix(4) {
            let line = row.trimmingCharacters(in: .whitespaces)
            guard line.hasPrefix("❯") else { continue }
            let picked = line.dropFirst().trimmingCharacters(in: .whitespaces).prefix { $0 != " " }
            if picked.hasPrefix("/"), picked.count > 1 { words = String(picked) }
            break
        }
        return words
    }

    /// Claude's grey words in an empty box.
    nonisolated static func isHint(_ text: String) -> Bool {
        if text.isEmpty { return true }
        if text.hasPrefix("Try \""), text.hasSuffix("\"") { return true }
        return ["Describe something to build, change, or fix", "Tell Claude what to change",
                "and tell Claude what to do next", "and tell Claude what to do differently",
                "Press up to edit queued messages"].contains { text.hasPrefix($0) }
    }

    nonisolated static func joinRows(_ rows: [String], width: Int) -> String {
        guard var out = rows.first else { return "" }
        var last = rows[0]
        for row in rows.dropFirst() {
            let word = row.prefix { $0 != " " }.count
            if last.count >= width {
                out += row                      // a word broken at the edge
            } else if word < width, last.count + 1 + word > width {
                out += " " + row                // wrapped at a space (a word wider than the box
                                                // would have filled this row first)
            } else {
                out += "\n" + row               // a line break of its own
            }
            last = row
        }
        return out
    }

    // MARK: Claude's queue

    /// Claude's queued prompts back into its box (its own ↑, "Press up to
    /// edit queued messages"); with `stop`, Esc after it stops the turn. The
    /// turn goes on without it. False when nothing waits.
    @discardableResult
    func takeBackQueued(stop: Bool) -> Bool {
        guard let ups = Self.queueUps(screen, cursorRow: cursor()?.row) else { return false }
        send(Data(String(repeating: "\u{1B}[A", count: ups).utf8))
        // A lone Esc sent with the arrows would be read as part of them.
        if stop { DispatchQueue.main.asyncAfter(deadline: .now() + 0.2) { [weak self] in self?.send(Data([0x1B])) } }
        return true
    }

    /// Ctrl+Return for Claude, as it reads it: with words in the box the
    /// kitty form of the key, which sends them now; with an empty box and a
    /// queue, its ctrl+x ctrl+s, which sends the queue now. Nil without
    /// Claude's box (a shell gets its Return).
    func sendNowKeys() -> Data? {
        let rows = screen
        guard let box = Self.boxRows(rows), let words = boxText() else { return nil }
        let hint = box.count == 1 && box[0].text.hasPrefix("Press up to edit queued messages")
        if !words.isEmpty, !hint { return Data("\u{1B}[13;5u".utf8) }
        return Self.queueUps(rows, cursorRow: nil) != nil ? Data([0x18, 0x13]) : nil
    }

    /// Ctrl+Return, and "send now" under a queued prompt. Claude keeps the
    /// prompt back without a word while it compacts the conversation
    /// (2.1.346). Alive, the compaction goes on and the person is told when
    /// the prompt goes. With no answer from the API it would hold the prompt
    /// for minutes (3, then up to 10 more: a request lost on a bad line), and
    /// sending again is how a person gets past that: Esc drops the dead
    /// request, Claude sends the prompt at once and compacts first by itself
    /// when the conversation is full. False without Claude's box.
    func sendNow() -> Bool {
        let rows = screen
        guard let keys = sendNowKeys() else {
            // Nothing typed, nothing queued: a dead /compact starts again.
            guard boxIsEmpty, ClaudeScreen.unanswered(rows), ClaudeScreen.lastCommand(rows) == "/compact" else { return false }
            send(Data([0x1B]))
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.8) { [weak self] in
                guard let self, self.boxIsEmpty else { return }
                self.send(Data("/compact".utf8))
                DispatchQueue.main.asyncAfter(deadline: .now() + 0.3) { [weak self] in self?.send(Data([0x0D])) }
            }
            Toast.shared.show(L("No API answer, compacting again"), kind: .info)
            return true
        }
        send(keys)
        // What became of it: a turn that waits is cut at once and the prompt is out of the queue.
        DispatchQueue.main.asyncAfter(deadline: .now() + 1.2) { [weak self] in self?.freeHeldPrompt() }
        return true
    }

    func freeHeldPrompt() {
        let rows = screen
        guard boxIsEmpty, Self.queueUps(rows, cursorRow: nil) != nil else { return }
        if ClaudeScreen.unanswered(rows) {
            send(Data([0x1B]))
            Toast.shared.show(L("No API answer, sending again"), kind: .info)
            Log.info("input", "a prompt held by an unanswered compaction: Esc, it goes again")
        } else if ClaudeScreen.isCompacting(rows) {
            Toast.shared.show(L("Compacting, your prompt goes next"), kind: .info)
        }
    }

    /// How many ↑ bring Claude's queue into its box: one from the box's first
    /// row, more from a lower row (↑ walks up the box first). Nil when no
    /// prompt waits: no "⎿  Queued · … to send now" above the box and no
    /// "Press up to edit queued messages" in it.
    static func queueUps(_ rows: [String], cursorRow: Int?) -> Int? {
        guard let rule = ClaudeScreen.ruleRow(rows), let box = boxRows(rows), let first = box.first, let last = box.last else { return nil }
        let hint = box.count == 1 && box[0].text.hasPrefix("Press up to edit queued messages")
        let waiting = rows[..<rule].suffix(80).contains {
            let line = $0.trimmingCharacters(in: .whitespaces)
            return line.hasPrefix("⎿") && line.contains("Queued") && line.contains("to send now")
        }
        guard hint || waiting else { return nil }
        let row = min(max(cursorRow ?? first.row, first.row), last.row)
        return row - first.row + 1
    }

    // MARK: Selecting

    var screen: [String] {
        terminal.visibleRowsText(0..<max(0, terminal.terminalDimensions.rows))
    }

    /// The rows of Claude's box: from under its upper rule to its lower one.
    static func boxRows(_ rows: [String]) -> [(row: Int, start: Int, end: Int, text: String)]? {
        guard let rule = ClaudeScreen.ruleRow(rows) else { return nil }
        var out: [(Int, Int, Int, String)] = []
        var r = rule + 1
        while r < rows.count, !ClaudeScreen.isRule(rows[r]) {
            let chars = Array(rows[r])
            let start = min(2, chars.count)
            var end = chars.count
            while end > start, chars[end - 1] == " " || chars[end - 1] == "\u{A0}" { end -= 1 }
            out.append((r, start, end, String(chars[start..<end])))
            r += 1
        }
        return out.isEmpty ? nil : out
    }

    // MARK: The right-click card (29.11)

    /// Something in the box is selected: ⌘A or Shift, or the mouse.
    var canCut: Bool { isActive || mouseSpan() != nil }

    /// Cut: what is selected in the box goes to the pasteboard and out of the box.
    func cutForCard() {
        if isActive {
            let words = pickedWords
            guard !words.isEmpty else { return clear() }
            CopyTarget.cut(words) {
                deleteSelection()
                clear()
                return true
            }
            return
        }
        guard let span = mouseSpan(), let picked = terminal.getSelection() else { return }
        CopyTarget.cut(picked.trimmingCharacters(in: .newlines)) {
            deleteMouseSelection(span)
            return true
        }
    }

    /// Copy what ⌘A or Shift selected in the box; false when nothing is.
    func copyForCard() -> Bool {
        guard isActive else { return false }
        return copySelection()
    }

    /// Select All in the box; false without Claude's box.
    func selectAllForCard() -> Bool { selectAll() }

    private func selectAll() -> Bool {
        guard let rows = Self.boxRows(screen) else { return false }
        // One selection at a time: the mouse's goes.
        terminal.selectNone()
        (terminal as? PaneTerminalView)?.dropHeldSelection()
        span = 0
        anchor = nil
        box = rows.contains { $0.end > $0.start } ? rows : nil
        draw()
        return true
    }

    enum Step: Equatable { case letter(Int), wordLeft, wordRight, rowStart, rowEnd }

    private func extend(_ step: Step) -> Bool {
        // After ⌘A the selection starts again from the cursor.
        if box != nil { box = nil; anchor = nil; span = 0 }
        if anchor == nil {
            guard let cell = cursorCell(), let rows = Self.boxRows(screen) else { return false }
            let layout = BoxLayout(rows: rows, width: terminal.terminalDimensions.cols - 4)
            guard let offset = layout.offset(row: cell.row, col: cell.col) else { return false }
            terminal.selectNone()
            (terminal as? PaneTerminalView)?.dropHeldSelection()
            anchor = (offset, layout)
        }
        guard let a = anchor else { return false }
        span = a.layout.move(a.offset + span, step) - a.offset
        draw()
        return true
    }

    /// Takes the selection out with keys Claude knows; the cursor stays put.
    /// Time between the rounds that erase Claude's whole box.
    static let roundGap = 0.03

    private func deleteSelection() {
        if let box {
            // A round a key at a time: Claude takes a burst of bytes for a paste and drops the
            // keys in it (08.12: a voice message of eleven rows stayed whole after ⌘A and Backspace).
            let round = Data([0x0B, 0x15, 0x7F]) + Data("\u{1B}[3~".utf8)
            send(round)
            for i in 1..<(box.count + 2) {
                DispatchQueue.main.asyncAfter(deadline: .now() + Double(i) * Self.roundGap) { [weak self] in self?.send(round) }
            }
        } else if span < 0 {
            send(Data(repeating: 0x7F, count: -span))
        } else if span > 0 {
            send((0..<span).reduce(Data()) { d, _ in d + Data("\u{1B}[3~".utf8) })
        }
    }

    /// The words ⌘A or Shift selected in the box. Rows Claude wrapped are
    /// one line, as typed (26.12: ⌘A copied each wrap as a line break).
    private var pickedWords: String {
        if let box { return Self.joinRows(box.map(\.text), width: terminal.terminalDimensions.cols - 4) }
        guard let a = anchor else { return "" }
        let lo = min(a.offset, a.offset + span), hi = max(a.offset, a.offset + span)
        return lo < hi ? String(a.layout.text[lo..<hi]) : ""
    }

    @discardableResult
    private func copySelection() -> Bool {
        let words = pickedWords
        guard !words.isEmpty else { return false }
        CopyTarget.put(words)
        return true
    }

    // MARK: Drawing

    private var cellWidth: CGFloat { TerminalCell.size(terminal).width }

    /// Where Shift+arrows start: the terminal's own cursor, which Claude keeps
    /// at the caret of its box. SwiftTerm's drawn caret lags behind it (it
    /// moves only when drawn, and not at all on the GPU).
    private func cursorCell() -> (row: Int, col: Int)? { cursor() }

    func draw() {
        guard isActive, let host = view.superview else { view.isHidden = true; return }
        let w = cellWidth, h = TerminalCell.size(terminal).height
        var spans: [(row: Int, from: Int, to: Int)] = []
        if let box { spans = box.filter { $0.end > $0.start }.map { ($0.row, $0.start, $0.end) } }
        else if let a = anchor, span != 0 { spans = a.layout.cells(from: min(a.offset, a.offset + span), to: max(a.offset, a.offset + span)) }
        let rects = spans.map { s in
            terminal.convert(NSRect(x: CGFloat(s.from) * w, y: terminal.bounds.height - CGFloat(s.row + 1) * h,
                                    width: CGFloat(s.to - s.from) * w, height: h), to: host)
        }
        view.frame = host.bounds
        view.rects = rects
        view.isHidden = rects.isEmpty
        view.needsDisplay = true
    }
}

/// Claude's text of the box read off its rows, as `joinRows` reads it: where
/// each row begins in the text, a wrap or a line break one letter between rows.
struct BoxLayout {
    let rows: [(row: Int, start: Int, end: Int, text: String)]
    let base: [Int]
    let text: [Character]

    init(rows: [(row: Int, start: Int, end: Int, text: String)], width: Int) {
        self.rows = rows
        var base = [0]
        for r in rows.dropLast() { base.append(base[base.count - 1] + r.text.count + (r.text.count >= width ? 0 : 1)) }
        self.base = base
        text = Array(InputSelection.joinRows(rows.map(\.text), width: width))
    }

    /// The place in the text of a cell of the box; nil off the box.
    func offset(row: Int, col: Int) -> Int? {
        guard let i = rows.firstIndex(where: { $0.row == row }) else { return nil }
        return base[i] + min(max(col - rows[i].start, 0), rows[i].text.count)
    }

    /// The cells a stretch of the text covers, row by row.
    func cells(from lo: Int, to hi: Int) -> [(row: Int, from: Int, to: Int)] {
        rows.indices.compactMap { i in
            let a = max(lo, base[i]), b = min(hi, base[i] + rows[i].text.count)
            guard a < b else { return nil }
            return (rows[i].row, rows[i].start + a - base[i], rows[i].start + b - base[i])
        }
    }

    private func isWord(_ c: Character) -> Bool { c.isLetter || c.isNumber || c == "_" }

    /// Where a step takes the moving end of the selection.
    func move(_ p: Int, _ step: InputSelection.Step) -> Int {
        var p = min(max(p, 0), text.count)
        switch step {
        case .letter(let n):
            p += n
        case .wordLeft:
            while p > 0, !isWord(text[p - 1]) { p -= 1 }
            while p > 0, isWord(text[p - 1]) { p -= 1 }
        case .wordRight:
            while p < text.count, !isWord(text[p]) { p += 1 }
            while p < text.count, isWord(text[p]) { p += 1 }
        case .rowStart, .rowEnd:
            // The row the end stands on; at a row's very end, that row.
            let i = rows.indices.last { base[$0] <= p } ?? 0
            if step == .rowStart { p = base[i] == p && i > 0 ? base[i - 1] : base[i] }
            else {
                let end = base[i] + rows[i].text.count
                p = end == p && i + 1 < rows.count ? base[i + 1] + rows[i + 1].text.count : end
            }
        }
        return min(max(p, 0), text.count)
    }
}

/// The selection over Claude's box: the selection colour, see-through.
final class InputSelectionView: NSView {
    var rects: [NSRect] = []
    override func hitTest(_ point: NSPoint) -> NSView? { nil }
    override func draw(_ dirtyRect: NSRect) {
        Palette.selection(light: false).withAlphaComponent(0.45).setFill()
        for r in rects { r.fill() }
    }
}

/// "[Image #N]" in Claude's box under the pointer: Claude's orange behind
/// its letters, exactly its cells, the hand, and a click opens the picture
/// (29.11). Takes the mouse only there.
@MainActor
final class InputTagView: NSView, CursorProviding {
    weak var owner: InputSelection?
    private var hovered: InputSelection.PictureTag?
    /// A test copy started with QEEPL_SHOW_TAGS=1 lights every tag without a
    /// pointer: a screenshot then shows whether the ground sits under the letters.
    static let showAlways = ProcessInfo.processInfo.environment["QEEPL_SHOW_TAGS"] == "1"
    static let orange = SimpleLook.claude

    override init(frame: NSRect) {
        super.init(frame: frame)
        addTrackingArea(NSTrackingArea(rect: .zero, options: [.mouseMoved, .mouseEnteredAndExited, .activeAlways, .inVisibleRect],
                                       owner: self, userInfo: nil))
    }

    required init?(coder: NSCoder) { fatalError("not used") }

    private func tag(at p: NSPoint) -> InputSelection.PictureTag? {
        MainActor.assumeIsolated { owner?.pictureTags().first { $0.rect.contains(p) } }
    }

    override func hitTest(_ point: NSPoint) -> NSView? {
        tag(at: convert(point, from: superview)) != nil ? self : nil
    }

    override func mouseMoved(with event: NSEvent) { updateHover(convert(event.locationInWindow, from: nil)) }

    private func updateHover(_ p: NSPoint) {
        let now = tag(at: p)
        if now != nil { NSCursor.pointingHand.set() }
        guard now?.n != hovered?.n || now?.rect != hovered?.rect else { return }
        hovered = now
        needsDisplay = true
    }

    override func mouseExited(with event: NSEvent) {
        guard hovered != nil else { return }
        hovered = nil
        needsDisplay = true
    }

    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }
    /// Opens on a whole click on the tag: pressed here and released here.
    private var pressed: Int?
    override func mouseDown(with event: NSEvent) {
        pressed = ImageLightbox.mayOpen ? tag(at: convert(event.locationInWindow, from: nil))?.n : nil
    }
    override func mouseUp(with event: NSEvent) {
        defer { pressed = nil }
        guard let t = tag(at: convert(event.locationInWindow, from: nil)), t.n == pressed, ImageLightbox.mayOpen else { return }
        MainActor.assumeIsolated { owner?.openPicture(t.n, from: t.rect) }
    }

    /// A right click on a tag gives Copy Image (03.12): a picture pasted into
    /// Claude's box goes on to another terminal or to Telegram as it is.
    private var rightOnTag = false
    override func rightMouseDown(with event: NSEvent) {
        guard let t = tag(at: convert(event.locationInWindow, from: nil)) else { return super.rightMouseDown(with: event) }
        rightOnTag = true
        let n = t.n
        PictureCopy.showCard(for: event, over: self) { [weak self] in
            let p = MainActor.assumeIsolated { self?.owner?.boxPictures().first { $0.n == n } }
            return (p?.image, p?.key)
        }
    }
    override func rightMouseUp(with event: NSEvent) {
        if rightOnTag { rightOnTag = false; return }
        super.rightMouseUp(with: event)
    }

    func cursor(atWindowPoint point: NSPoint) -> NSCursor? { .pointingHand }

    /// The tag again, where the terminal has it: the ground follows the letters.
    func refreshHover() {
        if Self.showAlways { needsDisplay = true }
        guard let h = hovered else { return }
        let now = MainActor.assumeIsolated { owner?.pictureTags().first { $0.n == h.n } }
        if now?.rect != h.rect { hovered = now; needsDisplay = true }
    }

    override func draw(_ dirtyRect: NSRect) {
        // Every piece of the tag under the pointer, on both rows when it wrapped.
        let all = MainActor.assumeIsolated { owner?.pictureTags() ?? [] }
        let lit = Self.showAlways ? all : hovered.map { h in all.filter { $0.n == h.n } } ?? []
        guard !lit.isEmpty, let ctx = NSGraphicsContext.current?.cgContext,
              let term = owner?.terminalFont else { return }
        // The letters over it, dark, each in its own cell as the terminal draws them.
        let attrs: [NSAttributedString.Key: Any] = [.font: term, .foregroundColor: Palette.gray(0.1)]
        for t in lit {
            Self.orange.setFill()
            t.rect.fill()
            ctx.saveGState()
            ctx.textMatrix = .identity
            for (i, ch) in t.text.enumerated() where i < t.columns.count {
                let line = CTLineCreateWithAttributedString(NSAttributedString(string: String(ch), attributes: attrs))
                ctx.textPosition = CGPoint(x: t.columns[i], y: t.baseline)
                CTLineDraw(line, ctx)
            }
            ctx.restoreGState()
        }
    }
}
