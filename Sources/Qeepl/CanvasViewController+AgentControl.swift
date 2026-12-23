import AppKit
import SwiftTerm

extension CanvasViewController {
    /// Addressed operations do not move the camera, focus, mouse or clipboard.
    func handleAgentControl(_ request: [String: Any]) -> [String: Any]? {
        let cmd = request["cmd"] as? String ?? ""
        guard ["terminal-read", "terminal-input", "terminal-font", "terminal-scroll", "snapshot", "frame", "lock", "input-state"].contains(cmd) else { return nil }
        if cmd == "input-state" {
            return ["ok": true, "applicationActive": NSApp.isActive,
                    "keyWindow": view.window?.isKeyWindow ?? false,
                    "activeWindow": activeWindow?.id ?? "",
                    "firstResponder": view.window?.firstResponder.map { String(describing: type(of: $0)) } ?? ""]
        }
        guard let id = request["id"] as? String,
              let w = canvasWindows.first(where: { $0.id == id }) else {
            return ["ok": false, "error": "window not found"]
        }
        if cmd == "lock" {
            guard let locked = request["locked"] as? Bool else {
                return ["ok": false, "error": "locked boolean is required"]
            }
            setLocked(w, locked)
            return ["ok": true]
        }
        if cmd == "frame" {
            func value(_ key: String, _ fallback: CGFloat) -> CGFloat {
                (request[key] as? NSNumber).map { CGFloat($0.doubleValue) } ?? fallback
            }
            w.frame = CanvasWindowView.sanitizedFrame(NSRect(
                x: value("x", w.frame.minX), y: value("y", w.frame.minY),
                width: value("w", w.frame.width), height: value("h", w.frame.height)))
            scheduleSessionSave()
            return ["ok": true]
        }
        if cmd == "snapshot" {
            guard let png = windowImage(w) else {
                return ["ok": false, "error": "could not render window"]
            }
            return ["ok": true, "mimeType": "image/png", "image": png.base64EncodedString()]
        }
        let local = w.contentPane as? TerminalPane
        let remote = w.contentPane as? RemoteTerminalPane
        guard let terminal = local?.terminal ?? remote?.terminal else {
            return ["ok": false, "error": "window is not a terminal"]
        }
        let simple = local?.simple ?? remote?.simple
        if cmd == "terminal-read" {
            let dimensions = terminal.terminalDimensions
            return ["ok": true, "id": id, "fontSize": Double(terminal.font.pointSize),
                    "cols": dimensions.cols, "rows": dimensions.rows,
                    "text": terminal.visibleRowsText(0..<max(0, dimensions.rows)).joined(separator: "\n"),
                    "offline": w.isOfflineMirror, "simple": simple?.state ?? [:],
                    "cursor": { let c = terminal.terminalStateSnapshot().cursor; return ["row": c.row, "col": c.col] }(),
                    "selection": terminal.getSelection() ?? "",
                    // The header's jobs chip as it stands: its words, each command, and
                    // whether the chip is in sight with a size.
                    "jobs": ["text": w.jobsText ?? "", "commands": w.jobs.map(\.command), "chip": w.jobsChipState]]
        }
        // Scroll as the person's Option+wheel would (positive: back), without the mouse.
        if cmd == "terminal-scroll" {
            let points = CGFloat((request["points"] as? NSNumber)?.doubleValue ?? 0)
            w.dropMotionPicture()
            if let simple, simple.ownsWheel {
                simple.scroll(by: points)
            } else {
                let lines = Int(abs(points) / 16)
                if points > 0 { terminal.scrollUp(lines: lines) } else { terminal.scrollDown(lines: lines) }
            }
            return ["ok": true, "simple": simple?.state ?? [:]]
        }
        guard !w.isOfflineMirror else { return ["ok": false, "error": "remote host is offline"] }
        if cmd == "terminal-input" {
            if local?.isFrozen == true {
                return ["ok": false, "error": "terminal is frozen; unlock it before sending input"]
            }
            guard let text = request["text"] as? String else {
                return ["ok": false, "error": "text is required"]
            }
            // `keys`: as typed on the keyboard, through the pane's own path
            // (the simple view sees the Enter, as it does the person's):
            // a check of what the person's typing does (12.12).
            let keys = (request["keys"] as? Bool) == true
            let send: (Data) -> Void = { [weak local, weak remote] data in
                if keys, let local { local.send(source: local.terminal, data: ArraySlice(data)) }
                else if keys, let remote { remote.send(source: remote.terminal, data: ArraySlice(data)) }
                else if let local { local.sendRaw(data) } else { remote?.onInput?(data) }
            }
            let data = Data(text.utf8)
            if !data.isEmpty { send(data) }
            // Enter goes as its own write a moment later. Glued to the text,
            // a TUI (Claude Code) took the burst for a paste and turned the
            // CR into a newline: the prompt was typed but never submitted.
            let enter = (request["enter"] as? Bool) == true
            if enter {
                let cr = Data("\r".utf8)
                if data.isEmpty { send(cr) } else {
                    DispatchQueue.main.asyncAfter(deadline: .now() + 0.3) { send(cr) }
                }
            }
            return ["ok": true, "bytes": data.count + (enter ? 1 : 0)]
        }
        guard let change = TerminalFontChange(request: request) else {
            return ["ok": false, "error": "provide size 8...72 or step -1/1"]
        }
        if let remote { remote.onFontChange?(change) } else { change.applyLocally() }
        return ["ok": true, "pending": remote != nil]
    }

    /// PNG of one window, the same for MCP snapshots, ⌘⇧C and the bot's
    /// pictures. Terminals draw their own buffer; while the simple view shows,
    /// the picture is what the window shows (0.4.332: ⌘⇧C gave Claude's raw
    /// screen under it). Other panes render directly. No screen capture, app
    /// activation or global input; offscreen windows render too.
    func windowImage(_ w: CanvasWindowView) -> Data? { windowImage(w, back: 0)?.png }

    /// The same picture with a terminal read `pages` screens back, as the
    /// wheel would scroll it (the bot's ▲ ▼, 0.4.367), and whether that is
    /// the beginning of what it holds. The window is back where it was before
    /// the screen draws again; only a plain terminal flashes its scroller,
    /// which SwiftTerm shows on every scroll.
    func windowImage(_ w: CanvasWindowView, back pages: Int) -> (png: Data, atStart: Bool)? {
        guard let shot = windowPicture(w, back: pages),
              let png = shot.rep.representation(using: .png, properties: [:]) else { return nil }
        return (png, shot.atStart)
    }

    /// The picture itself, before it becomes a PNG: a shared canvas (0.4.469)
    /// makes many and packs them off the main thread. `panel`: a terminal's
    /// whole panel, with the margin around its text, not its text alone.
    func windowPicture(_ w: CanvasWindowView, back pages: Int, panel: Bool = false) -> (rep: NSBitmapImageRep, atStart: Bool)? {
        if let terminal = w.liveTerminal {
            // A new terminal still asking which preset (0.4.426): the picker
            // over the shell is what the window shows, not the bare prompt.
            if (w.contentPane as? TerminalPane)?.openPresetPicker != nil,
               let rep = w.shownTerminalPicture(scale: 2) {
                return (rep, true)
            }
            if let simple = w.simpleDriver, simple.isShown || (w.isParked && simple.enabled()) {
                // Off the screen the panel is parked and the view hidden: shown
                // for the picture as the person would find it there.
                let parked = w.isParked
                w.isParked = false
                defer { w.isParked = parked }
                if parked { w.layoutSubtreeIfNeeded() }
                var atStart = true
                let rep = simple.lookedAtOutOfSight {
                    simple.isShown ? simple.peek(pages: pages) { start in
                        atStart = start
                        return w.shownTerminalPicture(scale: 2)
                    } : nil
                }
                if let rep { return (rep, atStart) }
            }
            if panel, let rep = w.shownTerminalPicture(scale: 2) { return (rep, true) }
            return terminalPeek(terminal, pages: pages)
        }
        let parked = w.isParked
        w.isParked = false
        defer { w.isParked = parked }
        w.layoutSubtreeIfNeeded()
        guard w.bounds.width * w.bounds.height <= 16_000_000,
              let bitmap = w.bitmapImageRepForCachingDisplay(in: w.bounds) else { return nil }
        w.cacheDisplay(in: w.bounds, to: bitmap)
        return (bitmap, true)
    }

    /// A shared window as one guest reads it (0.4.470): `y` points further back
    /// than the owner has it, who never sees it move. Back come the point it
    /// really got to and the whole length; nil: nothing to read there.
    func windowPicture(_ w: CanvasWindowView, y: CGFloat, total: CGFloat?) -> (rep: NSBitmapImageRep, y: CGFloat, total: CGFloat)? {
        let parked = w.isParked
        w.isParked = false
        defer { w.isParked = parked }
        if parked { w.layoutSubtreeIfNeeded() }
        if let terminal = w.liveTerminal {
            guard (w.contentPane as? TerminalPane)?.openPresetPicker == nil else { return nil }
            if let simple = w.simpleDriver, simple.isShown || simple.enabled() {
                return simple.lookedAtOutOfSight {
                    guard simple.isShown else { return nil }
                    return simple.peek(y: y, total: total) { at, length in w.shownTerminalPicture(scale: 2).map { ($0, at, length) } }
                }
            }
            guard terminal.canScroll else { return nil }
            let before = terminal.scrollPosition, last = Self.lastTopRow(terminal), line = TerminalCell.size(terminal).height
            let from = Int((before * Double(last)).rounded())
            let grown = y > 0 ? max(0, CGFloat(last) * line - (total ?? CGFloat(last) * line)) : 0
            let row = max(0, min(last, from - Int(((y + grown) / line).rounded())))
            if row < from { terminal.scrollUp(lines: from - row) } else if row > from { terminal.scrollDown(lines: row - from) }
            defer { terminal.scroll(toPosition: before >= 1 ? 1 : min(1, before + 1e-9)) }
            return w.shownTerminalPicture(scale: 2).map { ($0, CGFloat(from - row) * line, CGFloat(last) * line) }
        }
        guard let scroll = (w.contentPane as? NotePane)?.readScroll, let doc = scroll.documentView,
              w.bounds.width * w.bounds.height <= 16_000_000 else { return nil }
        let clip = scroll.contentView, old = clip.bounds.origin
        let to = max(0, min(max(0, doc.frame.height - clip.bounds.height), old.y - y))
        let posts = clip.postsBoundsChangedNotifications
        clip.postsBoundsChangedNotifications = false
        clip.setBoundsOrigin(NSPoint(x: old.x, y: to))
        defer {
            clip.setBoundsOrigin(old)
            clip.postsBoundsChangedNotifications = posts
        }
        guard let bitmap = w.bitmapImageRepForCachingDisplay(in: w.bounds) else { return nil }
        w.cacheDisplay(in: w.bounds, to: bitmap)
        return (bitmap, old.y - to, doc.frame.height)
    }

    /// The row at the top when a terminal stands at its end: SwiftTerm tells
    /// only which share of all its lines is in sight.
    static func lastTopRow(_ terminal: TerminalView) -> Int {
        let rows = terminal.terminalDimensions.rows, share = terminal.scrollThumbsize
        return share > 0 && share < 1 ? max(0, Int((CGFloat(rows) / share).rounded()) - rows) : 0
    }

    /// Whether a guest has anything to scroll in this window.
    static func readsBack(_ w: CanvasWindowView) -> Bool {
        if let terminal = w.liveTerminal {
            if let simple = w.simpleDriver, simple.isShown || simple.enabled() { return true }
            return terminal.canScroll
        }
        guard let scroll = (w.contentPane as? NotePane)?.readScroll, let doc = scroll.documentView else { return false }
        return doc.frame.height > scroll.contentView.bounds.height + 1
    }

    /// A terminal's buffer `pages` screens up its history, then back on the
    /// same row. SwiftTerm gives the row only as a share of the history and
    /// cuts it down when turning it back into a row, hence the hair added.
    private func terminalPeek(_ terminal: TerminalView, pages: Int) -> (rep: NSBitmapImageRep, atStart: Bool)? {
        let before = terminal.scrollPosition
        if pages > 0 {
            let screen = max(1, Int(CGFloat(terminal.terminalDimensions.rows) * SimpleViewDriver.peekPage))
            terminal.scrollUp(lines: screen * pages)
        }
        defer { if pages > 0 { terminal.scroll(toPosition: min(1, before + 1e-9)) } }
        let atStart = !terminal.canScroll || terminal.scrollPosition <= 0
        return terminalSnapshot(terminal).map { ($0, atStart) }
    }

    /// Edit > Copy Window Image (⌘⇧C, 0.4.52): the active window as a picture
    /// on the clipboard, ready for ⌘V anywhere.
    @objc func copyWindowImageAction(_ sender: Any?) {
        guard let w = activeWindow else {
            Toast.shared.show(L("Select a window first"), kind: .action, duration: 2)
            return
        }
        guard let png = windowImage(w) else {
            Log.error("snapshot", "could not render \(w.kind.rawValue) \(w.id.prefix(8))")
            Toast.shared.show(L("Could not copy this window"), kind: .error, duration: 3)
            return
        }
        let pb = NSPasteboard.general
        pb.clearContents()
        guard pb.setData(png, forType: .png) else { return CopyTarget.tell(false) }
        // The other Mac's clipboard too (0.4.183): the picture of
        // its window was only on the Mac where ⌘⇧C was pressed, and pasting it
        // over there found something else.
        let other = RemoteClient.shared.shareClipboardImage(png)
        Log.info("snapshot", "copied \(w.kind.rawValue) \(w.id.prefix(8)) to clipboard\(other.map { " and to \($0)'s" } ?? "")")
        Toast.shared.show(other.map { L("Picture copied, sent to %@", "\($0)") } ?? L("Window picture copied"), kind: .success, duration: 2)
        w.flashCapture()
    }

    /// AppKit's view cache inherits the canvas clip and magnification. It
    /// drops offscreen text and scales visible text twice. Draw the terminal's
    /// own buffer into a fixed-scale bitmap instead, without reparenting or
    /// resizing it (both could change the PTY grid).
    private func terminalSnapshot(_ terminal: TerminalView) -> NSBitmapImageRep? {
        TerminalStill.bitmap(terminal, scale: 2)
    }

}
