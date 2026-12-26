import AppKit
import SwiftTerm

/// A live shell inside a canvas window. Real pty, so TUIs and agents
/// (Claude Code, Codex) behave exactly as in a normal terminal.
///
/// Built from a plain `TerminalView` plus our own `LocalProcess` (instead of
/// `LocalProcessTerminalView`) so every byte the shell prints passes through
/// `dataReceived` here. That tap is what feeds remote mirrors: `onOutput`
/// streams live bytes, `outputRing` replays recent output to a mirror that
/// attaches later (Remote canvases, 0.3.0).
/// Right-click on a terminal always opens the context menu. The default
/// TerminalView forwards right-clicks to mouse-aware TUIs, which would make
/// the menu unreachable inside apps like claude or htop.
final class PaneTerminalView: TerminalView, CursorProviding {
    /// The look the pane paints (light or dark): Claude's colors are mapped to the theme's face for it.
    var paintsLight = false
    /// How much of the terminal the simple view covers from the top, in
    /// points: changes there are not drawn. Claude's spinner and Codex's
    /// shimmering line redraw the terminal ten times a second and more, and
    /// the rows under the opaque view were a fifth of the Pro's main thread
    /// while the canvas stalled (30.11). What comes back into sight is drawn
    /// again at once.
    var coveredHeight: CGFloat = 0 {
        didSet { if coveredHeight < oldValue { needsDisplay = true } }
    }

    override func setNeedsDisplay(_ invalidRect: NSRect) {
        guard coveredHeight > 0 else { return super.setNeedsDisplay(invalidRect) }
        // SwiftTerm draws unflipped: row 0 is at the top, at bounds.maxY.
        let sightTop = bounds.maxY - coveredHeight
        var rect = invalidRect
        if rect.maxY > sightTop { rect.size.height = max(0, sightTop - rect.minY) }
        guard rect.height > 0 else { return }
        super.setNeedsDisplay(rect)
    }

    /// The crosshair over Claude's box while Option is down: a click there
    /// moves its cursor (as in Terminal). Elsewhere the terminal's own.
    func cursor(atWindowPoint point: NSPoint) -> NSCursor? {
        Self.optionOnly(NSEvent.modifierFlags) && boxCell(atWindowPoint: point) != nil ? .crosshair : nil
    }

    /// Lines a terminal keeps above its screen (SwiftTerm's
    /// default 500 lost my earlier prompts after a couple of Claude turns).
    /// A cell is 8 bytes, so a full history is about 1 KB a line.
    static let historyLines = 10_000

    /// The view every terminal pane uses, local or mirrored.
    static func make() -> PaneTerminalView {
        let view = PaneTerminalView(frame: .zero, font: nil, options: TerminalOptions(scrollback: historyLines))
        view.trueColorMap = { [weak view] r, g, b in TerminalThemeColors.map(r, g, b, light: view?.paintsLight ?? false) }
        if gpu { try? view.setUseMetal(true) }
        return view
    }

    /// Terminals drawn by the GPU (SwiftTerm's Metal renderer): on the CPU
    /// every terminal on screen drew its text again on each frame of a pan or
    /// zoom, macOS 26 rasterising it anew at each scale (30.11, the Pro; on a
    /// stand of six Claude windows a third less main thread panning, half
    /// zooming). A sleeping window's terminal goes back to the CPU for its
    /// still. Off with `defaults write com.empq.qeepl terminals.gpu -bool false`
    /// or QEEPL_METAL=0.
    static var gpu: Bool {
        if let env = ProcessInfo.processInfo.environment["QEEPL_METAL"] { return env == "1" }
        return UserDefaults.standard.object(forKey: "terminals.gpu") as? Bool ?? true
    }

    // Metal draws at the size the canvas shows (0.4.354, closer too and on
    // whole screen pixels since 0.4.355). SwiftTerm fills its drawable at the
    // window's backing scale and Core Animation resizes that picture with the
    // canvas zoom. Shrunk to 0.6, four texels went into each screen pixel and
    // the thin breve of «й» fell between them as pale dots; stretched to 1.14,
    // the same one-pixel stroke spread over two rows and went pale. The stems
    // of the letters held both times. A trilinear filter only made it paler and
    // softened all the text. Now Metal draws at the scale on screen, the Metal
    // view sits on whole screen pixels, and my SwiftTerm (halinskiy/SwiftTerm,
    // branch qeepl) puts each glyph on a whole pixel of the drawable: every
    // texel is one screen pixel, as crisp as AppKit's text on the CPU.

    /// A drawable no larger than this many pixels: close up a window can be
    /// several screens big, and three such buffers would cost hundreds of MB.
    static let metalPixelBudget: CGFloat = 16_000_000
    /// Metal textures stop at 16384 a side; this keeps well under it.
    static let metalSideLimit: CGFloat = 8192

    /// The scale for Metal: the zoom on screen, nil for SwiftTerm's own (at
    /// full size, or closer than the budget allows).
    static func metalScale(backing: CGFloat, zoom: CGFloat, height: CGFloat, width: CGFloat = 0) -> CGFloat? {
        guard abs(zoom - 1) >= 0.001, height >= 1 else { return nil }
        var scale = backing * zoom
        if width >= 1 {
            scale = min(scale, (metalPixelBudget / (width * height)).squareRoot(),
                        metalSideLimit / max(width, height))
        }
        if zoom > 1, scale <= backing + 0.01 { return nil }
        return max(1, scale)
    }

    /// The terminal's bounds widened to whole screen pixels, in its own points,
    /// a hair over so the drawable's pixels never come out one short.
    static func pixelAligned(_ rect: NSRect, backing: CGFloat) -> NSRect {
        let x0 = (rect.minX * backing + 0.001).rounded(.down)
        let y0 = (rect.minY * backing + 0.001).rounded(.down)
        let x1 = (rect.maxX * backing - 0.001).rounded(.up)
        let y1 = (rect.maxY * backing - 0.001).rounded(.up)
        return NSRect(x: x0 / backing, y: y0 / backing,
                      width: (x1 - x0 + 0.002) / backing, height: (y1 - y0 + 0.002) / backing)
    }

    private var metalView: NSView? { subviews.first { $0.layer is CAMetalLayer } }

    /// Puts Metal on the canvas zoom: when the camera rests, when Metal comes
    /// back (wake, a picture taken on the CPU, a new window), and once the
    /// terminal or its window stops changing size or place.
    func matchCanvasZoom() {
        guard isUsingMetalRenderer, let window, let metal = metalView else { return }
        let backing = window.backingScaleFactor
        let wanted = Self.metalScale(backing: backing, zoom: enclosingScrollView?.magnification ?? 1,
                                     height: bounds.height, width: bounds.width)
        // The Metal view sets itself back to the window's scale when it joins
        // a window; then the same override would not reach it again.
        let drawn = (metal.layer as? CAMetalLayer)?.contentsScale
        let lost = drawn.map { abs($0 - (wanted ?? backing)) > 0.0001 } ?? false
        if metalScaleFactorOverride != wanted || lost {
            if lost { metalScaleFactorOverride = nil }
            metalScaleFactorOverride = wanted
        }
        // After the scale: the view's new size sets the drawable from it.
        var place = bounds
        if wanted != nil {
            place = convert(Self.pixelAligned(convert(bounds, to: nil), backing: backing), from: nil)
        }
        let f = metal.frame
        if abs(f.minX - place.minX) > 0.0001 || abs(f.minY - place.minY) > 0.0001
            || abs(f.width - place.width) > 0.0001 || abs(f.height - place.height) > 0.0001 {
            metal.frame = place
        }
    }

    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        DispatchQueue.main.async { [weak self] in self?.matchCanvasZoom() }
    }

    private var zoomMatch: DispatchWorkItem?
    /// A new scale or place is a new set of glyphs or a new drawable: once it
    /// settles, not on every frame of a drag or a resize.
    func matchCanvasZoomSoon() {
        guard isUsingMetalRenderer, (enclosingScrollView?.magnification ?? 1) != 1
                || metalScaleFactorOverride != nil else { return }
        zoomMatch?.cancel()
        let work = DispatchWorkItem { [weak self] in self?.matchCanvasZoom() }
        zoomMatch = work
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.3, execute: work)
    }

    override func setFrameSize(_ newSize: NSSize) {
        let old = frame.size
        super.setFrameSize(newSize)
        if newSize != old { matchCanvasZoomSoon() }
    }

    override func setFrameOrigin(_ newOrigin: NSPoint) {
        let old = frame.origin
        super.setFrameOrigin(newOrigin)
        if newOrigin != old { matchCanvasZoomSoon() }
    }

    /// Check ownership before SwiftTerm turns a pointer action into PTY input.
    /// A disconnected SSH client can leave DEC mouse modes enabled at zsh.
    var beforePointerInput: (() -> Void)?

    override func mouseDown(with event: NSEvent) {
        enclosingCanvasWindow?.pressedInside()
        beforePointerInput?()
        // A press in the terminal itself: what was selected in the simple
        // view above is no longer what ⌘C should copy.
        simpleDeselect?()
        inputSelection?.clear()
        dropHeldSelection()
        pressedAt = convert(event.locationInWindow, from: nil)
        super.mouseDown(with: event)
    }

    var simpleDeselect: (() -> Void)?
    /// Esc with Claude's box up over the conversation read back: the box
    /// goes away; false when no box is up and Esc is Claude's.
    var simpleDismissFloating: (() -> Bool)?
    /// The person rubbed out words selected in Claude's box: the box comes
    /// up over what is read, as for a typed key (the deletion goes to Claude
    /// past the terminal's own input).
    var simplePersonTyped: (() -> Void)?
    /// ⌘A and Shift+arrows in Claude's box (InputSelection).
    weak var inputSelection: InputSelection?
    /// Pictures pasted into Claude's box here (keys in SimpleImages), oldest
    /// first, until Claude's "[Image #N]" for them shows up.
    /// `after`: the highest "[Image #N]" in the box at the paste; the picture
    /// is Claude's next number, never one already there. `at`: when.
    var pastedPictures: [(key: String, after: Int, at: Date)] = []
    /// Claude's numbers of the pictures pasted here.
    var pictureTags: [Int: String] = [:]
    /// The numbers whose picture came from Claude's own file, and the
    /// session it belongs to: those are what Claude sends, the queue is a guess.
    var claudeFileTags: [Int: String] = [:]
    /// The Claude conversation running here (`TerminalPane.knownClaudeSession`),
    /// for the files Claude keeps of pasted pictures (`ClaudePictures`).
    var claudeSession: (() -> String?)?
    /// A paste the queue waits on longer than this never got its tag (a tag
    /// the screen did not show, a paste Claude did not take): left first in
    /// the queue, it gave every later tag the picture before its own.
    static let pasteForgottenAfter: TimeInterval = 15

    /// A picture going into Claude's box now.
    func rememberPaste(_ key: String, now: Date = Date()) {
        pastedPictures.removeAll { now.timeIntervalSince($0.at) > Self.pasteForgottenAfter }
        pastedPictures.append((key, inputSelection?.boxTagNumbers().max() ?? 0, now))
        if pastedPictures.count > 20 { pastedPictures.removeFirst() }
    }

    /// ⌘V or Ctrl+V with a picture on the pasteboard: Claude takes it as
    /// "[Image #N]", and the tag opens it later.
    func notePastedPicture() {
        let pb = NSPasteboard.general
        var png = pb.data(forType: .png)
        if png == nil, let img = NSImage(pasteboard: pb), let tiff = img.tiffRepresentation {
            png = NSBitmapImageRep(data: tiff)?.representation(using: .png, properties: [:])
        }
        guard let png, !png.isEmpty else { return }
        rememberPaste(SimpleImages.shared.add(png))
    }

    // Resize grips keep their cursors (0.4.91). SwiftTerm puts an I-beam
    // over its whole bounds (its resetCursorRects is public, not open), and a
    // subview's cursor beats the window's, so the grips of a terminal showed
    // a text cursor and looked dead. Its rect goes through here: clip it to
    // the part of the window without grips.
    override func addCursorRect(_ rect: NSRect, cursor object: NSCursor) {
        guard let window = enclosingCanvasWindow else { return super.addCursorRect(rect, cursor: object) }
        let free = window.convert(window.gripFreeRect, to: self).intersection(rect)
        if !free.isEmpty { super.addCursorRect(free, cursor: object) }
    }

    override func mouseDragged(with event: NSEvent) {
        beforePointerInput?()
        super.mouseDragged(with: event)
    }

    /// The selection as text to paste elsewhere: Claude's
    /// words without its line breaks and margin (`CleanCopy`).
    var cleanCopy: ((String, Int) -> String)?

    /// Words selected in the simple view over this terminal: ⌘C copies them
    /// even when the keyboard went back to the terminal after the selection
    /// (29.11: a command selected there could not be copied).
    var simpleSelection: (() -> String?)?
    /// What ⌘C puts on the clipboard for the words picked on the simple view.
    var simpleCopy: ((String) -> String)?
    /// Reply on the card: the words picked in the simple view go into
    /// Claude's box as a quote.
    var simpleReply: (() -> Void)?

    /// Cut, Copy, Paste and Select All at the top of the right-click card
    /// (29.11): Cut only for words selected in Claude's box, Copy only with a selection.
    /// The link under the last right click, in the simple view or in the terminal itself.
    var rightClickedLink: URL?
    /// The right click came through the simple view: what stands under it in
    /// the terminal is not what the person sees there.
    var rightClickFromAbove = false

    func editCardItems() -> [CardItem] {
        var items: [CardItem] = []
        if let link = rightClickedLink {
            rightClickedLink = nil
            items += LinkCard.rows(link)
        }
        let pickedWords = (simpleSelection?()).map { !$0.isEmpty } == true
        if pickedWords, let reply = simpleReply {
            items.append(CardItem(title: L("Reply"), symbol: "arrowshape.turn.up.left") { reply() })
        }
        let picked = pickedWords || (selectionActive && getSelection()?.isEmpty == false)
        if inputSelection?.canCut == true {
            items.append(CardItem(title: L("Cut"), symbol: "scissors", shortcut: "⌘X") { [weak self] in self?.inputSelection?.cutForCard() })
        }
        if picked || inputSelection?.isActive == true {
            items.append(CardItem(title: L("Copy"), symbol: "doc.on.doc", shortcut: "⌘C") { [weak self] in
                guard let self else { return }
                if self.inputSelection?.copyForCard() != true { self.copy(self) }
            })
        }
        let pb = NSPasteboard.general
        let canPaste = pb.string(forType: .string) != nil || NSImage.canInit(with: pb)
        items.append(CardItem(title: L("Paste"), symbol: "doc.on.clipboard", shortcut: "⌘V", enabled: canPaste) { [weak self] in
            self?.pasteFromCard()
        })
        items.append(CardItem(title: L("Select All"), symbol: "selection.pin.in.out", shortcut: "⌘A") { [weak self] in
            guard let self else { return }
            if self.inputSelection?.selectAllForCard() != true { self.selectAll(self) }
        })
        return items
    }

    /// A picture or files pasted while ssh is in front go to the server
    /// first (`ServerPaste`); true when it took the paste.
    var pasteToServer: (() -> Bool)?

    override func paste(_ sender: Any) {
        if pasteToServer?() == true { return }
        super.paste(sender)
    }

    /// Words go in as a paste; a picture alone goes to Claude as Ctrl+V,
    /// which reads it from the pasteboard (the way ⌘V does in its box).
    func pasteFromCard() {
        window?.makeFirstResponder(self)
        let pb = NSPasteboard.general
        if pasteToServer?() == true { return }
        if pb.string(forType: .string) == nil, NSImage.canInit(with: pb) {
            notePastedPicture()
            send(txt: "\u{16}")
        } else {
            paste(self)
        }
    }

    /// Copy is on whenever ⌘C has something to copy: SwiftTerm allows it only
    /// for its own selection, so with the keyboard here and words selected in
    /// the simple view above ⌘C did nothing at all (03.12, a quote).
    override func validateUserInterfaceItem(_ item: NSValidatedUserInterfaceItem) -> Bool {
        if item.action == #selector(NSText.copy(_:)) {
            if (simpleSelection?()).map({ !$0.isEmpty }) == true || heldWords != nil || inputSelection?.isActive == true { return true }
        }
        return super.validateUserInterfaceItem(item)
    }

    override func copy(_ sender: Any) {
        if let picked = simpleSelection?(), !picked.isEmpty {
            CopyTarget.put(simpleCopy?(picked) ?? picked)
            return
        }
        // The words held after SwiftTerm let its selection go (the "✻" line).
        if !selectionActive, let held = heldWords {
            CopyTarget.put(held)
            return
        }
        guard let raw = getSelection(), !raw.isEmpty else { return }
        CopyTarget.put(cleanCopy?(raw, terminalDimensions.cols) ?? raw)
    }

    override func mouseUp(with event: NSEvent) {
        beforePointerInput?()
        super.mouseUp(with: event)
        let end = convert(event.locationInWindow, from: nil)
        holdSelection()
        // Option and a click without a drag on the words in Claude's box move
        // its cursor there, as in Terminal (30.11). A plain click does not:
        // a click to come back to the window moved the cursor unnoticed.
        if event.clickCount == 1, !selectionActive, let start = pressedAt, Self.optionOnly(event.modifierFlags) {
            let a = cellAt(start), b = cellAt(end)
            if a.row == b.row, a.col == b.col { inputSelection?.moveCursor(toRow: b.row, col: b.col) }
        }
    }

    static func optionOnly(_ flags: NSEvent.ModifierFlags) -> Bool {
        flags.intersection([.command, .option, .control, .shift]) == .option
    }

    /// The cell under a window point when Option and a click there would
    /// move Claude's cursor: on the words of its box.
    func boxCell(atWindowPoint point: NSPoint) -> (row: Int, col: Int)? {
        let cell = cellAt(convert(point, from: nil))
        return inputSelection?.canMoveCursor(toRow: cell.row) == true ? cell : nil
    }

    // MARK: A selection that outlives the line under it (29.11)

    /// SwiftTerm drops a selection as soon as the text under it changes, and
    /// Claude redraws its "✻ …" line several times a second: what the person
    /// selected there vanished at once. The words picked and their cells are
    /// kept here: ⌘C copies them and `HeldSelectionView` keeps them lit until
    /// the next press, key or scroll.
    private(set) var heldSelection: (text: String, cells: [(row: Int, columns: Range<Int>)], viewport: Int)?
    private var pressedAt: NSPoint?
    private lazy var heldView: HeldSelectionView = {
        let v = HeldSelectionView()
        v.owner = self
        addSubview(v)
        return v
    }()

    private func cellAt(_ p: NSPoint) -> (row: Int, col: Int) {
        let cell = TerminalCell.size(self)
        let rows = terminalDimensions.rows, cols = terminalDimensions.cols
        let col = min(max(0, Int((p.x / cell.width).rounded(.down))), max(0, cols - 1))
        let row = min(max(0, Int(((bounds.height - p.y) / cell.height).rounded(.down))), max(0, rows - 1))
        return (row, col)
    }

    func holdSelection() {
        // The cells SwiftTerm picked, whole words after a double click: from
        // the press to the release they cut the first and the last one.
        guard let cells = selectedCells, let picked = getSelection(), !picked.isEmpty else { return dropHeldSelection() }
        heldSelection = (picked, cells, terminalStateSnapshot().viewportRow)
        heldView.frame = bounds
        heldView.isHidden = false
        heldView.needsDisplay = true
        // SwiftTerm lets its highlight go at the next redraw of those cells:
        // the held one shows from then on.
        // Once it has, the timer's work is done: it ticked ten times a second
        // for as long as the selection stayed, and on after the window went (26.12).
        heldTimer?.invalidate()
        let t = Timer(timeInterval: 0.1, repeats: true) { [weak self] timer in
            MainActor.assumeIsolated {
                guard let self, self.heldSelection != nil, self.window != nil else { return timer.invalidate() }
                guard !self.selectionActive else { return }
                self.heldView.needsDisplay = true
                timer.invalidate()
            }
        }
        RunLoop.main.add(t, forMode: .common)
        heldTimer = t
    }

    private(set) var heldTimer: Timer?

    func dropHeldSelection() {
        heldSelection = nil
        heldTimer?.invalidate()
        heldTimer = nil
        if heldView.superview != nil { heldView.isHidden = litCells.isEmpty }
    }

    /// The link whose card is open, lit as if selected.
    private(set) var litCells: [(row: Int, columns: Range<Int>)] = [] {
        didSet {
            heldView.frame = bounds
            heldView.isHidden = litCells.isEmpty && heldSelection == nil
            heldView.needsDisplay = true
        }
    }

    /// The link of the terminal's own text under a right click: an address, or a path to a file here.
    private func linkUnder(_ event: NSEvent) -> (url: URL, cells: [(row: Int, columns: Range<Int>)])? {
        let cell = cellAt(convert(event.locationInWindow, from: nil))
        guard let hit = linkCells(row: cell.row, col: cell.col), let url = LinkCard.url(ofTerminal: hit.link) else { return nil }
        return (url, hit.cells)
    }

    private func openCard(for event: NSEvent) -> Bool {
        guard let cardRows, let controller = enclosingCanvasWindow?.controller else { return false }
        let link = rightClickFromAbove ? nil : linkUnder(event)
        rightClickFromAbove = false
        if let link { rightClickedLink = link.url }
        let card = controller.showRowsCard(cardRows(), for: event)
        if let link {
            litCells = link.cells
            card.onClose = { [weak self] in self?.litCells = [] }
        }
        return true
    }

    /// The held words while SwiftTerm still shows its own selection, or after it dropped it.
    var heldWords: String? {
        guard let held = heldSelection else { return nil }
        if terminalStateSnapshot().viewportRow != held.viewport { dropHeldSelection(); return nil }
        return held.text
    }



    static func contentScrollEvent(_ event: NSEvent) -> NSEvent {
        // Qeepl already consumed Option to route the gesture into this pane.
        // SwiftTerm gives Option a different meaning: bypass the TUI and use
        // local scrollback, which is empty in Codex's alternate screen.
        if event.modifierFlags.contains(.option), let cg = event.cgEvent?.copy() {
            cg.flags.remove(.maskAlternate)
            if let contentEvent = NSEvent(cgEvent: cg) {
                return contentEvent
            }
        }
        return event
    }

    /// Ctrl+Return is macOS's "show context menu" shortcut; in a terminal it
    /// belongs to the program (Claude Code's "ctrl+enter to send now").
    static func isControlReturn(_ event: NSEvent?) -> Bool {
        guard let event, event.type == .keyDown, event.keyCode == 36 || event.keyCode == 76 else { return false }
        return event.modifierFlags.intersection([.control, .command, .option]) == .control
    }

    @available(macOS 15.0, *)
    override func showContextMenuForSelection(_ sender: Any?) {
        if Self.isControlReturn(NSApp.currentEvent), let event = NSApp.currentEvent {
            keyDown(with: event)
            return
        }
        super.showContextMenuForSelection(sender)
    }

    /// The right-click card (every menu at the pointer is the
    /// same card); nil keeps the old system menu.
    var cardRows: (() -> [[CardItem]])?

    override func menu(for event: NSEvent) -> NSMenu? {
        return openCard(for: event) ? nil : super.menu(for: event)
    }

    override func rightMouseDown(with event: NSEvent) {
        if openCard(for: event) { return }
        if let menu {
            NSMenu.popUpContextMenu(menu, with: event, for: self)
        } else {
            super.rightMouseDown(with: event)
        }
    }

    override func rightMouseUp(with event: NSEvent) {
        // The matching down was swallowed by the menu; a lone release would
        // confuse mouse reporting.
        if menu == nil { super.rightMouseUp(with: event) }
    }
}

extension Notification.Name {
    static let qeeplTerminalFontChanged = Notification.Name("QeeplTerminalFontChanged")
    static let qeeplClaudeRuleColorChanged = Notification.Name("QeeplClaudeRuleColorChanged")
    static let qeeplNoteAppearanceChanged = Notification.Name("QeeplNoteAppearanceChanged")
}

final class TerminalPane: NSView, TerminalViewDelegate, PtyProcessDelegate {
    let terminal: TerminalView

    // MARK: - Font size (shared by every terminal, persisted)

    static let fontSizes: [CGFloat] = [11, 12, 13, 14, 16, 18, 20, 24, 28, 32, 36, 40]
    static let defaultFontSize: CGFloat = 13

    static var fontSize: CGFloat {
        get {
            let v = UserDefaults.standard.double(forKey: "TerminalFontSize")
            return v > 0 ? v : defaultFontSize
        }
        set {
            UserDefaults.standard.set(Double(newValue), forKey: "TerminalFontSize")
            NotificationCenter.default.post(name: .qeeplTerminalFontChanged, object: nil)
        }
    }

    /// Keyboard steps retain the familiar sizes, with 8…72 pt slider endpoints.
    /// Larger and smaller text for a terminal's card.
    static func fontCardItems(_ apply: @escaping (TerminalFontChange) -> Void) -> [CardItem] {
        [CardItem(title: L("Larger Text"), symbol: "textformat.size.larger", shortcut: "⌥⌘=") { apply(.step(1)) },
         CardItem(title: L("Smaller Text"), symbol: "textformat.size.smaller", shortcut: "⌥⌘−") { apply(.step(-1)) }]
    }

    static func stepFontSize(_ direction: Int) {
        let current = fontSize
        if direction > 0 {
            fontSize = fontSizes.first(where: { $0 > current }) ?? min(72, current + 1)
        } else {
            fontSize = fontSizes.last(where: { $0 < current }) ?? max(8, current - 1)
        }
    }

    static func font() -> NSFont {
        NSFont.monospacedSystemFont(ofSize: fontSize, weight: .regular)
    }
    var onTitleChange: ((String) -> Void)?
    var onProcessExit: (() -> Void)?
    /// Raw pty output as it arrives, on the main thread (remote bridge tap).
    /// Batched: one call per main-queue turn carries everything parsed since.
    var onOutput: ((Data) -> Void)?
    var onGeometryChange: (() -> Void)?

    var remoteGeometry: [String: Any] {
        let d = terminal.terminalDimensions
        return ["cols": d.cols, "rows": d.rows, "fontSize": Double(terminal.font.pointSize)]
    }
    /// BEL from the program (Claude Code rings when it finishes a turn).
    var onBell: (() -> Void)?
    /// A Claude Code hook event printed into the terminal (remote hooks).
    var onAgentEvent: (([String: Any]) -> Void)?
    /// An agent's own state report (OSC 7501, 0.4.204): state, kind, message;
    /// "clear" when the agent took its report back (it exited).
    var onProgramStatus: ((String, String?, String?) -> Void)?
    private var lastProgramStatus = "clear"
    /// A human typed here (keyboard input, not IPC).
    var onUserInput: (() -> Void)?

    // MARK: - Attention ("Done" chip)

    /// Bytes printed since the chip logic last fired or the user last typed;
    /// a burst of output followed by silence means the work here finished.
    private var burstBytes = 0
    /// When this terminal last printed anything; the transcript of the agent
    /// running here has nearly the same mtime (it writes as it prints).
    private(set) var lastOutputAt = Date.distantPast
    /// The Claude Code conversation running here, as its own hooks report it
    /// (`qeeplctl agent-hook`). Exact, unlike matching transcripts by mtime.
    var claudeSessionID: String? {
        didSet {
            claudeSessionPID = shellPid.flatMap { Self.program(of: $0)?.pid }
            // Claude speaking through its hooks is up: a start mark that gave
            // up on it ("Claude ended before it started") goes.
            if claudeSessionID != nil, programStart?.program == "Claude", trustWatch?.finished ?? true { programStart = nil }
        }
    }
    private var claudeSessionPID: pid_t?
    /// The conversation's JSONL, finished turns and the last answer, from
    /// the hooks: what a linked partner reads (`qeeplctl partner read`).
    var claudeTranscript: String?
    var claudeTurns = 0
    var claudeLastAnswer: String?
    private var remoteAgentSession: SSHAgentSession?
    private var remoteAgentPID: pid_t?
    /// The copy of Claude's file from the server of this ssh terminal (10.12).
    private(set) var remoteTalk: RemoteTalk?
    /// A Claude runs on the server this terminal's ssh is connected to, in a
    /// session of Qeepl's: a note docks to it like to a Claude here.
    private(set) var serverClaude = false
    /// For tests: a server with Claude on it without one.
    func pretendServerClaude() { serverClaude = true }
    /// The program that last reported its state through OSC 7501, lowercased.
    private var programStatusApp: String?

    /// A burst big enough for the "Done" chip is waiting out its quiet period.
    var hasPendingBurst: Bool { burstBytes >= 2048 }
    /// Output is streaming right now (an agent or a build at work): a real
    /// amount since the last keystroke and the latest chunk under 3 s old.
    var isStreaming: Bool { burstBytes >= 1024 && Date().timeIntervalSince(lastOutputAt) < 3 }
    /// Fires when the burst threshold is crossed; arms the controller's
    /// one-shot attention timer (the old always-on 5 s poll woke the CPU 720
    /// times an hour even on a canvas that printed nothing for days).
    var onBurst: (() -> Void)?

    /// True once the terminal printed a real burst (≥ 2 KB) and then stayed
    /// silent for `threshold` seconds; consumes the burst.
    func attentionReady(threshold: TimeInterval = 10, minBurst: Int = 2048) -> Bool {
        guard burstBytes >= minBurst,
              Date().timeIntervalSince(lastOutputAt) >= threshold else { return false }
        burstBytes = 0
        return true
    }

    /// The canvas window id, exported to the shell as `QEEPL_WINDOW_ID`.
    var windowID: String?

    private(set) var startCwd: String
    private var reportedCwd: String?
    private var initialCommand: String?
    private var pendingRestoreCommand: (command: String, at: Date)?

    /// Output right after Qeepl restored this terminal (the history played
    /// back, Claude redrawing its whole conversation on resume) is not a
    /// finished turn: no red "Done" for it (29.11: a terminal looked at long
    /// ago went red again after every update).
    private var attentionQuietUntil = Date.distantPast
    static let restoreQuiet: TimeInterval = 30

    func rememberResumeWhileStarting(_ command: String?) {
        attentionQuietUntil = Date().addingTimeInterval(Self.restoreQuiet)
        pendingRestoreCommand = command.map { ($0, Date()) }
        // The Claude it brings back is this terminal's agent until the person
        // ends it, even if it does not come up this time.
        if let command, Self.claudeCommand(command) != nil { lastAgentCommand = (command, Date()) }
        if let command, command.contains(SSHSession.marker) { managedSSH = ManagedSSH(command: command, mark: totalOutput, floor: totalOutput) }
        if let command { watchLoading(command) }
        // A Claude started again by Qeepl answers its folder trust dialog (0.4.186).
        if let command, Self.claudeCommand(command) != nil { watchTrustDialog() }
        // A Codex shows its start in the header too.
        else if let command, Self.isCodexCommand(command) { watchStart(program: "Codex") }
    }

    /// Picks "Yes, I trust this folder" for a Claude this terminal is starting
    /// (a restore, an unlock, a preset): I trust my own folders, the home
    /// one asks again every session (0.4.186, presets 0.4.190).
    func watchTrustDialog() { watchStart(program: "Claude") }

    /// Watches the program this terminal starts until it draws its screen:
    /// the header shows how it goes (`programStart`), and a Claude gets its
    /// trust dialog answered.
    func watchStart(program: String) {
        trustWatch?.stop()
        let since = Date()
        let claude = program == "Claude"
        let watch = RestoreTrustWatch(
            label: String((windowID ?? "terminal").prefix(8)), message: claude ? wakeMessage : nil, now: since,
            screen: { [weak self] in
                guard let t = self?.terminal else { return "" }
                return t.visibleRowsText(0..<max(0, t.terminalDimensions.rows)).joined(separator: "\n")
            },
            send: { [weak self] text in self?.sendRaw(Data(text.utf8)) },
            frozen: { [weak self] in self?.isFrozen ?? true },
            isUp: claude ? RestoreTrust.claudeIsUp : RestoreTrust.codexIsUp,
            running: { [weak self] in
                // Only the program itself: the shell's own start runs helpers
                // (a prompt, an env manager), and one gone was taken for the
                // program ending before it was up (10.12, a thaw under load).
                guard let pid = self?.shellPid, let p = Self.program(of: pid) else { return false }
                return Self.isStarting(program, comm: p.comm)
            },
            touched: { [weak self] in (self?.typedAt ?? .distantPast) > since },
            answers: claude)
        watch.onPhase = { [weak self] phase in self?.programStart = phase.map { ($0, program) } }
        trustWatch = watch
        programStart = (.starting, program)
        if claude { wakeMessage = nil }
    }

    /// Whether a process is the program a start waits for.
    static func isStarting(_ program: String, comm: String) -> Bool {
        let name = comm.lowercased()
        switch program {
        case "Claude": return name.contains("claude")
        case "Codex": return name.contains("codex") || name == "node"
        default: return true
        }
    }

    /// What a waking terminal shows over itself until its program is up (0.4.477).
    private var loadingWatch: LoadingWatch?
    private(set) var loading: LoadingMoment? {
        didSet { if loading != oldValue { enclosingCanvasWindow?.loading = loading } }
    }

    private func watchLoading(_ command: String) {
        loadingWatch?.stop()
        loadingWatch = nil
        let program: String
        if command.contains(SSHSession.marker) || command.hasPrefix("ssh ") || command.hasPrefix("'ssh'") { program = "ssh" }
        else if Self.claudeCommand(command) != nil { program = "Claude" }
        else if Self.isCodexCommand(command) { program = "Codex" }
        else { return }
        loadingWatch = LoadingWatch(
            program: program,
            running: { [weak self] in
                guard let pid = self?.shellPid, let child = Self.program(of: pid) else { return false }
                return program == "ssh" ? Self.processName(of: child) == "ssh" : Self.isStarting(program, comm: child.comm)
            },
            output: { [weak self] in self?.totalOutput ?? 0 },
            screen: { [weak self] in
                guard let t = self?.terminal else { return "" }
                return t.visibleRowsText(0..<max(0, t.terminalDimensions.rows)).joined(separator: "\n")
            },
            frozen: { [weak self] in self?.isFrozen ?? true },
            gone: { Self.resumedID(command) != nil && Self.resumedTranscript(command) == nil },
            report: { [weak self] in self?.loading = $0 })
    }

    /// The person put the failed card away (a key on it): a later failure shows again.
    func forgetLoadingFailure() {
        if loading?.failure != nil { loading = nil }
    }

    /// How the program Qeepl started here is getting on, until it is up.
    var programStart: (phase: ProgramStart, program: String)? {
        didSet { enclosingCanvasWindow?.programStart = programStart }
    }

    /// What to tell a Claude whose work a restart cut, once its trust
    /// dialog is answered (`AgentWork.wakeMessage`, set by the restore).
    var wakeMessage: String?
    private var trustWatch: RestoreTrustWatch?

    /// The persistent ssh of this terminal (`# qeepl-session:`, 0.4.143):
    /// seen alive, or started by a restore. It stays the restore command
    /// after the connection drops (a sleeping Mac, Wi-Fi, a restart before
    /// the network is up) until the person ends it: tmux prints `[exited]`
    /// or `[detached`, ssh `Connection to <host> closed.`, or the shell runs
    /// something else.
    private var managedSSH: ManagedSSH?
    struct ManagedSSH {
        var command: String
        /// `totalOutput` when it was last seen alive, and when that was.
        var mark: UInt64
        /// Nothing before this belongs to it: the history of an earlier run
        /// can end in an old goodbye.
        var floor: UInt64
        var seenAt = Date()
    }

    private func sshSeenAlive(_ command: String) {
        managedSSH = ManagedSSH(command: command, mark: totalOutput,
                                floor: managedSSH.flatMap { $0.command == command ? $0.floor : nil } ?? totalOutput)
    }

    /// The person typed in this terminal around the end of its ssh or since:
    /// only then can the end be theirs. A quit from the Dock ended ssh with a
    /// signal, it said "Connection to … closed." as after an exit, and the
    /// window came back as a bare shell (0.4.450).
    private func personTyped(around m: ManagedSSH) -> Bool {
        typedAt.map { $0 > m.seenAt.addingTimeInterval(-15) } ?? false
    }
    /// The persistent ssh is gone and is being started again (0.4.150):
    /// since when, attempts so far, the next one, output count at the last.
    private(set) var sshDrop: (at: Date, attempts: Int, next: Date, sentAt: UInt64?)?
    /// Last time the person typed in this terminal (`isTyping`).
    /// The person typed in this shell (keys, not the terminal answering queries).
    private(set) var typedAt: Date?

    /// Every 2 s (`JobWatch`): the persistent ssh the network dropped is
    /// typed into the shell again. True when it was.
    @discardableResult
    func reconnectDroppedSSH(now: Date = Date(), networkUp: Bool = true) -> Bool {
        guard !isFrozen, process.running, let pid = shellPid, let m = managedSSH else { sshDrop = nil; return false }
        if let child = Self.program(of: pid) {
            guard Self.processName(of: child) == "ssh" else {
                // The person runs something else in this shell now. Without
                // them it is the prompt's own helper (git, an env manager).
                if personTyped(around: m) { managedSSH = nil; sshDrop = nil }
                return false
            }
            if let d = sshDrop, let sent = d.sentAt {
                // Back when tmux drew its screen: more than the echo of the command.
                if totalOutput > sent + UInt64(m.command.utf8.count + 1024) {
                    Log.info("terminal", "\(windowID?.prefix(8) ?? "?") ssh is back after \(d.attempts) attempt(s)")
                    sshDrop = nil
                }
            }
            if sshDrop == nil { sshSeenAlive(m.command) }
            return false
        }
        // A restore or wake types the ssh itself; give it time to start.
        if let p = pendingRestoreCommand, now.timeIntervalSince(p.at) < 20 { return false }
        guard let command = droppedSSH() else { sshDrop = nil; return false }
        var d = sshDrop ?? (at: now, attempts: 0, next: now, sentAt: nil)
        defer { sshDrop = d }
        if let typedAt, typedAt > d.at { return false }
        guard networkUp, now >= d.next, d.attempts < Self.reconnectAttempts else { return false }
        // Ctrl-U first: keys pressed while ssh was dying may sit in the line.
        send(text: "\u{15}" + command + "\n")
        sshSeenAlive(command)
        d.sentAt = totalOutput
        d.next = now.addingTimeInterval(Self.reconnectDelays[min(d.attempts, Self.reconnectDelays.count - 1)])
        d.attempts += 1
        Log.info("terminal", "\(windowID?.prefix(8) ?? "?") ssh dropped by the network, connecting again (attempt \(d.attempts))")
        return true
    }

    /// Codex updated itself at launch ("Update ran successfully! Please
    /// restart Codex.") and left the person at a bare shell (07.12: they had
    /// to type codex again by hand). The command that started it, and when
    /// the update said so.
    private(set) var codexUpdated: (command: String, at: Date)?
    static let codexUpdatedLine = Array("Please restart Codex".utf8)

    /// Output: Codex said it updated itself.
    func noteCodexUpdate(_ chunk: Data) {
        guard chunk.count >= Self.codexUpdatedLine.count,
              chunk.range(of: Data(Self.codexUpdatedLine)) != nil,
              // Said by Codex itself, not a file someone printed.
              runsCodex || knownAgentKind == "codex" else { return }
        let saved = lastAgentCommand.map(\.command).flatMap { Self.isCodexCommand($0) ? $0 : nil }
        let argv = shellPid.flatMap { Self.program(of: $0) }.flatMap { Self.processLaunchInfo(pid: $0.pid)?.argv }
        codexUpdated = (Self.commandAfterCodexUpdate(saved: saved, argv: argv), Date())
        Log.info("terminal", "\(windowID?.prefix(8) ?? "?") Codex updated itself, starting it again")
    }

    /// What starts Codex again after its own update. A save names a Codex
    /// with no known conversation "codex resume --last" (a fresh `codex`
    /// too): typed after the update it opened the newest conversation of
    /// the folder, someone else's (23.12, Lota Helper in a new Codex). Only
    /// a Codex the person started with `resume` resumes again.
    static func commandAfterCodexUpdate(saved: String?, argv: [String]?) -> String {
        guard let saved else { return "codex" }
        let guess = " resume --last"
        guard saved.hasSuffix(guess), argv?.contains("resume") != true else { return saved }
        return String(saved.dropLast(guess.count))
    }

    /// Every 2 s (`JobWatch`): once the shell is back at its prompt after
    /// Codex's own update, Codex is typed again. Not when the person typed
    /// since, and not after a minute.
    @discardableResult
    func restartCodexAfterUpdate(now: Date = Date()) -> Bool {
        guard let u = codexUpdated else { return false }
        guard !isFrozen, process.running, now.timeIntervalSince(u.at) < 60,
              typedAt.map({ $0 < u.at }) ?? true else { codexUpdated = nil; return false }
        guard busyReason() == nil else { return false }
        codexUpdated = nil
        // Ctrl-U first: the terminal's answer to Codex's last query lands in
        // the shell's line once Codex is gone ("65;4;1;2;6;21;22;17;28c").
        send(text: "\u{15}" + u.command + "\n")
        watchStart(program: "Codex")
        return true
    }

    /// The network is back or the Mac woke up: try again soon, from the start.
    func networkCameBack(now: Date = Date()) {
        guard var d = sshDrop else { return }
        d.attempts = 0
        d.next = now.addingTimeInterval(3)
        sshDrop = d
    }

    /// Words that say the person ended the remote session (not the network).
    /// `typed`: they typed here about then; ssh's goodbye alone proves nothing.
    static func sshEndedByPerson(_ output: Data, typed: Bool = true) -> Bool {
        var text = String(decoding: output, as: UTF8.self)
        text = text.replacingOccurrences(of: "\u{1b}\\[[0-9;?]*[ -/]*[@-~]", with: "", options: .regularExpression)
        let network = ["closed by remote host", "Broken pipe", "timed out", "Connection reset", "Read from remote host",
                       "not responding", "Network is unreachable", "No route to host", "Host is down",
                       "Could not resolve hostname", "Connection refused"]
        func last(_ words: [String]) -> String.Index? {
            words.compactMap { text.range(of: $0, options: .backwards)?.lowerBound }.max()
        }
        let net = last(network)
        // tmux says the session ended (the person left its shell or detached):
        // that counts unless the network failed after it (a reconnect that failed).
        if let tmux = last(["[exited]", "[detached", "[server exited]"]) { return net.map { $0 < tmux } ?? true }
        // A server without tmux: ssh's own goodbye, and no network trouble at
        // all. ssh prints "Connection to … closed." after a reset by peer too.
        guard typed, text.range(of: "Connection to [^ \\r\\n]+ closed\\.", options: .regularExpression) != nil else { return false }
        return net == nil
    }

    private(set) var process: PtyProcess!
    private var lastWinSize = winsize()

    /// Recent raw output, replayed to a freshly attached remote mirror so it
    /// renders the current screen instead of starting blank. Persisted across
    /// restarts (0.3.14): a restored terminal replays it before the fresh
    /// shell prints its first prompt.
    private var ring = OutputRing(cap: SessionStore.scrollbackCap)
    /// Contiguous copy of the recent output (mirror snapshot, scrollback
    /// save): built on demand, the hot path only appends chunks.
    var outputRing: Data { ring.data() }

    /// Output arrived since the last scrollback save to disk; the periodic
    /// persist pass skips clean terminals.
    var scrollbackDirty = false
    /// Bytes ever put into the ring, and how many of them are on disk: the
    /// difference is what the next save appends.
    private(set) var totalOutput: UInt64 = 0
    var savedOutput: UInt64 = 0

    /// Replays scrollback saved by a previous run, then resets every screen
    /// mode the dead session may have left on (alt screen, mouse reporting,
    /// synchronized output, focus events...): the fresh shell must render
    /// below the restored history, not inside a stale TUI state. Call before
    /// start(), so the prompt lands after the history.
    func replaySaved(_ data: Data, live: Bool = false) {
        guard !data.isEmpty else { return }
        attentionQuietUntil = Date().addingTimeInterval(Self.restoreQuiet)
        if live {
            replayLive(data)
            return
        }
        // Replayed history can contain terminal queries (DA, OSC color
        // reports); the engine answers them through send(source:), and those
        // answers would land as garbage in the NEW shell's input line: they
        // broke the resume command under them. Suppress responses while the
        // replay parses (it may finish asynchronously, hence the grace).
        replaying = true
        let data = Self.collapsingMarkers(data)
        var bytes = [UInt8](data)
        // A history that ends in the previous run's marker with nothing
        // shown after it gets no second marker: across restarts they piled
        // up into a screen of "restored" lines (0.4.70).
        let reset = Self.endsWithBareMarker(data) ? Self.replayModes : Self.replayReset
        bytes.append(contentsOf: Array(reset.utf8))
        terminal.feed(byteArray: bytes[...])
        modes.reset()
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.6) { [weak self] in
            self?.replaying = false
        }
        ring.append(Data(bytes))
        totalOutput += UInt64(bytes.count)
        // The saved history is already on disk; only the reset tail and the
        // "restored" marker are new and get appended on the next save.
        savedOutput = totalOutput - UInt64(reset.utf8.count)
        scrollbackDirty = true
        if let m = managedSSH { managedSSH = ManagedSSH(command: m.command, mark: totalOutput, floor: totalOutput) }
    }

    private var replaying = false

    /// The history of a shell that is still running (0.4.195): no reset and
    /// no "restored" line, its program goes on drawing where it was.
    private func replayLive(_ data: Data) {
        replaying = true
        terminal.feed(byteArray: [UInt8](data)[...])
        modes.feed(data)
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.6) { [weak self] in
            self?.replaying = false
        }
        ring.append(data)
        totalOutput += UInt64(data.count)
        savedOutput = totalOutput
    }

    /// The saved history ends where a clean quit stopped reading.
    static func endsDetachedCleanly(_ data: Data) -> Bool {
        data.suffix(detachMark.utf8.count) == Data(detachMark.utf8)
    }

    private static let replayModes = "\u{1b}[<u\u{1b}[?2026l\u{1b}[?1049l\u{1b}[?1004l"
        + "\u{1b}[?1000l\u{1b}[?1002l\u{1b}[?1003l\u{1b}[?1006l\u{1b}[?2004l"
        + "\u{1b}[?25h\u{1b}[0m\u{1b}[r\u{1b}[9999;1H"
    private static let restoredMarker = "\u{1b}[2m── restored ──\u{1b}[0m\r\n"
    private static let replayReset = replayModes + "\r\n" + restoredMarker

    /// Histories saved before 0.4.70 hold runs of bare markers; one is enough.
    private static func collapsingMarkers(_ data: Data) -> Data {
        let marker = Data(restoredMarker.utf8)
        var run = marker; run.append(Data((replayModes + "\r\n").utf8)); run.append(marker)
        guard data.range(of: run) != nil else { return data }
        var out = data
        while let r = out.range(of: run) {
            out.replaceSubrange(r, with: marker)
        }
        return out
    }

    /// True when nothing visible follows the last "restored" marker: only
    /// escape sequences and whitespace (a shell that died before printing).
    private static func endsWithBareMarker(_ data: Data) -> Bool {
        let marker = Data(restoredMarker.utf8)
        guard let r = data.range(of: marker, options: .backwards) else { return false }
        var inEscape = false
        for b in data[r.upperBound...] {
            if inEscape {
                if (0x40...0x7E).contains(b), b != 0x5B { inEscape = false }
                continue
            }
            if b == 0x1B { inEscape = true; continue }
            if b <= 0x20 { continue }
            return false
        }
        return true
    }

    init(cwd: String?, command: String? = nil) {
        self.startCwd = cwd ?? FileManager.default.homeDirectoryForCurrentUser.path
        self.initialCommand = command
        self.terminal = PaneTerminalView.make()
        super.init(frame: .zero)

        wantsLayer = true
        isLight = TerminalAppearance.light
        let look = TerminalLook.of(light: isLight)
        layer?.backgroundColor = look.background.cgColor

        terminal.terminalDelegate = self
        (terminal as? PaneTerminalView)?.beforePointerInput = { [weak self] in
            self?.recoverShellMouseModes()
        }
        (terminal as? PaneTerminalView)?.claudeSession = { [weak self] in self?.knownClaudeSession() }
        (terminal as? PaneTerminalView)?.pasteToServer = { [weak self] in self?.pasteToServer() ?? false }
        terminal.font = Self.font()
        terminal.optionAsMetaKey = true
        look.apply(to: terminal, notify: false)

        tap.terminal = terminal
        process = PtyProcess(delegate: self)

        terminal.menu = makeContextMenu()
        // Light or dark terminals live in Settings (29.11: the row was here on
        // this Mac's terminals and missing on the other Mac's).
        (terminal as? PaneTerminalView)?.cardRows = { [weak self, weak terminal] in
            var rows: [[CardItem]] = []
            if let t = terminal as? PaneTerminalView { rows.append(t.editCardItems()) }
            rows.append(TerminalPane.fontCardItems { $0.applyLocally() })
            if let w = self?.enclosingCanvasWindow { rows.append(w.windowCardItems()) }
            return rows
        }
        NotificationCenter.default.addObserver(self, selector: #selector(fontChanged),
                                               name: .qeeplTerminalFontChanged, object: nil)
        NotificationCenter.default.addObserver(self, selector: #selector(appearanceChanged),
                                               name: .qeeplTerminalAppearanceChanged, object: nil)

        // Frames, not constraints: inside the zoomed canvas Auto Layout
        // re-aligns solved frames to physical screen pixels, so at zoom ≠ 1
        // every magnification change buys a layout pass per terminal (the
        // macOS 26/27 per-cycle pass budget that killed the notes), and a
        // fractional width flapping across a cell boundary storms the pty
        // with SIGWINCH. The pane's frame is always integral, so these
        // insets stay integral too.
        addSubview(terminal)
        promptMarks.terminal = terminal
        promptMarks.transcriptPath = { [weak self] in self?.claudeTranscript }
        promptMarks.revision = { [weak self] in self?.totalOutput ?? 0 }
        promptMarks.light = isLight
        addSubview(promptMarks, positioned: .above, relativeTo: terminal)
        simple = SimpleViewDriver(terminal: terminal, marks: promptMarks, in: self)
        simple.enabled = { [weak self] in self?.showsSimple ?? false }
        simple.view.folder = { [weak self] in self?.resumableChildCwd() ?? self?.currentWorkingDirectory() }
        // Claude on a server: its full paths are files there.
        simple.view.remoteWindow = { [weak self] in
            guard let w = self?.enclosingCanvasWindow, w.sshHost != nil else { return nil }
            return w.id
        }
        simple.agentQuit = { [weak self] in self?.shellOwnsForeground ?? false }
        simple.starting = { [weak self] in
            guard let self, !self.isFrozen, let start = self.programStart, start.phase == .starting else { return nil }
            return start.program
        }
        simple.stamp = { [weak self] in
            guard let self, let path = self.conversationPath() else { return "" }
            let changed = FileChanges.shared.revision(of: path).map { "r\($0)" }
                ?? "s\(((try? FileManager.default.attributesOfItem(atPath: path))?[.size] as? NSNumber)?.uint64Value ?? 0)"
            // Its agents at work are listed under the conversation (12.12).
            let agents = self.subagents.map { $0.id + $0.description }.joined(separator: ",")
            return "\(self.totalOutput)|\(changed)|\(self.enclosingCanvasWindow?.agentState ?? .idle)|\(path)|\(agents)"
        }
        simple.turns = { [weak self] in
            guard let self, let path = self.codexTranscriptPath() ?? self.agyTranscriptPath() ?? self.claudeTranscript else { return nil }
            // Read on only when the file changed (01.12: asking its size on
            // every look was 3% of the Pro's main thread during a pan).
            let revision = FileChanges.shared.revision(of: path)
            if revision == nil || self.followed?.path != path || self.followed?.revision != revision {
                guard self.follow(path) else { return [] }
                self.followed = (path, revision)
            }
            self.noteUnreadFile(path)
            // The other Mac's copy of this window learns the conversation as
            // soon as it is read here, not at Claude's next output: an idle
            // Claude after a restart left it the plain terminal (29.11, a window).
            self.shareTalk()
            // Built again only when the file brought new lines or the agent
            // started or stopped: from thousands of messages on every output
            // it was a third of the Pro's main thread while agents worked,
            // and the canvas stuttered (30.11).
            let working = self.enclosingCanvasWindow?.agentState == .working
            var turns: [SimpleTurn]
            if let kept = self.keptTurns, kept.revision == self.transcript.revision, kept.working == working { turns = kept.turns }
            else {
                turns = SimpleTranscript.turns(self.transcript.messages, working: working)
                self.keptTurns = (self.transcript.revision, working, turns)
            }
            // Claude's agents at work, as the jobs chip last saw them (12.12):
            // Claude Code lists them under its box, the simple view under the
            // conversation.
            if !self.subagents.isEmpty, !turns.isEmpty { turns[turns.count - 1].agents = self.subagents }
            return turns
        }
        simple.light = { [weak self] in self?.isLight ?? false }
        simple.reading = { [weak self] in self?.transcript.isReading ?? false }
        simple.queuedWhole = { [weak self] in self?.transcript.queued ?? [] }
        simple.send = { [weak self] data in self?.sendRaw(data) }
        // Reply's quote goes with the prompt through `qeeplctl link-context`,
        // which a Claude reporting through Qeepl's hooks runs.
        // Claude on a server has no such hook: the quote goes into its box.
        simple.quotesThroughHook = { [weak self] in
            guard let self, self.remoteCopy == nil else { return false }
            if self.enclosingCanvasWindow?.hookDriven == true { return true }
            // The flag lives in memory: after Qeepl restarts (an update) it
            // is back only with the agent's next hook, and a Reply to an idle
            // Claude went into its box as "> " lines (11.12, Autopia). Its
            // settings tell the same.
            return self.runsClaude && (self.claudeTranscriptPath().map(ClaudeHooks.promptHookInstalled(transcript:)) ?? false)
        }
        simple.inTurn = { [weak self] in [.working, .asking].contains(self?.enclosingCanvasWindow?.agentState ?? .idle) }
        simple.codexVersion = { [weak self] in
            self?.codexTranscriptPath().map { CodexSessions.version(ofRollout: $0) ?? "?" }
        }
        simple.codexStatus = { [weak self] in self?.codexLimits() }
        simple.label = { [weak self] in String(self?.enclosingCanvasWindow?.id.prefix(8) ?? "") }
        (terminal as? PaneTerminalView)?.cleanCopy = { [weak self] raw, cols in
            CleanCopy.text(raw, cols: cols, messages: self?.claudeTranscript.map { ClaudeTranscript.messages(path: $0) } ?? [])
        }
        simple.copyFromFile = { [weak self] words in
            guard let path = self?.claudeTranscript else { return nil }
            return CleanCopy.fromTranscript(words, messages: ClaudeTranscript.messages(path: path))
        }
        layoutTerminal()
    }

    /// Your prompts as ticks on the right edge and the one being answered
    /// pinned on top while you read back.
    let promptMarks = PromptMarksView()

    private func layoutTerminal() {
        terminal.frame = NSRect(x: 6, y: 4,
                                width: max(0, bounds.width - 8),
                                height: max(0, bounds.height - 8))
        promptMarks.frame = terminal.frame
        simple?.place()
    }

    // MARK: - Simple view (0.4.241)

    /// Prompts, Claude's words and answers over the top of a Claude
    /// terminal; Claude's own bottom (input box, model, limits) stays.
    private(set) var simple: SimpleViewDriver!

    /// Reply's quote from a mirror on the other Mac, for this Claude's next prompt.
    func quoteArrived(_ words: String) { simple?.quoteArrived(words) }
    static let simpleDefaultsKey = "terminals.simpleView"
    /// Off unless the person turned it on in Settings (29.11: it is still being
    /// tried out; Kostya's two Macs have it on by their own setting).
    static var simpleEnabled: Bool {
        // QEEPL_SIMPLE=0/1 for a test copy: the setting is shared with the working copy.
        // Qeepl Pro (05.12): the choice stays when Pro ends and comes back with it.
        get { ProcessInfo.processInfo.environment["QEEPL_SIMPLE"].map { $0 == "1" } ?? ((UserDefaults.standard.object(forKey: simpleDefaultsKey) as? Bool ?? false) && Licensing.pro) }
        set { UserDefaults.standard.set(newValue, forKey: simpleDefaultsKey) }
    }
    var showsSimple: Bool { Self.simpleEnabled }
    private let transcript = TranscriptFollower()
    /// The turns last built from `transcript`, for its revision and whether the agent worked.
    private var keptTurns: (revision: Int, working: Bool, turns: [SimpleTurn])?

    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        simple?.windowChanged(window)
        // A start watched before the window was on the canvas (a restore).
        if programStart != nil { enclosingCanvasWindow?.programStart = programStart }
        if loading != nil { enclosingCanvasWindow?.loading = loading }
    }

    // MARK: - The conversation for the other Mac (0.4.245)

    private var talkCheckedAt = Date.distantPast
    private var talkCheck: DispatchWorkItem?
    private var talkSent: (count: Int, last: String)?

    /// The last turns of this terminal's Claude, as the mirror on the other Mac needs them.
    func recentTalk() -> [ClaudeTranscript.Message]? {
        // Found here even when this window is asleep or out of sight: the
        // Air with its screen off still owes the Pro its conversations (29.11).
        // Still being read, it goes with `shareTalk` once it is here.
        guard let path = conversationPath(), follow(path) else { return nil }
        return SimpleTranscript.recent(transcript.messages)
    }

    /// Reads the conversation on; false while a long file is being read for the first time.
    private func follow(_ path: String) -> Bool {
        transcript.follow(path, first: !terminal.visibleRect.isEmpty) { [weak self] in
            guard let self else { return }
            // What was written meanwhile is read on at this look.
            self.followed = nil
            self.simple.conversationRead()
            self.shareTalk()
        }
    }

    /// After output, at most twice a second: new words of Claude's go to the
    /// other Mac's mirror, whose simple view has no file of its own.
    private func shareTalk() {
        guard RemoteBridge.shared.hasSubscribers, conversationPath() != nil else { return }
        let wait = 0.5 - Date().timeIntervalSince(talkCheckedAt)
        guard wait <= 0 else {
            guard talkCheck == nil else { return }
            let work = DispatchWorkItem { [weak self] in self?.talkCheck = nil; self?.shareTalk() }
            talkCheck = work
            DispatchQueue.main.asyncAfter(deadline: .now() + wait, execute: work)
            return
        }
        talkCheckedAt = Date()
        guard let w = enclosingCanvasWindow, !w.isMirror, let talk = recentTalk() else { return }
        let sig = (transcript.messages.count, talk.last?.text ?? "")
        guard talkSent.map({ $0.count != sig.0 || $0.last != sig.1 }) ?? true else { return }
        talkSent = sig
        RemoteBridge.shared.talkChanged(w, talk)
    }

    override func layout() {
        layoutTerminal()
        super.layout()
    }

    override func resizeSubviews(withOldSize oldSize: NSSize) {
        super.resizeSubviews(withOldSize: oldSize)
        layoutTerminal()
    }

    // MARK: - Context menu

    private func makeContextMenu() -> NSMenu {
        let menu = NSMenu()
        menu.delegate = AutoFillStripper.shared
        let sizeItem = NSMenuItem(title: L("Font Size"), action: nil, keyEquivalent: "")
        sizeItem.submenu = MenuSliderView.fontMenu(value: { Double(Self.fontSize) },
                                                    onChange: { $0.applyLocally() })
        menu.addItem(sizeItem)
        menu.addItem(.separator())
        menu.addItem(lockWindowMenuItem())
        return menu
    }

    /// The pty winsize follows automatically: the font setter recomputes
    /// cols/rows and fires sizeChanged.
    @objc private func fontChanged() {
        terminal.font = Self.font()
    }

    // MARK: - Light or dark (0.4.94)

    /// The look this terminal paints; follows `TerminalAppearance.light`.
    private(set) var isLight = false
    /// The window repaints its chrome to match.
    var onLookChange: (() -> Void)?

    @objc private func appearanceChanged() {
        applyLook(light: TerminalAppearance.light)
    }

    func applyLook(light: Bool) {
        guard light != isLight else { return }
        isLight = light
        (terminal as? PaneTerminalView)?.paintsLight = light
        promptMarks.light = light
        let look = TerminalLook.of(light: light)
        layer?.backgroundColor = look.background.cgColor
        look.apply(to: terminal, notify: true)
        redrawProgram()
        onLookChange?()
    }


    required init?(coder: NSCoder) { fatalError("init(coder:) is not supported") }

    func start() {
        var env = ProcessInfo.processInfo.environment
        // The app itself is often launched from an agent session (Claude Code,
        // Codex). Their session markers must not leak into user shells: a
        // `claude` started here would think it is a nested child session and
        // disable transcript saving.
        for key in env.keys where key.hasPrefix("CLAUDE") || key.hasPrefix("CODEX") {
            env.removeValue(forKey: key)
        }
        // Claude Code's fullscreen renderer draws on the alternate screen with
        // its own scrolling: the simple view reads the classic one, and Claude
        // kept offering the switch ("fullscreen_upsell"). Classic in Qeepl.
        env["CLAUDE_CODE_DISABLE_ALTERNATE_SCREEN"] = "1"
        // A request lost on a bad line stands for 3 minutes before Claude
        // asks again (2.1.346, recorded 14.12). A minute is plenty for the
        // first byte, and the second try waits 10 minutes, so an API that is
        // only slow loses nothing but one repeat. An `env` in Claude's own
        // settings still wins.
        env["CLAUDE_STREAM_FIRST_BYTE_TIMEOUT_MS"] = "60000"
        env["TERM"] = "xterm-256color"
        env["COLORTERM"] = "truecolor"
        env["TERM_PROGRAM"] = "Qeepl"
        env["QEEPL"] = "1"
        // ssh forwards LC_* by default (SendEnv/AcceptEnv LANG LC_*): Claude
        // Code hooks on a server see it and report back over the tty.
        env["LC_QEEPL"] = "1"
        // Claude Code hooks tag their reports with it (`qeeplctl agent-hook`).
        if let windowID { env["QEEPL_WINDOW_ID"] = windowID }
        if env["LANG"] == nil { env["LANG"] = "en_US.UTF-8" }
        // Make qeeplctl reachable from inside every shell so agents can
        // open windows and drive the camera themselves.
        if let ctl = Self.ctlDirectory() {
            let path = env["PATH"] ?? "/usr/bin:/bin:/usr/sbin:/sbin"
            if !path.split(separator: ":").contains(Substring(ctl)) {
                env["PATH"] = path + ":" + ctl
            }
        }
        let envList = env.map { "\($0.key)=\($0.value)" }

        // The first sizeChanged may not have arrived yet (layout is lazy);
        // fall back to the engine's current geometry so the shell never
        // spawns with a 0x0 window.
        if lastWinSize.ws_col == 0 {
            let d = terminal.terminalDimensions
            lastWinSize = winsize(ws_row: UInt16(max(d.rows, 4)),
                                  ws_col: UInt16(max(d.cols, 20)),
                                  ws_xpixel: 0, ws_ypixel: 0)
        }

        process.start(executable: "/bin/zsh", args: [], environment: envList,
                      execName: "-zsh", currentDirectory: startCwd, keeperID: windowID)
        // The shell outlives this Qeepl from now on (0.4.195).
        if let windowID, let pid = shellPid, !process.startedByKeeper {
            PtyKeeper.shared.keep(id: windowID, pid: pid, fd: process.childfd)
        }

        if let command = initialCommand, !command.isEmpty {
            // The pty buffers input written before the shell is ready,
            // so the command runs as the first line of the session.
            sendWhenConversationFree(command, deadline: Date().addingTimeInterval(15))
        }
    }

    /// After a restart the previous Claude of the same conversation can
    /// still be shutting down. A resume that starts next to it prints
    /// "Remote Control not started here · another Claude Code … already has
    /// Remote Control" and the old one answers "Automatic replies … moved".
    /// So the resume waits (up to 15 s) until no live process holds the id.
    private func sendWhenConversationFree(_ command: String, deadline: Date) {
        if let id = CanvasViewController.pinnedClaudeID(command),
           Self.liveClaudeHolds(id), Date() < deadline {
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.5) { [weak self] in
                self?.sendWhenConversationFree(command, deadline: deadline)
            }
            return
        }
        send(text: command + "\n")
    }

    /// Claude Code keeps one `~/.claude/sessions/<pid>.json` per running
    /// process with its sessionId.
    static func liveClaudeHolds(_ sessionID: String) -> Bool {
        let dir = FileManager.default.homeDirectoryForCurrentUser
            .appendingPathComponent(".claude/sessions")
        guard let files = try? FileManager.default.contentsOfDirectory(atPath: dir.path) else { return false }
        for name in files where name.hasSuffix(".json") {
            guard let data = try? Data(contentsOf: dir.appendingPathComponent(name)),
                  let obj = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
                  obj["sessionId"] as? String == sessionID,
                  let pid = obj["pid"] as? Int32, pid > 0 else { continue }
            if kill(pid, 0) == 0 || errno == EPERM { return true }
        }
        return false
    }

    /// Writes into the shell's stdin, exactly as if typed (IPC `input`,
    /// initial `--cmd`, remote mirrors).
    func send(text: String) {
        process.send(data: ArraySlice(Array(text.utf8)))
    }

    func sendRaw(_ data: Data) {
        // Includes packets sent by remote mirrors. A reset can already be on
        // its way to the mirror while an older mouse packet is still in flight.
        if TerminalMouseInput.isReport(data), shellOwnsForeground {
            // SwiftTerm can invoke send(source:) while holding its nonrecursive
            // parser lock. Drop the packet now; feed the reset after it releases.
            DispatchQueue.main.async { [weak self] in self?.recoverShellMouseModes() }
            return
        }
        process.send(data: ArraySlice([UInt8](data)))
    }

    private var shellOwnsForeground: Bool {
        guard !isFrozen, let pid = shellPid, process.childfd >= 0,
              tcgetpgrp(process.childfd) == getpgid(pid) else { return false }
        // `exec claude`/`exec ssh` keeps the original shell PID and PGID.
        // Check the executable too, rather than resetting a live application.
        var path = [CChar](repeating: 0, count: 4 * Int(MAXPATHLEN))
        guard proc_pidpath(pid, &path, UInt32(path.count)) > 0 else { return false }
        return ["zsh", "bash", "sh", "fish", "dash", "ksh", "tcsh", "csh"]
            .contains(URL(fileURLWithPath: String(cString: path)).lastPathComponent)
    }

    private func recoverShellMouseModes() {
        guard terminal.currentMouseMode != .off, shellOwnsForeground else { return }
        // Go through the regular output tap so the reset also reaches mirrors
        // and saved history. No clear-screen, alternate-buffer switch or input
        // is sent to the shell; the transcript and user's command stay intact.
        dataReceived(slice: Array(TerminalMouseInput.reset.utf8)[...])
    }

    func terminate() {
        if let windowID { PtyKeeper.shared.drop(id: windowID) }
        stopRemoteTalk()
        process.terminate()
    }

    // MARK: - Live across restarts (0.4.195)

    /// Restore of a window whose shell the keeper still holds: the history
    /// was replayed (`replaySaved(_:live:)`), now read on from the live pty.
    func adopt(fd: Int32, pid: pid_t, pending: Data = Data(), cleanDetach: Bool, savedCommand: String? = nil) {
        attentionQuietUntil = Date().addingTimeInterval(Self.restoreQuiet)
        // Its ssh may have ended meanwhile: `reconnectDroppedSSH` brings it back.
        if let savedCommand, savedCommand.contains(SSHSession.marker) { sshSeenAlive(savedCommand) }
        // What it printed while no Qeepl read it comes first, then the pty.
        if !pending.isEmpty {
            dataReceived(slice: [UInt8](pending)[...])
            drainTap()
        }
        process.adopt(fd: fd, pid: pid)
        Log.info("window", "terminal \((windowID ?? "?").prefix(8)) reads on from its live shell \(pid)"
                 + (pending.isEmpty ? "" : ", \(pending.count) bytes printed meanwhile")
                 + (cleanDetach ? "" : " (the last Qeepl did not quit cleanly)"))
        DispatchQueue.main.async { [weak self] in self?.settleAdopted(repaint: true) }
        // The shell lived on, its Claude did not: it died as the last Qeepl
        // quit (09.12: Trypillia and Qeepl Helper were bare shells after a
        // quit from the Dock), and its SessionEnd hook either found no Qeepl
        // or reached this one before the window was back. The save kept
        // the agent, so bring it back once the shell is at its prompt.
        if let command = savedCommand, Self.claudeCommand(command) != nil {
            let born = Date()
            DispatchQueue.main.asyncAfter(deadline: .now() + 2) { [weak self] in
                guard let self, self.killedAgent == nil, (self.typedAt ?? .distantPast) < born,
                      self.shellOwnsForeground, Self.program(of: pid) == nil else { return }
                Log.info("window", "terminal \((self.windowID ?? "?").prefix(8)) lost its Claude while Qeepl was away: it comes back")
                self.killedAgent = (command, born)
                self.bringBackKilledAgent(deadline: Date().addingTimeInterval(20))
            }
        }
    }

    /// The pty gets this window's size; a different one makes the kernel
    /// tell the program. The program in front (Claude, vim) then draws its
    /// whole screen again: the saved history is a ring and often starts in
    /// the middle of the agent's incremental drawing, so after a restart the
    /// screen came back in pieces ("Transmuting… 4 8" and
    /// stray numbers). A size one column narrower and back again makes Claude
    /// clear and lay out everything; the same size alone it ignores.
    /// Asks the program in front (Claude) to draw its screen again, as after a restart: a theme change maps its
    /// colors only as they are written.
    func redrawProgram() {
        guard process.running, !shellOwnsForeground else { return }
        settleAdopted(repaint: true)
    }

    private func settleAdopted(repaint: Bool) {
        let d = terminal.terminalDimensions
        var size = winsize(ws_row: UInt16(clamping: max(d.rows, 4)), ws_col: UInt16(clamping: max(d.cols, 20)),
                           ws_xpixel: 0, ws_ypixel: 0)
        lastWinSize = size
        guard repaint, !shellOwnsForeground, size.ws_col > 20 else {
            process.updateWindowSize(&size)
            return
        }
        var narrower = size
        narrower.ws_col -= 1
        process.updateWindowSize(&narrower)
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.3) { [weak self] in
            guard let self, self.process.running else { return }
            var back = self.lastWinSize
            self.process.updateWindowSize(&back)
            Log.info("window", "terminal \((self.windowID ?? "?").prefix(8)) asked its program to draw again")
        }
    }

    /// Qeepl quits with the keeper holding this shell: stop reading, so the
    /// rest waits in the pty for the next Qeepl, and end the history with the
    /// screen modes (set long before the saved tail starts) and a mark that
    /// the stop was clean. False when the shell ends with Qeepl.
    func detachForRestart() -> Bool {
        guard PtyKeeper.shared.enabled, !isFrozen, process.running, windowID != nil else { return false }
        stopReading()
        let tail = Data((modeTail() + Self.detachMark).utf8)
        ring.append(tail)
        totalOutput += UInt64(tail.count)
        scrollbackDirty = true
        return true
    }

    /// The pty is read no more; the shell goes on. A read waiting for main
    /// to drain must not wait for main now: main waits for that read.
    func stopReading() {
        tap.released = true
        process.detach()
        tap.released = false
        drainTap()
    }

    /// An OSC no terminal knows: the history ends where a clean quit stopped reading.
    static let detachMark = "\u{1b}]7717;qeepl-detached\u{7}"

    /// The modes the programs here switched on (0.4.195).
    private var modes = TerminalModes()

    /// The modes a program set that a replayed tail may not contain.
    private func modeTail() -> String { modes.tail }

    // MARK: - Freeze (0.4.28)

    /// A locked terminal with no process: the screen stays exactly as it
    /// was, nothing runs. `frozenCommand` revives the work on thaw (the
    /// same resume a Qeepl restart would use).
    private(set) var isFrozen = false
    private(set) var frozenCommand: String?

    /// Restore of a locked terminal: history replayed, process not started.
    func freezeUnstarted() {
        isFrozen = true
        frozenCommand = initialCommand
    }

    /// Locked and idle: remember how to come back, then end the process.
    func unload() {
        guard !isFrozen else { return }
        var cmd = resumableCommand()
        if let c = cmd, Self.isBareClaudeContinue(c), let id = knownClaudeSession() {
            cmd = c.replacingOccurrences(of: "--continue", with: "--resume " + id)
        }
        startCwd = currentWorkingDirectory()
        frozenCommand = cmd
        isFrozen = true
        hangUp()
    }

    /// Ends the whole session like closing a terminal: SIGHUP to the
    /// foreground job and the shell. A plain SIGTERM to an interactive zsh
    /// is ignored, so before 0.4.73 "frozen" terminals kept their Claude
    /// running and saved nothing. Stragglers get SIGKILL after 5 s.
    private var hangingUp = false
    private var startAfterExit: String??

    private func hangUp() {
        hangingUp = true
        if let windowID { PtyKeeper.shared.drop(id: windowID) }
        tap.muted = true
        let fd = process.childfd
        let shell = shellPid
        let fg = fd >= 0 ? tcgetpgrp(fd) : -1
        if fg > 1 { kill(-fg, SIGHUP) }
        if let shell { kill(shell, SIGHUP) }
        terminate()
        DispatchQueue.main.asyncAfter(deadline: .now() + 5) { [weak self] in
            guard let self, self.hangingUp, self.process.running else { return }
            if fg > 1 { kill(-fg, SIGKILL) }
            if let shell { kill(shell, SIGKILL) }
            Log.info("window", "frozen terminal did not exit on SIGHUP, killed")
        }
    }

    /// Unlock using the controller's per-window verified resume. The raw
    /// frozen command may be stale; nil deliberately opens only the shell.
    func thaw(command: String?) {
        guard isFrozen else { return }
        if process.running || process.windingDown {
            if hangingUp {
                // Unlocked while the session is still shutting down: start
                // the resume once it has exited, not into the dying process.
                startAfterExit = .some(command)
                return
            }
            // Still alive (frozen by an older build that only sent SIGTERM):
            // the session never stopped, so nothing to resume. Typing the
            // resume here landed in the live Claude prompt, unsent.
            isFrozen = false
            frozenCommand = nil
            Log.info("window", "thaw: session still running, resume skipped")
            return
        }
        isFrozen = false
        hangingUp = false
        tap.muted = false
        // Read before the restore mark and the new prompt go under it.
        let lost = command == nil ? LostAgent.read(terminal.visibleRowsText(0..<max(0, terminal.terminalDimensions.rows))) : nil
        initialCommand = command
        frozenCommand = nil
        rememberResumeWhileStarting(command)
        terminal.feed(text: Self.replayReset)
        modes.reset()
        start()
        if let lost { showLost(lost) }
        // Covered from the first moment, not from the first look.
        loadingWatch?.look()
    }

    /// The agent this window had cannot come back: its waking animation
    /// plays and fails like any other, the shell is under the card.
    private func showLost(_ lost: (program: String, failure: LoadingFailure)) {
        Log.info("window", "thaw: \(enclosingCanvasWindow?.id.prefix(8) ?? "?") \(lost.program) cannot come back: \(lost.failure.title)")
        let at = Date()
        loading = LoadingMoment(step: 0, program: lost.program)
        DispatchQueue.main.asyncAfter(deadline: .now() + LostAgent.beat) { [weak self] in
            guard let self, !self.isFrozen, self.loading == LoadingMoment(step: 0, program: lost.program) else { return }
            // The person already works in the shell: no card over it.
            if (self.typedAt ?? .distantPast) > at { self.loading = nil; return }
            self.loading = LoadingMoment(step: 0, program: lost.program, failure: lost.failure)
        }
    }

    private func finishDeferredThaw() {
        guard let pending = startAfterExit else { return }
        if process.running || process.windingDown {
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.1) { [weak self] in self?.finishDeferredThaw() }
            return
        }
        startAfterExit = nil
        hangingUp = false
        thaw(command: pending)
    }

    var shellPid: pid_t? {
        let pid = process.shellPid
        return pid > 0 ? pid : nil
    }

    /// What is keeping this terminal busy, or nil when the shell just sits
    /// at its prompt. Children of the shell count (a running claude, a
    /// build, a background job); a foreground process group other than the
    /// shell's counts too (covers a bare exec). Used to decide whether an
    /// update may install and relaunch without killing anyone's work.
    /// Claude Code runs here: known from its hooks, or a fresh `claude` that
    /// has not reported yet (no hook fires before the first prompt).
    /// A Claude terminal, running or asleep: a frozen one holds the
    /// `claude --resume` it comes back with (0.4.176). The other Mac docks
    /// notes only to Claude terminals and learns this once per mirror.
    var isClaudeTerminal: Bool {
        runsClaude || frozenCommand.map { Self.claudeCommand($0) != nil } == true
    }

    /// Codex's limits from its file, read again when the file grew; they
    /// go to the window's status numbers, so the other Mac's copy has them.
    private var codexLimitsRead: (path: String, size: UInt64, status: ClaudeStatus?)?
    private var codexLimitsAt = Date.distantPast
    func codexLimits() -> ClaudeStatus? {
        guard let path = codexTranscriptPath() else { return nil }
        let size = ((try? FileManager.default.attributesOfItem(atPath: path))?[.size] as? NSNumber)?.uint64Value ?? 0
        if let read = codexLimitsRead, read.path == path, read.size == size { return read.status }
        // A working Codex grows its file all the time: the limits (they move
        // a percent at a time) are read again at most every 20 seconds. Read
        // on every look, a megabyte of the file each time, they were the
        // biggest thing on the Pro's idle main thread (30.11).
        if let read = codexLimitsRead, read.path == path, Date().timeIntervalSince(codexLimitsAt) < 20 { return read.status }
        codexLimitsAt = Date()
        let status = CodexLimits.read(path: path)
        codexLimitsRead = (path, size, status)
        if let status, let w = enclosingCanvasWindow, w.claudeStatus != status {
            w.claudeStatus = status
            RemoteBridge.shared.claudeStatusChanged(w)
        }
        return status
    }

    /// Codex in the foreground (0.4.284): a note docks to it as to Claude;
    /// Codex has the qeepl MCP and follows the note's rules through it.
    /// Reuses the process checks already made for window chrome and activity.
    /// World subscriptions read this without making another kernel query.
    private(set) var knownAgentKind: String?

    var runsCodex: Bool {
        let runs: Bool
        if let pid = shellPid, let child = Self.program(of: pid) {
            runs = Self.processName(of: child).lowercased() == "codex"
        } else { runs = false }
        if runs { knownAgentKind = "codex" }
        else if knownAgentKind == "codex" { knownAgentKind = nil }
        return runs
    }

    /// agy, Google's Antigravity CLI, in the foreground (0.4.372): a note
    /// docks to it as to Codex; it follows the note through the qeepl MCP and
    /// Qeepl's hooks in ~/.gemini/config/hooks.json.
    var runsAgy: Bool {
        guard let pid = shellPid, let child = Self.program(of: pid) else { return false }
        return Self.processName(of: child) == "agy"
    }

    /// The prompt agy's last hook saw: a new one is the start of a turn.
    var agyLastInput: String?
    /// The file agy's last hook named; when its open files say nothing.
    var agyHookTranscript: String?

    /// Codex runs here, or sleeps here and comes back with it (0.4.284: the
    /// "Codex" chip beside "Asleep"; its screen counts too).
    var isCodexTerminal: Bool {
        runsCodex || frozenCommand.map(Self.isCodexCommand) == true || simple?.lastAgent == "codex"
    }

    /// "codex", "codex resume …", "CODEX_HOME=… /opt/homebrew/bin/codex …".
    static func isCodexCommand(_ command: String) -> Bool {
        let word = command.split(separator: " ").first { !$0.contains("=") }.map(String.init) ?? ""
        return (word as NSString).lastPathComponent.lowercased() == "codex"
    }

    var runsClaude: Bool {
        let runs: Bool
        if claudeSessionID != nil { runs = true }
        else if let pid = shellPid, let child = Self.program(of: pid) {
            runs = Self.processName(of: child).lowercased() == "claude"
        } else { runs = false }
        if runs { knownAgentKind = "claude" }
        else if knownAgentKind == "claude" { knownAgentKind = nil }
        return runs
    }

    /// Words typed into Claude's box and not sent, or a screen without a box
    /// to read (a menu, a scrolled terminal): a restart would lose them.
    var hasDraft: Bool {
        guard runsClaude, let input = (terminal as? PaneTerminalView)?.inputSelection else { return false }
        return !input.boxIsEmpty
    }

    func busyReason() -> String? {
        guard let pid = shellPid else { return nil }
        if let child = Self.program(of: pid) { return Self.processName(of: child) }
        let fd = process.childfd
        if fd >= 0 {
            let fg = tcgetpgrp(fd)
            if fg > 0, fg != getpgid(pid) { return "foreground pgid \(fg)" }
        }
        return nil
    }

    /// The command that would bring this terminal's work back after a
    /// restart, or nil when nothing resumable is running. Only agent CLIs
    /// whose sessions live on disk (and a bare ssh) qualify: reviving an
    /// arbitrary command would re-run it, which is not safe.
    /// The agent this terminal ran at the last save, and when.
    private(set) var lastAgentCommand: (command: String, at: Date)?
    private var saidShellLost: Date?
    /// Set when the Mac logs out, restarts or shuts down.
    static var powerOffAt: Date?

    /// What brings this terminal back after a restart. On a restart of the
    /// Mac its agents are gone before Qeepl's last save (30.11: Codex and two
    /// Claudes came back as bare shells); then the agent it ran a moment
    /// ago is the answer. An agent the person ended stays ended: a save
    /// that finds none forgets it.
    func resumableCommand() -> String? {
        if let live = liveResumableCommand() {
            if let pid = shellPid, let child = Self.program(of: pid),
               ["claude", "codex"].contains(Self.processName(of: child)) {
                lastAgentCommand = (live, Date())
            }
            return live
        }
        if Self.powerOffAt != nil, let last = lastAgentCommand, Date().timeIntervalSince(last.at) < 15 * 60 {
            Log.info("session", "terminal \((windowID ?? "?").prefix(8)) keeps its agent through the Mac's restart: \(last.command.prefix(80))")
            return last.command
        }
        // The shell itself is gone: the agent did not end at the person's
        // hand (that leaves the shell at its prompt), its terminal was taken
        // from under it (08.12: a stray copy of Qeepl took the shells and
        // they died with it; every agent came back as a bare shell).
        if let last = lastAgentCommand, !shellAlive {
            // Once: a sleeping terminal has no shell either, and every save said it again.
            if !isFrozen, saidShellLost != last.at {
                saidShellLost = last.at
                Log.info("session", "terminal \((windowID ?? "?").prefix(8)) lost its shell; its agent comes back: \(last.command.prefix(80))")
            }
            return last.command
        }
        // The shell is at its prompt with no Claude: one the person ended was
        // forgotten by its SessionEnd hook; one that did not come up or went
        // away by itself is kept (11.12: a save once found a window's Claude
        // gone, and the window woke as a bare shell ever after).
        if let last = lastAgentCommand, Self.keepsClaudeAtPrompt(last.command) { return last.command }
        lastAgentCommand = nil
        return nil
    }

    /// A Claude command worth keeping while its shell sits at the prompt: its
    /// conversation is on disk, and its settings folder runs Qeepl's hooks,
    /// which would have said so had the person ended it.
    static func keepsClaudeAtPrompt(_ command: String, home: String = NSHomeDirectory()) -> Bool {
        guard claudeCommand(command) != nil, let transcript = resumedTranscript(command, home: home) else { return false }
        let projects = ((transcript as NSString).deletingLastPathComponent as NSString).deletingLastPathComponent
        let settings = ((projects as NSString).deletingLastPathComponent as NSString).appendingPathComponent("settings.json")
        return ClaudeHooks.hasHooks(URL(fileURLWithPath: settings))
    }

    /// A Claude that was killed, not quit, and what brings it back.
    private var killedAgent: (command: String, at: Date)?

    /// Claude's SessionEnd hook (0.4.399). The person quitting gives
    /// "prompt_input_exit" (/exit, Ctrl+C twice) or "clear"/"logout"; a killed
    /// process gives "other" (quitting a leftover app in the Dock ends its
    /// agents with SIGTERM, and they stayed bare shells until the person typed
    /// every resume by hand). A killed Claude comes back by itself once its
    /// shell is at the prompt again, unless the person types first.
    func agentEnded(reason: String?) {
        // The person ended it (/exit, Ctrl+C twice): a quit right after
        // must not bring it back.
        if reason != "other" { lastAgentCommand = nil }
        guard reason == "other", !isFrozen, !hangingUp, Self.powerOffAt == nil, process.running,
              let pid = shellPid, let child = Self.program(of: pid), Self.processName(of: child) == "claude",
              let command = liveResumableCommand(), Self.claudeCommand(command) != nil else { return }
        let label = (windowID ?? "?").prefix(8)
        var refusal: LoadingFailure?
        guard Self.mayBringBack(command: command, locked: enclosingCanvasWindow?.isLocked == true,
                                times: &broughtBack, label: String(label), refusal: &refusal) else {
            // Nothing in the window can bring it back: the card says why (0.4.500).
            if let refusal {
                loadingWatch?.cancel()
                loading = LoadingMoment(step: 2, program: "Claude", failure: refusal)
            }
            return
        }
        killedAgent = (command, Date())
        Log.info("window", "terminal \(label) lost its Claude to a signal: it comes back")
        bringBackKilledAgent(deadline: Date().addingTimeInterval(20))
    }

    /// When this terminal brought its Claude back lately.
    private var broughtBack: [Date] = []
    static let bringBackLimit = 3
    static let bringBackWindow: TimeInterval = 10 * 60

    /// Whether a Claude that ended with "other" comes back (23.12: Mixo's
    /// conversation file was gone, `claude --resume` said "No conversation
    /// found" and ended with "other"; Qeepl typed the resume again every
    /// 1.3 s, 400 times, through the person's lock). Not into a locked
    /// window, not to a conversation whose file is gone, and at most three
    /// times in ten minutes.
    /// `refusal` gets what the window's card says when it is not the lock (the person's own choice).
    static func mayBringBack(command: String, locked: Bool, times: inout [Date], label: String,
                             now: Date = Date(), home: String = NSHomeDirectory()) -> Bool {
        var refusal: LoadingFailure?
        return mayBringBack(command: command, locked: locked, times: &times, label: label, now: now, home: home, refusal: &refusal)
    }

    static func mayBringBack(command: String, locked: Bool, times: inout [Date], label: String,
                             now: Date = Date(), home: String = NSHomeDirectory(), refusal: inout LoadingFailure?) -> Bool {
        if locked {
            Log.info("window", "terminal \(label) lost its Claude, locked: it stays at the shell")
            return false
        }
        if let id = resumedID(command), resumedTranscript(command, home: home) == nil {
            Log.warn("window", "terminal \(label) lost its Claude, its conversation \(id.prefix(8)) is gone: it stays at the shell")
            refusal = .conversationGone("Claude")
            return false
        }
        times = times.filter { now.timeIntervalSince($0) < bringBackWindow }
        guard times.count < bringBackLimit else {
            Log.warn("window", "terminal \(label) lost its Claude \(bringBackLimit + 1) times in \(Int(bringBackWindow / 60)) min: it stays at the shell")
            refusal = .stoppedTooOften("Claude", times: bringBackLimit + 1, minutes: Int(bringBackWindow / 60))
            return false
        }
        times.append(now)
        return true
    }

    /// The conversation id of `claude --resume <id>`.
    static func resumedID(_ command: String) -> String? {
        guard let c = claudeCommand(command) else { return nil }
        let words = c.rest.split(separator: " ").map(String.init)
        guard let i = words.firstIndex(of: "--resume"), i + 1 < words.count, UUID(uuidString: words[i + 1]) != nil else { return nil }
        return words[i + 1]
    }

    private func bringBackKilledAgent(deadline: Date) {
        guard let killed = killedAgent else { return }
        let gone = isFrozen || hangingUp || !process.running || !shellAlive
            || (typedAt ?? .distantPast) > killed.at || Date() > deadline
        if gone {
            killedAgent = nil
            if Date() > deadline { Log.warn("window", "terminal \((windowID ?? "?").prefix(8)): its killed Claude did not leave in time, not resumed") }
            return
        }
        // Claude still shutting down, or the shell not back at its prompt yet.
        if let pid = shellPid, Self.program(of: pid) != nil || !shellOwnsForeground {
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.5) { [weak self] in
                self?.bringBackKilledAgent(deadline: deadline)
            }
            return
        }
        killedAgent = nil
        Log.info("window", "terminal \((windowID ?? "?").prefix(8)) resumes its killed Claude: \(killed.command.prefix(80))")
        rememberResumeWhileStarting(killed.command)
        sendWhenConversationFree(killed.command, deadline: Date().addingTimeInterval(15))
    }

    /// Whether this terminal's shell process still exists.
    private var shellAlive: Bool {
        guard let pid = shellPid, pid > 0 else { return false }
        return kill(pid, 0) == 0 || errno == EPERM
    }

    private func liveResumableCommand() -> String? {
        // A snapshot/profile switch can run before the restored shell has
        // spawned its agent. Keep that known resume briefly, then let the
        // live process become authoritative (including a failed launch).
        let pending = pendingRestoreCommand.flatMap { Date().timeIntervalSince($0.at) < 15 ? $0.command : nil }
        guard let pid = shellPid, let child = Self.program(of: pid) else { return pending ?? droppedSSH() }
        let name = Self.processName(of: child)
        if ["claude", "codex", "ssh"].contains(name) { pendingRestoreCommand = nil }
        if name != "ssh", let m = managedSSH {
            // The shell runs something else now, the person's or its prompt's.
            if personTyped(around: m) { managedSSH = nil } else if !["claude", "codex"].contains(name) { return droppedSSH() ?? pending }
        }
        switch name {
        case "claude":
            let launch = Self.processLaunchInfo(pid: child.pid)
            var cmd = "claude"
            if launch?.argv.contains("--dangerously-skip-permissions") == true {
                cmd += " --dangerously-skip-permissions"
            }
            // Pin known conversations before the transcript-mtime fallback.
            // A profile has its own transcripts AND credentials; dropping it
            // can resume an unrelated conversation in the default account.
            if let id = knownClaudeSession() { cmd += " --resume " + id }
            else { cmd += " --continue" }
            if let profile = launch?.claudeConfigDirectory, !profile.isEmpty {
                cmd = "CLAUDE_CONFIG_DIR=" + Self.shellQuote(profile) + " " + cmd
                ClaudeHooks.notice(configDirectory: profile)
            }
            return cmd
        case "codex":
            return Self.codexResumeCommand(argv: Self.processArgv(pid: child.pid) ?? [])
        case "ssh":
            // Reconnecting is safe and idempotent; keep the argv as typed.
            guard let argv = Self.processArgv(pid: child.pid), !argv.isEmpty else { return nil }
            let managed = SSHSession.canManage(argv) && argv.contains { $0.hasPrefix(SSHSession.marker) }
            if let agent = remoteAgentSession, remoteAgentPID == child.pid, SSHSession.canManage(argv),
               var connection = SSHSession.connectionArguments(argv), let windowID {
                // A legacy plain SSH terminal can report its exact remote
                // Claude conversation. The first reconnect migrates it into
                // a persistent terminal; subsequent reconnects just attach.
                let remote = argv.dropFirst(connection.count).joined(separator: " ")
                let markerID = remote.components(separatedBy: "\n").first
                    .flatMap { $0.hasPrefix(SSHSession.marker + "qeepl-")
                        ? String($0.dropFirst((SSHSession.marker + "qeepl-").count)) : nil }
                let launch = SSHSession.remoteCommand(id: markerID ?? windowID, directory: agent.cwd, start: agent.command)
                if !connection.contains("-t") && !connection.contains("-tt") { connection.insert("-t", at: 1) }
                let command = (connection + [launch]).map(Self.shellQuote).joined(separator: " ")
                sshSeenAlive(command)
                return command
            }
            let command = argv.map(Self.shellQuote).joined(separator: " ")
            if managed { sshSeenAlive(command) } else { managedSSH = nil }
            return command
        default:
            return pending
        }
    }

    /// The persistent ssh that is gone from this shell, when the network,
    /// not the person, ended it.
    private func droppedSSH() -> String? {
        guard let m = managedSSH else { return nil }
        let since = totalOutput >= m.mark ? Int(totalOutput - m.mark) : 0
        let typed = personTyped(around: m)
        // Lots of output since: the person has been working in this shell.
        guard since < 65_536 || !typed else { managedSSH = nil; return nil }
        // A little before the mark too: tmux's `[exited]` can land just
        // before the last time ssh was seen alive.
        let before = m.mark > m.floor ? Int(min(2048, m.mark - m.floor)) : 0
        if Self.sshEndedByPerson(ring.suffix(since + before), typed: typed) { managedSSH = nil; return nil }
        return m.command
    }

    /// The host an interactive ssh in this terminal is connected to, so the
    /// window is marked remote like a mirror (0.4.58). Remote jobs such as
    /// `ssh host deploy.sh` do not count.
    /// Claude on the server of a persistent ssh: its conversation file is
    /// there, so a quiet second ssh copies it here (`RemoteTalk`) and the simple
    /// view reads the copy (10.12, Kostya: ssh terminals had no simple view).
    /// JobWatch calls this every 2 s. Only where Claude is known to run: its
    /// server hooks spoke, the ssh resumes it, or it reports its state.
    func followRemoteTalk() {
        guard !isFrozen, process.running, let pid = shellPid, let child = Self.program(of: pid),
              Self.processName(of: child) == "ssh", let argv = Self.processArgv(pid: child.pid),
              SSHSession.canManage(argv), let connection = SSHSession.connectionArguments(argv) else {
            serverClaude = false
            return stopRemoteTalk()
        }
        let remote = argv.dropFirst(connection.count).joined(separator: " ")
        let agent = remoteAgentPID == child.pid ? remoteAgentSession : nil
        let resumed = Self.remoteResumedSession(remote)
        let tmux = remote.components(separatedBy: "\n").first
            .flatMap { $0.hasPrefix(SSHSession.marker) ? String($0.dropFirst(SSHSession.marker.count)) : nil }
        // After Qeepl restarts, the server's hooks and Claude's program status
        // say nothing until Claude's next turn: its box on the screen says it
        // is there. Once following, the server tells itself whether a Claude
        // is under the tmux pane, so the follower is kept.
        let there = agent != nil || programStatusApp?.contains("claude") == true
            || ClaudeScreen.bottomEnd(terminal.visibleRowsText(0..<terminal.terminalDimensions.rows)) != nil
        // A note docks to it only in a session of Qeepl's: requests and
        // answers go by the session's name.
        serverClaude = tmux != nil && (there || remoteTalk?.copy != nil)
        let controller = enclosingCanvasWindow?.controller
        // The simple view reads the copy; a docked window needs the follower
        // also with the simple view off.
        let docked = windowID.map { controller?.partners(of: $0).isEmpty == false || controller?.linkedNotes(of: $0).isEmpty == false } ?? false
        guard showsSimple || docked, there || resumed != nil || remoteTalk != nil else { return stopRemoteTalk() }
        // The agent there may write to the terminal docked to this one, and
        // work in a docked note, through files the follower picks up.
        let noteContext = tmux.flatMap { session in windowID.flatMap { controller?.serverNoteContext(for: $0, session: session) } }
        let link = tmux.flatMap { session in
            windowID.flatMap { controller?.serverLinkContext(for: $0, outbox: "~/.qeepl/outbox/" + session) }
        }
        let target = RemoteTalk.Target(connection: connection, tmuxSession: tmux,
                                       sessionID: agent?.id ?? resumed, configDirectory: agent?.profile)
        if remoteTalk == nil {
            let talk = RemoteTalk(label: String(windowID?.prefix(8) ?? "?"))
            talk.onCopy = { [weak self] path in self?.remoteCopyChanged(path) }
            talk.onMessage = { [weak self] text in
                guard let self, let id = self.windowID, let controller = self.enclosingCanvasWindow?.controller else { return }
                let message = CanvasViewController.serverMessage(text)
                let reply = controller.partnerSay(from: id, text: message.text, to: message.to)
                if reply["ok"] as? Bool != true { Log.warn("link", "message from the server not delivered: \(reply["error"] ?? "?")") }
            }
            talk.onRequest = { [weak self, weak talk] request in
                guard let self, let talk, let id = self.windowID, let controller = self.enclosingCanvasWindow?.controller else { return }
                let reply = controller.serverNoteReply(request.body, from: id)
                let data = (try? JSONSerialization.data(withJSONObject: reply, options: [.sortedKeys, .withoutEscapingSlashes])) ?? Data()
                talk.reply(to: request, String(decoding: data, as: UTF8.self))
            }
            remoteTalk = talk
        }
        let told = [link, noteContext].compactMap { $0 }
        remoteTalk?.link = told.isEmpty ? nil : told.joined(separator: "\n\n")
        remoteTalk?.follow(target)
        passServerNoteNews(context: noteContext)
    }

    /// A Claude runs on the server this terminal's ssh is connected to.
    /// The connection of the ssh in front, if ssh is in front.
    func frontSSHConnection() -> [String]? {
        guard process.running, let pid = shellPid, let child = Self.program(of: pid),
              Self.processName(of: child) == "ssh", let argv = Self.processArgv(pid: child.pid) else { return nil }
        return SSHSession.connectionArguments(argv)
    }

    /// ⌘V or Ctrl+V of a picture or files while ssh is in front: they go to
    /// the server, their paths there are pasted (`ServerPaste`).
    func pasteToServer() -> Bool {
        guard let connection = frontSSHConnection() else { return false }
        let items = ServerPaste.items(from: NSPasteboard.general)
        guard !items.isEmpty else { return false }
        let host = sshHost() ?? "server"
        Toast.shared.show(items.count == 1 ? L("Sending to %@…", host) : L("Sending %d files to %@…", items.count, host),
                          kind: .progress, duration: 2)
        Log.info("ssh", "\(String(windowID?.prefix(8) ?? "?")) pasting \(items.count) file(s) to \(host)")
        ServerPaste.upload(items, connection: connection) { [weak self] paths, error in
            MainActor.assumeIsolated {
                if !paths.isEmpty { self?.terminal.pasteText(paths.joined(separator: " ")) }
                if let error {
                    Log.warn("ssh", "paste to \(host) failed: \(error)")
                    Toast.shared.show(L("Could not send to %@: %@", host, error), kind: .error, duration: 5)
                }
            }
        }
        return true
    }

    func stopRemoteTalk() {
        remoteTalk?.stop()
        remoteTalk = nil
    }

    private var remoteCopy: String?

    private func remoteCopyChanged(_ path: String?) {
        // Local hooks name a local file; the copy never takes its place.
        if path != nil, claudeTranscript != nil, claudeTranscript != remoteCopy { return }
        if claudeTranscript == remoteCopy { claudeTranscript = path }
        remoteCopy = path
        simple?.outputArrived()
    }

    /// `claude --resume <id>` in the command a persistent ssh runs on the server.
    static func remoteResumedSession(_ remote: String) -> String? {
        guard let r = remote.range(of: "claude --resume ([0-9A-Fa-f-]{36})", options: .regularExpression) else { return nil }
        let id = String(remote[r].dropFirst("claude --resume ".count))
        return UUID(uuidString: id) != nil ? id : nil
    }

    /// The ssh command line up to its host while this terminal runs ssh:
    /// `RemoteFiles` copies the files the server's Claude names with it.
    func sshConnection() -> [String]? {
        guard let pid = shellPid, let child = Self.program(of: pid),
              Self.processName(of: child) == "ssh",
              let argv = Self.processArgv(pid: child.pid) else { return nil }
        return SSHSession.connectionArguments(argv)
    }

    func sshHost() -> String? {
        guard let pid = shellPid, let child = Self.program(of: pid),
              Self.processName(of: child) == "ssh",
              let argv = Self.processArgv(pid: child.pid), SSHSession.canManage(argv),
              let host = SSHSession.connectionArguments(argv)?.last else { return nil }
        return host.split(separator: "@").last.map(String.init)
    }

    static func codexResumeCommand(argv: [String]) -> String? {
        // npm launches `node /.../bin/codex.js resume <id>`. processName
        // recognizes that wrapper, so parse its script argv too: treating
        // the script path as a prompt discarded every explicit session id.
        var argv = argv
        guard let executable = argv.first else { return nil }
        if interpreters.contains((executable as NSString).lastPathComponent) {
            guard let script = argv.dropFirst().firstIndex(where: { !$0.hasPrefix("-") }),
                  ((argv[script] as NSString).lastPathComponent as NSString).deletingPathExtension == "codex" else { return nil }
            argv = Array(argv[script...])
        }
        guard let command = argv.first,
              ((command as NSString).lastPathComponent as NSString).deletingPathExtension == "codex" else { return nil }
        // Only restore an interactive conversation. Copying argv verbatim
        // would resend its optional initial prompt/attachments, or even rerun
        // `codex exec resume`. Preserve known settings, never executable work.
        let valued: Set<String> = ["-c", "--config", "--enable", "--disable", "--remote",
            "--remote-auth-token-env", "-m", "--model", "--local-provider", "-p", "--profile",
            "-s", "--sandbox", "-C", "--cd", "--add-dir", "-a", "--ask-for-approval"]
        let flags: Set<String> = ["--strict-config", "--oss", "--approve-for-me", "--yolo",
            "--dangerously-bypass-approvals-and-sandbox", "--dangerously-bypass-hook-trust",
            "--search", "--no-alt-screen", "--no-daemon", "--full-auto"]
        let commands: Set<String> = ["agents", "exec", "e", "review", "login", "logout", "mcp",
            "plugin", "app-server", "remote-control", "app", "completion", "update", "doctor",
            "sandbox", "debug", "apply", "a", "queue", "archive", "delete", "migrate-rollouts",
            "migrate-nfs-db", "unarchive", "fork", "cloud", "exec-server", "features", "help"]
        var options: [String] = []
        var interactiveResume = false
        var positionalOnly = false
        var id: String?
        var i = 1
        while i < argv.count {
            let arg = argv[i]
            if !positionalOnly, arg == "--" { positionalOnly = true; i += 1; continue }
            if !positionalOnly, arg.hasPrefix("-") {
                let key = String(arg.split(separator: "=", maxSplits: 1)[0])
                let inlineValue = arg.contains("=")
                if key == "-i" || key == "--image" {
                    i += inlineValue ? 1 : 2 // Initial attachments must not be resent.
                    continue
                }
                if valued.contains(key) {
                    options.append(arg)
                    if !inlineValue {
                        guard i + 1 < argv.count else { return nil }
                        i += 1; options.append(argv[i])
                    }
                } else if flags.contains(arg) { options.append(arg) }
                else if ["--last", "--all", "--include-non-interactive", "--worktree"].contains(arg) {
                    // Picker options and creating a new worktree are not restore settings.
                } else { return nil } // Unknown option arity: don't guess its positional arguments.
            } else if !interactiveResume {
                if arg == "resume" { interactiveResume = true }
                else { return commands.contains(arg) ? nil : "codex resume --last" }
            } else if id == nil {
                guard UUID(uuidString: arg) != nil else { return "codex resume --last" }
                id = arg
            } else { break } // Optional initial prompt, not something to replay.
            i += 1
        }
        guard let id else { return "codex resume --last" }
        return (["codex", "resume"] + options + [id]).map(shellQuote).joined(separator: " ")
    }

    /// Live cwd of the shell's child (the agent CLI itself), for locating its
    /// transcript directory.
    /// The conversation this terminal's claude runs, when it is known for
    /// sure: reported by a hook, else the `--resume <id>` it was started with.
    func knownClaudeSession() -> String? {
        guard let pid = shellPid, let child = Self.program(of: pid) else { return nil }
        // Hooks from a process that already exited must not override a new
        // --resume command typed into the same terminal.
        if let claudeSessionID, claudeSessionPID == child.pid { return claudeSessionID }
        // Without hooks (a config dir Qeepl has not hooked yet, 0.4.143)
        // Claude itself names its conversation in <config>/sessions/<pid>.json.
        if Self.processName(of: child) == "claude",
           let id = Self.claudeSessionFromFile(pid: child.pid,
                                               configDirectory: Self.processLaunchInfo(pid: child.pid)?.claudeConfigDirectory) {
            return id
        }
        guard let argv = Self.processArgv(pid: child.pid),
              let i = argv.firstIndex(of: "--resume"), i + 1 < argv.count,
              UUID(uuidString: argv[i + 1]) != nil else { return nil }
        return argv[i + 1]
    }

    private var foundTranscript: (session: String?, path: String?, at: Date)?

    /// Claude's file of this terminal: from its hooks, else found by the
    /// conversation it runs (0.4.245: after a restart the hooks are quiet
    /// until Claude's next step, and the simple view waited for it).
    func claudeTranscriptPath() -> String? {
        if let claudeTranscript { return claudeTranscript }
        // Asleep since Qeepl started, no Claude has run here: its file is in
        // the command that wakes it. Found only in the quarter of a second
        // before the start watch let go of a frozen terminal, the windows
        // that were looked at later kept the raw terminal (14.12).
        if isFrozen {
            if let f = foundTranscript, Date().timeIntervalSince(f.at) < 5 { return f.path }
            let path = (frozenCommand ?? initialCommand).flatMap { Self.resumedTranscript($0) }
            foundTranscript = (nil, path, Date())
            if let path { claudeTranscript = path }
            return path
        }
        // Started again (a thaw, a restore): the file is known from the
        // command before Claude runs, and the simple view stays over the
        // shell's start and the old conversation Claude prints (10.12).
        if agentChildPid == nil, programStart?.phase == .starting,
           let command = pendingRestoreCommand?.command ?? initialCommand,
           let path = Self.resumedTranscript(command) {
            claudeTranscript = path
            return path
        }
        if let f = foundTranscript, f.path != nil || Date().timeIntervalSince(f.at) < 5 { return f.path }
        guard let pid = agentChildPid, let id = knownClaudeSession() else {
            foundTranscript = (nil, nil, Date())
            return nil
        }
        let config = Self.processLaunchInfo(pid: pid)?.claudeConfigDirectory.flatMap { $0.isEmpty ? nil : $0 }
            ?? (NSHomeDirectory() + "/.claude")
        let projects = config + "/projects"
        let dirs = (try? FileManager.default.contentsOfDirectory(atPath: projects)) ?? []
        let path = dirs.lazy.map { "\(projects)/\($0)/\(id).jsonl" }.first { FileManager.default.fileExists(atPath: $0) }
        foundTranscript = (id, path, Date())
        if let path { claudeTranscript = path }
        return path
    }

    /// The file `claude --resume <id>` opens, from the command alone.
    static func resumedTranscript(_ command: String, home: String = NSHomeDirectory()) -> String? {
        guard let c = claudeCommand(command) else { return nil }
        let words = c.rest.split(separator: " ").map(String.init)
        guard let i = words.firstIndex(of: "--resume"), i + 1 < words.count,
              UUID(uuidString: words[i + 1]) != nil else { return nil }
        let config = c.configDirectory.map { ($0 as NSString).expandingTildeInPath } ?? home + "/.claude"
        let projects = config + "/projects"
        let dirs = (try? FileManager.default.contentsOfDirectory(atPath: projects)) ?? []
        return dirs.lazy.map { "\(projects)/\($0)/\(words[i + 1]).jsonl" }.first { FileManager.default.fileExists(atPath: $0) }
    }

    /// The conversation file of the agent here: Codex's while Codex runs,
    /// else Claude's.
    func conversationPath() -> String? {
        codexTranscriptPath() ?? agyTranscriptPath() ?? claudeTranscriptPath()
    }

    /// The file of the agy running here (0.4.372): the conversation whose
    /// database it holds open, looked for again every few seconds (agy opens
    /// one with the first prompt, another after /resume or /clear).
    private var agyFound: (path: String?, at: Date) = (nil, .distantPast)

    func agyTranscriptPath() -> String? {
        if Date().timeIntervalSince(agyFound.at) < 3 { return agyFound.path }
        guard let pid = shellPid, let child = Self.program(of: pid), Self.processName(of: child) == "agy" else {
            agyFound = (nil, Date())
            return nil
        }
        let path = AgySessions.transcriptPath(pid: child.pid) ?? agyHookTranscript
        if path != agyFound.path { Log.info("simple", "\(enclosingCanvasWindow?.id.prefix(8) ?? "?") agy file: \(path.map { (($0 as NSString).deletingLastPathComponent as NSString).pathComponents.dropLast(2).last ?? "" } ?? "none")") }
        agyFound = (path, Date())
        return path
    }

    /// The file of the Codex running here (0.4.280), looked for again every
    /// few seconds: Codex writes it only from the first prompt on.
    private var codexFound: (path: String?, at: Date) = (nil, .distantPast)
    /// The conversation file and its change number when last read on.
    var followed: (path: String, revision: Int?)?

    func codexTranscriptPath() -> String? {
        if Date().timeIntervalSince(codexFound.at) < (codexFound.path == nil ? 3 : 5) { return codexFound.path }
        guard let pid = shellPid, let child = Self.program(of: pid), Self.processName(of: child) == "codex" else {
            codexFound = (nil, Date())
            return nil
        }
        let path = CodexSessions.pick(open: CodexSessions.openRollouts(), folder: Self.processCwd(pid: child.pid),
                                      current: codexFound.path) { [weak self] in self?.textForCodex() ?? "" }
        if path != codexFound.path { Log.info("simple", "\(enclosingCanvasWindow?.id.prefix(8) ?? "?") Codex file: \(path.map { ($0 as NSString).lastPathComponent } ?? "none")") }
        codexFound = (path, Date())
        return path
    }

    /// A conversation file of some size that gave no message at all: the
    /// agent changed its file. One error per file, with Codex's version.
    private var reportedUnread: String?
    private func noteUnreadFile(_ path: String) {
        guard reportedUnread != path, transcript.messages.isEmpty,
              let size = (try? FileManager.default.attributesOfItem(atPath: path))?[.size] as? NSNumber,
              size.intValue > 64_000 else { return }
        reportedUnread = path
        let agent = CodexSessions.isRollout(path) ? "Codex \(CodexSessions.version(ofRollout: path) ?? "?")"
            : AgySessions.isTranscript(path) ? "agy" : "Claude"
        Log.error("simple", "\(enclosingCanvasWindow?.id.prefix(8) ?? "?") \(agent): no message read from \(size.intValue / 1000) KB of its file")
    }

    /// What this terminal shows: Codex draws on the alternate screen (its
    /// prompts and the conversation's name are there), the history under it
    /// keeps what came before.
    private func textForCodex() -> String {
        let screen = terminal.getBufferAsData(kind: .active)
        let history = terminal.getBufferAsData(kind: .normal)
        return String(decoding: history.suffix(200_000) + screen, as: UTF8.self)
    }

    /// Pid of the claude the person started here (the shell's direct child).
    var agentChildPid: pid_t? {
        guard let pid = shellPid, let child = Self.program(of: pid),
              Self.processName(of: child) == "claude" else { return nil }
        return child.pid
    }

    func resumableChildCwd() -> String? {
        guard let pid = shellPid, let child = Self.program(of: pid) else { return nil }
        return Self.processCwd(pid: child.pid)
    }

    /// The shell's child, via libproc: the kernel filters by parent instead
    /// of copying the whole process table out (KERN_PROC_ALL, ~0.5 MB per
    /// call, several calls per terminal per save: the only real CPU cost of
    /// an idle canvas). With several children the oldest wins: the job the
    /// shell started at the prompt, not something it spawned later.
    /// The program running in a terminal: the shell's child, or the one below
    /// it while that child is only a shell running it. A command from the other
    /// Mac (`remote-run`) runs in a subshell, `(. file)`, so its Claude is the
    /// shell's grandchild; seen as "zsh", it lost its resume command when the
    /// window froze and came back as an empty shell (0.4.350).
    static func program(of shell: pid_t) -> (pid: pid_t, comm: String)? {
        guard var child = firstChild(of: shell) else { return nil }
        for _ in 0..<3 {
            // A shell binary started under another name ("exec -a claude") is that program.
            guard shells.contains(child.comm), shells.contains(shellName(processName(of: child))),
                  let next = firstChild(of: child.pid) else { break }
            child = next
        }
        return child
    }

    /// "-zsh" (a login shell) is zsh.
    private static func shellName(_ name: String) -> String {
        name.hasPrefix("-") ? String(name.dropFirst()) : name
    }

    static let shells: Set<String> = ["zsh", "bash", "sh", "dash", "fish", "ksh"]

    static func firstChild(of parent: pid_t) -> (pid: pid_t, comm: String)? {
        var pids = [pid_t](repeating: 0, count: 64)
        let n = pids.withUnsafeMutableBytes { raw in
            proc_listchildpids(parent, raw.baseAddress, Int32(raw.count))
        }
        guard n > 0 else { return nil }
        guard let pid = pids.prefix(Int(n)).filter({ $0 > 0 }).min() else { return nil }
        var name = [CChar](repeating: 0, count: 2 * Int(MAXCOMLEN) + 1)
        guard proc_name(pid, &name, UInt32(name.count)) > 0 else { return (pid, "") }
        return (pid, String(cString: name))
    }

    /// Work an agent runs out of sight (0.4.25): claude and codex start every
    /// command through a shell of their own (`zsh -c ...`), foreground or
    /// background; MCP servers and other helpers are not shells. Returns a
    /// name per such command ("codex" for `node .../codex exec`), oldest first.
    func agentJobs() -> [String] {
        shellPid.map(Self.agentJobs(shell:)) ?? []
    }

    static func agentJobs(shell pid: pid_t) -> [String] {
        guard let agent = Self.program(of: pid),
              ["claude", "codex"].contains(Self.processName(of: agent)) else { return [] }
        return Self.childPids(of: agent.pid).compactMap { p -> String? in
            guard ["zsh", "bash", "sh"].contains(Self.comm(of: p)) else { return nil }
            let kids = Self.childPids(of: p)
            guard let job = kids.first, !Self.onlyWaits(kids) else { return nil }
            return Self.jobName(pid: Self.underShells(job))
        }
    }

    /// The command a job's shells run: `( … )` and `sh -c` around it made
    /// the chip say "zsh running" (10.12).
    static func underShells(_ pid: pid_t) -> pid_t {
        var job = pid
        for _ in 0..<4 {
            guard ["zsh", "bash", "sh"].contains(comm(of: job)), let next = childPids(of: job).first else { break }
            job = next
        }
        return job
    }

    /// The processes under these, through the shells Claude Code wraps a
    /// command in: what actually runs.
    static func leaves(_ pids: [pid_t]) -> [pid_t] {
        var out: [pid_t] = []
        for pid in pids {
            if ["zsh", "bash", "sh"].contains(comm(of: pid)) {
                let kids = childPids(of: pid)
                out += kids.isEmpty ? [pid] : leaves(kids)
            } else {
                out.append(pid)
            }
        }
        return out
    }

    /// The processes of a background shell only wait for the person
    /// (`AgentWork.isWait`) or are Claude Code's git monitor
    /// (`AgentWork.isGitMonitor`): no job, the window may sleep.
    static func onlyWaits(_ pids: [pid_t]) -> Bool {
        let argvs = pids.map { Self.processArgv(pid: $0) ?? [Self.comm(of: $0)] }
        return AgentWork.isWait(argvs) || AgentWork.isGitMonitor(argvs)
    }

    private let subagentWatch = SubagentWatch()
    /// The agents its Claude runs (`SubagentLog`), as JobWatch last saw them.
    private(set) var subagents: [SubagentLog.Agent] = []

    /// Claude's own agents at work, read from its conversation file. Claude
    /// takes them with it when it ends: ones from before this Claude started
    /// (a resumed conversation) are gone.
    func runningSubagents() -> [SubagentLog.Agent] {
        if let pid = agentChildPid, let path = claudeTranscriptPath() {
            let started = Self.startTime(of: pid).map { Date(timeIntervalSince1970: $0 - 5) }
            subagents = subagentWatch.running(path: path, started: started)
            return subagents
        }
        // Claude on a server: the copy of its conversation and the meta
        // files its follower sends (`RemoteTalk`).
        if let talk = remoteTalk, let copy = talk.copy {
            subagents = subagentWatch.running(path: copy, started: talk.claudeStarted, metas: talk.agents)
            return subagents
        }
        _ = subagentWatch.running(path: nil)
        subagents = []
        return []
    }

    /// The same commands with their whole command line and start, for the
    /// column under the jobs chip (0.4.193).
    func agentJobDetails() -> [(name: String, job: RunningJob)] {
        shellPid.map(Self.agentJobDetails(shell:)) ?? []
    }

    static func agentJobDetails(shell pid: pid_t) -> [(name: String, job: RunningJob)] {
        guard let agent = Self.program(of: pid),
              ["claude", "codex"].contains(Self.processName(of: agent)) else { return [] }
        return Self.childPids(of: agent.pid).compactMap { p -> (name: String, job: RunningJob)? in
            guard ["zsh", "bash", "sh"].contains(Self.comm(of: p)) else { return nil }
            let kids = Self.childPids(of: p)
            guard let first = kids.first, !Self.onlyWaits(kids),
                  !AgentWork.namedByQeepl(Self.leaves(kids).map { Self.processArgv(pid: $0) ?? [Self.comm(of: $0)] }) else { return nil }
            let job = Self.underShells(first)
            let argv = Self.processArgv(pid: job) ?? [Self.comm(of: job)]
            let asked = Self.processArgv(pid: p).flatMap { RunningJob.asked(wrapper: $0) }
            let since = Self.startTime(of: first).map { Date(timeIntervalSince1970: $0) }
            return (Self.jobName(pid: job), RunningJob(command: asked ?? RunningJob.command(argv: argv), since: since))
        }
    }

    /// The agent's background commands that are work, not a wait for the
    /// person or something that runs for good (`AgentWork`, 0.4.173): what
    /// an update restart must not cut.
    func agentWork() -> [String] {
        guard !isFrozen else { return [] }
        return shellPid.map(Self.agentWork(shell:)) ?? []
    }

    static func agentWork(shell pid: pid_t) -> [String] {
        guard let agent = Self.program(of: pid),
              ["claude", "codex"].contains(Self.processName(of: agent)) else { return [] }
        let now = Date().timeIntervalSince1970
        return Self.childPids(of: agent.pid).compactMap { p -> String? in
            guard ["zsh", "bash", "sh"].contains(Self.comm(of: p)) else { return nil }
            let kids = Self.childPids(of: p)
            guard let job = kids.first else { return nil }
            let age = Self.startTime(of: p).map { now - $0 } ?? 0
            let argvs = kids.map { Self.processArgv(pid: $0) ?? [Self.comm(of: $0)] }
            return AgentWork.isWork(argvs, age: age) ? Self.jobName(pid: job) : nil
        }
    }

    /// Seconds since 1970 the process started.
    private static func startTime(of pid: pid_t) -> TimeInterval? {
        var info = proc_bsdinfo()
        let size = Int32(MemoryLayout<proc_bsdinfo>.size)
        guard proc_pidinfo(pid, PROC_PIDTBSDINFO, 0, &info, size) == size else { return nil }
        return TimeInterval(info.pbi_start_tvsec) + TimeInterval(info.pbi_start_tvusec) / 1_000_000
    }

    private static func childPids(of parent: pid_t) -> [pid_t] {
        var pids = [pid_t](repeating: 0, count: 64)
        let n = pids.withUnsafeMutableBytes { raw in
            proc_listchildpids(parent, raw.baseAddress, Int32(raw.count))
        }
        guard n > 0 else { return [] }
        return pids.prefix(Int(n)).filter { $0 > 0 }.sorted()
    }

    private static func comm(of pid: pid_t) -> String {
        var name = [CChar](repeating: 0, count: 2 * Int(MAXCOMLEN) + 1)
        guard proc_name(pid, &name, UInt32(name.count)) > 0 else { return "" }
        return String(cString: name)
    }

    /// The command's own name; for interpreters (`node x/codex`, `python3
    /// tool.py`) the script it runs.
    private static let interpreters: Set<String> = ["node", "python", "python3", "ruby", "bun", "deno"]

    private static func jobName(pid: pid_t) -> String {
        guard let argv = processArgv(pid: pid), let first = argv.first else { return comm(of: pid) }
        let exe = (first as NSString).lastPathComponent
        if interpreters.contains(exe),
           let script = argv.dropFirst().first(where: { !$0.hasPrefix("-") }) {
            return ((script as NSString).lastPathComponent as NSString).deletingPathExtension
        }
        return exe
    }

    /// p_comm is the executable file's name, which for claude is its version
    /// number ("2.1.304": ~/.local/bin/claude resolves to a versioned
    /// binary). argv[0] carries the name the command was invoked by.
    private static func processName(of child: (pid: pid_t, comm: String)) -> String {
        let launch = processLaunchInfo(pid: child.pid)
        // Native Claude, whatever name started it (a wrapper, `exec -a`):
        // the binary lives in .../claude/versions/<version> (0.4.143).
        if let exec = launch?.execPath, exec.contains("/claude/versions/") { return "claude" }
        // Codex runs as `node .../bin/codex`: the script names the agent (0.4.31).
        if let argv = launch?.argv, let argv0 = argv.first, !argv0.isEmpty {
            let exe = (argv0 as NSString).lastPathComponent
            if interpreters.contains(exe),
               let script = argv.dropFirst().first(where: { !$0.hasPrefix("-") }) {
                return ((script as NSString).lastPathComponent as NSString).deletingPathExtension
            }
            return exe
        }
        return child.comm
    }

    nonisolated static func processArgv(pid: pid_t) -> [String]? {
        processLaunchInfo(pid: pid)?.argv
    }

    nonisolated private static func processLaunchInfo(pid: pid_t) -> (argv: [String], claudeConfigDirectory: String?, execPath: String)? {
        var mib: [Int32] = [CTL_KERN, KERN_PROCARGS2, pid]
        var size = 0
        guard sysctl(&mib, 3, nil, &size, nil, 0) == 0, size > 4 else { return nil }
        var buf = [UInt8](repeating: 0, count: size)
        guard sysctl(&mib, 3, &buf, &size, nil, 0) == 0, size > 4 else { return nil }
        let argc = Int(buf.withUnsafeBytes { $0.load(as: Int32.self) })
        // Layout: argc, exec_path\0, zero padding, argv[0]\0 argv[1]\0 ... env
        var i = MemoryLayout<Int32>.size
        let execStart = i
        while i < size, buf[i] != 0 { i += 1 }
        let execPath = String(bytes: buf[execStart..<i], encoding: .utf8) ?? ""
        while i < size, buf[i] == 0 { i += 1 }
        var args: [String] = []
        var start = i
        while i <= size, args.count < argc {
            if i == size || buf[i] == 0 {
                guard let s = String(bytes: buf[start..<i], encoding: .utf8) else { return nil }
                args.append(s)
                start = i + 1
            }
            i += 1
        }
        guard !args.isEmpty else { return nil }
        // Only retain this non-secret selector, never the child's other env
        // values (which can include tokens). The kernel buffer stays local.
        let prefix = Array("CLAUDE_CONFIG_DIR=".utf8)
        var profile: String?
        while i < size {
            while i < size, buf[i] == 0 { i += 1 }
            let start = i
            while i < size, buf[i] != 0 { i += 1 }
            if i - start >= prefix.count, buf[start..<i].starts(with: prefix) {
                profile = String(bytes: buf[(start + prefix.count)..<i], encoding: .utf8)
                break
            }
        }
        return (args, profile, execPath)
    }

    /// The conversation a Claude process runs, from the file Claude keeps
    /// for it: `<config dir>/sessions/<pid>.json` with `sessionId` and
    /// `startedAt` (ms). A recycled pid is told apart by its start time.
    /// The `.key` files next to it are secrets and never read.
    static func claudeSessionFromFile(pid: pid_t, configDirectory: String?,
                                      home: URL = FileManager.default.homeDirectoryForCurrentUser,
                                      processStart: Date? = nil) -> String? {
        let dir = configDirectory.map { URL(fileURLWithPath: $0) } ?? home.appendingPathComponent(".claude")
        let file = dir.appendingPathComponent("sessions/\(pid).json")
        guard let data = try? Data(contentsOf: file),
              let obj = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              (obj["pid"] as? NSNumber)?.int32Value == pid,
              let id = obj["sessionId"] as? String, UUID(uuidString: id) != nil else { return nil }
        guard let start = processStart ?? processStartTime(pid: pid) else { return id }
        // Claude writes when its process started in `procStart` (UTC, the
        // format of `ps -o lstart`). `startedAt` moves on with every new
        // conversation in the same process (/clear, a resume, a compaction),
        // so a Claude that started a new one an hour in was taken for a
        // stranger after a restart and its window lost the simple view.
        if let procStart = obj["procStart"] as? String, let at = Self.lstartFormat.date(from: procStart.split(separator: " ").joined(separator: " ")) {
            return abs(at.timeIntervalSince1970 - start.timeIntervalSince1970) < 3 ? id : nil
        }
        if let started = (obj["startedAt"] as? NSNumber)?.doubleValue,
           abs(started / 1000 - start.timeIntervalSince1970) > 120 { return nil }
        return id
    }

    private static let lstartFormat: DateFormatter = {
        let f = DateFormatter()
        f.locale = Locale(identifier: "en_US_POSIX")
        f.timeZone = TimeZone(identifier: "UTC")
        f.dateFormat = "EEE MMM d HH:mm:ss yyyy"
        return f
    }()

    private static func processStartTime(pid: pid_t) -> Date? {
        var info = proc_bsdinfo()
        let size = Int32(MemoryLayout<proc_bsdinfo>.size)
        guard proc_pidinfo(pid, PROC_PIDTBSDINFO, 0, &info, size) == size else { return nil }
        return Date(timeIntervalSince1970: Double(info.pbi_start_tvsec) + Double(info.pbi_start_tvusec) / 1e6)
    }

    /// A saved Claude resume command, split into its profile and the rest:
    /// `CLAUDE_CONFIG_DIR='/x y' claude --continue` → ("/x y", "claude --continue").
    /// Nil when the command is not Claude's.
    static func claudeCommand(_ command: String) -> (configDirectory: String?, rest: String)? {
        let prefix = "CLAUDE_CONFIG_DIR="
        guard command.hasPrefix(prefix) else {
            return command.hasPrefix("claude") ? (nil, command) : nil
        }
        var value = ""
        var rest = Substring(command.dropFirst(prefix.count))
        while let c = rest.first, c != " " {
            if c == "'" {
                rest = rest.dropFirst()
                guard let close = rest.firstIndex(of: "'") else { return nil }
                value += rest[..<close]
                rest = rest[rest.index(after: close)...]
            } else if c == "\\" {
                rest = rest.dropFirst()
                if let next = rest.first { value.append(next); rest = rest.dropFirst() }
            } else {
                value.append(c)
                rest = rest.dropFirst()
            }
        }
        let tail = rest.drop(while: { $0 == " " })
        guard tail.hasPrefix("claude"), !value.isEmpty else { return nil }
        return (value, String(tail))
    }

    /// `claude --continue`, with or without a profile: not yet pinned to a conversation.
    static func isBareClaudeContinue(_ command: String) -> Bool {
        claudeCommand(command) != nil && command.hasSuffix("--continue")
    }

    static func shellQuote(_ s: String) -> String {
        if !s.isEmpty, s.range(of: "[^A-Za-z0-9_@%+=:,./-]", options: .regularExpression) == nil {
            return s
        }
        return "'" + s.replacingOccurrences(of: "'", with: "'\\''") + "'"
    }

    /// Live cwd of the shell, for session restore. OSC 7 when available,
    /// otherwise read from the kernel by pid.
    func currentWorkingDirectory() -> String {
        if let reportedCwd { return reportedCwd }
        if let pid = shellPid, let cwd = Self.processCwd(pid: pid) { return cwd }
        return startCwd
    }

    private static func processCwd(pid: pid_t) -> String? {
        var info = proc_vnodepathinfo()
        let size = Int32(MemoryLayout<proc_vnodepathinfo>.size)
        let result = proc_pidinfo(pid, PROC_PIDVNODEPATHINFO, 0, &info, size)
        guard result == size else { return nil }
        return withUnsafePointer(to: &info.pvi_cdir.vip_path) {
            $0.withMemoryRebound(to: CChar.self, capacity: Int(MAXPATHLEN)) {
                String(cString: $0)
            }
        }
    }

    private static func ctlDirectory() -> String? {
        guard let dir = Bundle.main.executableURL?.deletingLastPathComponent() else { return nil }
        let ctl = dir.appendingPathComponent("qeeplctl")
        return FileManager.default.isExecutableFile(atPath: ctl.path) ? dir.path : nil
    }

    // MARK: - LocalProcessDelegate
    //
    // Direct delivery: dataReceived runs on SwiftTerm's parse thread for this
    // terminal; processTerminated still arrives on main. Before 0.3.27 every
    // batch of every terminal hopped to main (dispatchQueue.sync) and was
    // parsed there: ten streaming agents starved rendering and the echo of
    // what the user typed.

    /// Output parsed since the last main-thread drain (ring, remote tap,
    /// attention counters): filled on the parse thread, drained on main.
    let tap = OutputTap()

    nonisolated func dataReceived(slice: ArraySlice<UInt8>) {
        if tap.muted { return }
        // feed is nonisolated and parses under the terminal lock.
        tap.terminal?.feed(byteArray: slice)
        switch tap.add(slice) {
        case .none:
            break
        case .async:
            DispatchQueue.main.async { [weak self] in self?.drainTap() }
        case .sync:
            // Main lagging a megabyte behind: wait for it, exactly like the
            // old synchronous delivery, so memory cannot run away. Already on
            // main (a live terminal taken back from the keeper hands over its
            // buffer here at launch): drain right here. main.sync from main
            // traps, and Qeepl died at launch with a megabyte waiting (29.11).
            // Not main.sync from here either: on quit main waits for this
            // queue (`PtyProcess.detach`), and both waited forever (26.12).
            if Thread.isMainThread {
                MainActor.assumeIsolated { drainTap() }
            } else {
                let tap = tap
                DispatchQueue.main.async { [weak self] in
                    guard let self else { _ = tap.take(); return }
                    self.drainTap()
                }
                tap.waitForDrain()
            }
        }
    }

    /// Main thread: moves everything parsed since the last drain into the
    /// ring and out to the listeners in one batch.
    func drainTap() {
        let chunk = tap.take()
        guard !chunk.isEmpty else { return }
        ring.append(chunk)
        totalOutput += UInt64(chunk.count)
        modes.feed(chunk)
        scrollbackDirty = true
        if Date() >= attentionQuietUntil { burstBytes += chunk.count }
        lastOutputAt = Date()
        if CanvasViewController.traceResting, terminal.enclosingCanvasWindow?.panStill != nil {
            Log.info("resting", "output wakes: " + String(decoding: chunk.prefix(60), as: UTF8.self).debugDescription)
        }
        terminal.enclosingCanvasWindow?.contentChanged()
        if burstBytes >= 2048 { onBurst?() }
        if burstBytes >= 1024 { ActivityCenter.shared.outputSeen() }
        onOutput?(chunk)
        noteCodexUpdate(chunk)
        recoverShellMouseModes()
        noteInputRuleColor(chunk)
        shareTalk()
        simple?.outputArrived()
    }

    /// The colour of Claude's input box here, as it last drew it; the docked
    /// note's answer row takes it (0.4.241). nil: the plain colour or no box.
    private(set) var claudeRuleColor: NSColor?

    private func noteInputRuleColor(_ chunk: Data) {
        guard claudeTranscript != nil, chunk.count > 12,
              chunk.range(of: Data([0xE2, 0x9D, 0xAF])) != nil,
              let found = ClaudeScreen.inputRuleColor(in: chunk), found != claudeRuleColor else { return }
        claudeRuleColor = found
        NotificationCenter.default.post(name: .qeeplClaudeRuleColorChanged, object: self)
    }

    func processTerminated(_ source: PtyProcess, exitCode: Int32?) {
        drainTap()
        if let windowID { PtyKeeper.shared.drop(id: windowID) }
        Log.info("window", "terminal \((windowID ?? "?").prefix(8)) process exited code=\(exitCode.map(String.init) ?? "?")"
                 + (isFrozen ? " (frozen on purpose)" : ""))
        // A freeze ends the process on purpose; the window stays.
        if isFrozen {
            if startAfterExit != nil {
                DispatchQueue.main.async { [weak self] in self?.finishDeferredThaw() }
            }
            return
        }
        onProcessExit?()
    }

    func getWindowSize() -> winsize { lastWinSize }

    // MARK: - TerminalViewDelegate

    func send(source: TerminalView, data: ArraySlice<UInt8>) {
        if replaying { return }
        // The light/dark report after a look change is the terminal
        // speaking, not the user: it must not clear a Done chip.
        if Self.isColorSchemeReport(data) {
            sendRaw(Data(data))
            return
        }
        burstBytes = 0
        enclosingCanvasWindow?.typedWhileLoading(data)
        if Self.isEscape(data), !Self.isMetaPrefix(NSApp.currentEvent), simple?.dismissFloating() == true { return }
        if data.elementsEqual([0x0D]) { simple?.personSent() }
        // A paste comes bracketed (it starts with Esc), a picture as Ctrl+V:
        // either brings Claude's box up over what is read, as a typed key does.
        // So does a key that rubs out what is typed in the box.
        if Self.isPaste(data) || Self.isErasing(data) { simple?.personTyped() }
        if Self.isTyping(data) {
            typedAt = Date()
            simple?.personTyped()
            // A mark left by a start that ended goes once the person takes over.
            if programStart != nil, trustWatch?.finished ?? true { programStart = nil }
        }
        onUserInput?()
        sendRaw(Data(TerminalKeyboard.compatibleControlKeys(data)))
    }

    /// Esc as the terminal sends it: alone, or as the kitty keyboard writes
    /// it for a program that asked for those keys.
    static func isEscape(_ data: ArraySlice<UInt8>) -> Bool {
        data.elementsEqual([0x1B]) || data.elementsEqual(Array("\u{1B}[27u".utf8))
    }

    /// The Esc the terminal sends ahead of a key held with Option (Option as
    /// Meta: Option+Backspace is Esc, then DEL, in two sends). It is that
    /// key, not the Esc key: it must not put Claude's box away (22.12: with
    /// the box up over the conversation, Option+Backspace rubbed out a letter
    /// instead of a word, the Esc half was taken for "put the box away").
    static func isMetaPrefix(_ event: NSEvent?) -> Bool {
        guard let event, event.type == .keyDown, event.keyCode != 53 else { return false }
        return event.modifierFlags.contains(.option)
    }

    static func isPaste(_ data: ArraySlice<UInt8>) -> Bool {
        data.starts(with: Array("\u{1B}[200~".utf8)) || data.elementsEqual([0x16])
    }

    /// A key that rubs out what is typed: Backspace (DEL or Ctrl+H, held down
    /// it comes several at once), Option+Backspace, Ctrl+W, Ctrl+U and the
    /// forward Delete.
    static func isErasing(_ data: ArraySlice<UInt8>) -> Bool {
        guard let first = data.first else { return false }
        if first == 0x7F || first == 0x08 { return data.allSatisfy { $0 == first } }
        return data.elementsEqual([0x17]) || data.elementsEqual([0x15]) || data.elementsEqual([0x1B, 0x7F])
            || data.elementsEqual(Array("\u{1B}[3~".utf8))
    }

    /// `CSI ? 997 ; 1 n` (dark) or `CSI ? 997 ; 2 n` (light).
    static func isColorSchemeReport(_ data: ArraySlice<UInt8>) -> Bool {
        data.elementsEqual("\u{1B}[?997;1n".utf8) || data.elementsEqual("\u{1B}[?997;2n".utf8)
    }

    func sizeChanged(source: TerminalView, newCols: Int, newRows: Int) {
        // Older bytes must reach mirrors before the geometry barrier; notify
        // before SIGWINCH can make the process draw using its new dimensions.
        drainTap()
        onGeometryChange?()
        // clamping: a degenerate frame (window squeezed below the titlebar by
        // a bad IPC/session/remote rect) yields negative rows, and a plain
        // UInt16() init traps.
        var size = winsize(ws_row: UInt16(clamping: newRows), ws_col: UInt16(clamping: newCols),
                           ws_xpixel: 0, ws_ypixel: 0)
        lastWinSize = size
        process.updateWindowSize(&size)
    }

    func setTerminalTitle(source: TerminalView, title: String) {
        guard !replaying else { return }
        onTitleChange?(title)
    }

    func hostCurrentDirectoryUpdate(source: TerminalView, directory: String?) {
        if let directory, let url = URL(string: directory), url.isFileURL {
            reportedCwd = url.path
        } else if let directory, directory.hasPrefix("/") {
            reportedCwd = directory
        }
    }

    func scrolled(source: TerminalView, position: Double) { promptMarks.scrolled() }
    func bell(source: TerminalView) {
        guard !replaying, !isFrozen else { return }
        onBell?()
    }
    func rangeChanged(source: TerminalView, startY: Int, endY: Int) {}
    func iTermContent(source: TerminalView, content: ArraySlice<UInt8>) {
        // `ESC ] 1337 ; QeeplAgent=<base64 JSON> BEL` from scripts/remote-hooks
        // (Claude Code on a server reached over ssh). Replayed history is
        // old news: its sequences must not re-raise chips on restore.
        guard !replaying, let text = String(bytes: content, encoding: .utf8),
              text.hasPrefix("QeeplAgent="),
              let data = Data(base64Encoded: String(text.dropFirst("QeeplAgent=".count))),
              let event = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else { return }
        // Only while ssh runs here: any output can carry the sequence, and a
        // `cat` of a file raised spinners and chips (26.12). Hooks here
        // report through qeeplctl, never this way.
        guard let pid = shellPid.flatMap({ Self.program(of: $0) }),
              Self.takesAgentReports(from: Self.processName(of: pid)) else { return }
        if event["hook_event_name"] as? String == "SessionEnd" {
            remoteAgentSession = nil
            remoteAgentPID = nil
        } else if let agent = SSHAgentSession(event: event) {
            remoteAgentSession = agent
            remoteAgentPID = pid.pid
        }
        onAgentEvent?(event)
    }

    /// A program whose output may report a server's agent (OSC `QeeplAgent`).
    nonisolated static func takesAgentReports(from program: String) -> Bool { program == "ssh" }

    /// Claude Code and Codex report their state in the output (OSC 7501,
    /// 0.4.204): SwiftTerm answers their query and keeps the
    /// records; the root one (no id) is the agent's own. Works without hooks,
    /// so for Codex and for an agent on a server over ssh too. Replayed
    /// history is old news.
    func programStatusChanged(source: TerminalView, records: [TerminalProgramStatus]) {
        guard !replaying else { return }
        let root = records.first { $0.id.isEmpty }
        programStatusApp = root?.effectiveApp?.lowercased()
        let key = root.map { "\($0.state.rawValue)|\($0.kind?.rawValue ?? "")|\($0.message ?? "")" } ?? "clear"
        guard key != lastProgramStatus else { return }
        lastProgramStatus = key
        if let root {
            onProgramStatus?(root.state.rawValue, root.kind?.rawValue, root.message)
        } else {
            onProgramStatus?("clear", nil, nil)
        }
    }

    /// A program's link (OSC 8): one to a program shows in Finder.
    func requestOpenLink(source: TerminalView, link: String, params: [String: String]) {
        OpenLink.printed(link)
    }

    func clipboardCopy(source: TerminalView, content: Data) {
        if let text = String(data: content, encoding: .utf8) {
            // A program's own copy speaks up only where the person is: one
            // working in the background may copy whenever it likes.
            CopyTarget.put(text, quiet: source.window?.firstResponder !== source)
        }
    }

    func clipboardRead(source: TerminalView) -> Data? { nil }

    func kittyClipboardCapabilities(source: TerminalView) -> KittyClipboardCapabilities { [] }

    func kittyClipboardAvailableMimeTypes(source: TerminalView,
                                          location: KittyClipboardLocation) -> [String]? { nil }

    func kittyClipboardRead(source: TerminalView, location: KittyClipboardLocation,
                            mimeType: String) -> KittyClipboardReadResult? { nil }

    func kittyClipboardWrite(source: TerminalView, location: KittyClipboardLocation,
                             content: KittyClipboardWriteContent) -> KittyClipboardWriteResult {
        .unsupported
    }

    func kittyClipboardRequestPermission(source: TerminalView,
                                         request: KittyClipboardPermissionRequest) -> KittyClipboardPermissionResult {
        .deny
    }
}




/// The cells of a held selection, lit in the selection blue over the
/// terminal after SwiftTerm let its own highlight go (29.11).
final class HeldSelectionView: NSView {
    weak var owner: PaneTerminalView?
    override func hitTest(_ point: NSPoint) -> NSView? { nil }

    override func draw(_ dirtyRect: NSRect) {
        guard let owner else { return }
        var cells = owner.litCells
        // SwiftTerm shows its own selection while it has one; scrolled, the
        // cells are no longer the ones picked.
        if let held = owner.heldSelection, !owner.selectionActive, owner.terminalStateSnapshot().viewportRow == held.viewport {
            cells += held.cells
        }
        let cell = TerminalCell.size(owner)
        Palette.selection(light: false).withAlphaComponent(0.85).setFill()
        for (row, columns) in cells {
            NSRect(x: CGFloat(columns.lowerBound) * cell.width, y: bounds.height - CGFloat(row + 1) * cell.height,
                   width: CGFloat(columns.count) * cell.width, height: cell.height)
                .fill(using: .plusLighter)
        }
    }
}
