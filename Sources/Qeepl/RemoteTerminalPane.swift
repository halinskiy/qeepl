import AppKit
import SwiftTerm

/// Mirror of a terminal that runs inside Qeepl on another Mac. Renders
/// the remote pty's output stream and forwards local keystrokes back over
/// the network; nothing executes on this machine. Paste shortcuts on a
/// mirror are intercepted by RemoteClient's event monitor (SwiftTerm's
/// keyDown is not open to overriding): the local pasteboard is shipped to
/// the host before the keystroke runs there.
final class RemoteTerminalPane: NSView, TerminalViewDelegate {
    let terminal: TerminalView
    /// Keystrokes to forward to the host's pty.
    var onInput: ((Data) -> Void)?
    /// Reply's quote, handed to the host before the Return (0.4.419); nil
    /// when the host's Qeepl is older and would not take it.
    var onQuote: ((String) -> Void)?
    /// The host applies its preference, then sends the new font and grid back.
    var onFontChange: ((TerminalFontChange) -> Void)?
    /// BEL in the host's output stream (Claude Code rings when it finishes).
    var onBell: (() -> Void)?
    /// A human typed into the mirror.
    var onUserInput: (() -> Void)?

    private var hostDimensions: TerminalDimensions?

    // Attention ("Done" chip): a burst of streamed output followed by
    // silence means the agent over there finished. Same logic as the local
    // TerminalPane.
    private var burstBytes = 0
    private(set) var lastOutputAt = Date.distantPast

    /// A burst big enough for the "Done" chip is waiting out its quiet period.
    var hasPendingBurst: Bool { burstBytes >= 2048 }
    /// Output is streaming right now (an agent or a build at work): a real
    /// amount since the last keystroke and the latest chunk under 3 s old.
    var isStreaming: Bool { burstBytes >= 1024 && Date().timeIntervalSince(lastOutputAt) < 3 }
    /// Arms the controller's one-shot attention timer (see TerminalPane).
    var onBurst: (() -> Void)?

    func attentionReady(threshold: TimeInterval = 10, minBurst: Int = 2048) -> Bool {
        guard burstBytes >= minBurst,
              Date().timeIntervalSince(lastOutputAt) >= threshold else { return false }
        burstBytes = 0
        return true
    }

    /// The initial snapshot replay is history, not fresh work: it must not
    /// raise the chip on every (re)connect.
    func resetAttention() {
        burstBytes = 0
    }

    init() {
        // Use the same keyboard/context-menu handling as a local terminal.
        // CanvasAppWindow reserves Ctrl+Enter only for PaneTerminalView.
        self.terminal = PaneTerminalView.make()
        super.init(frame: .zero)

        wantsLayer = true
        layer?.backgroundColor = TerminalLook.dark.background.cgColor

        terminal.terminalDelegate = self
        // Old hosts do not send geometry. Their default is the best fallback;
        // the client's font preference must never reflow the host's stream.
        terminal.font = NSFont.monospacedSystemFont(ofSize: TerminalPane.defaultFontSize, weight: .regular)
        terminal.scrollerStyle = .overlay
        terminal.optionAsMetaKey = true
        TerminalLook.dark.apply(to: terminal, notify: false)
        terminal.menu = makeContextMenu()
        (terminal as? PaneTerminalView)?.cardRows = { [weak self, weak terminal] in
            var rows: [[CardItem]] = []
            if let t = terminal as? PaneTerminalView { rows.append(t.editCardItems()) }
            rows.append(TerminalPane.fontCardItems { self?.onFontChange?($0) })
            if let w = self?.enclosingCanvasWindow { rows.append([w.lockCardItem()]) }
            return rows
        }

        // Frames, not constraints; same reasoning as TerminalPane: Auto
        // Layout pixel-aligns inside the zoomed canvas and burns a layout
        // pass per zoom frame (macOS 26/27 per-cycle pass budget).
        addSubview(terminal)
        promptMarks.terminal = terminal
        promptMarks.revision = { [weak self] in self?.fedBytes ?? 0 }
        addSubview(promptMarks, positioned: .above, relativeTo: terminal)
        // The simple view, from the turns the host sends (0.4.245).
        simple = SimpleViewDriver(terminal: terminal, marks: promptMarks, in: self)
        simple.selection.pastesFiles = false
        // Letters shown before the host echoes them (LocalEcho) stay off: the
        // cursor SwiftTerm reports lags Claude's redraws, and the guesses
        // landed on the wrong row with a second cursor (29.11).
        simple.enabled = { [weak self] in self?.showsSimple ?? false }
        // Codex's limits come from the other Mac with the window's status numbers.
        simple.codexStatus = { [weak self] in self?.enclosingCanvasWindow?.claudeStatus }
        simple.stamp = { [weak self] in
            guard let self else { return "" }
            return "\(self.fedBytes)|\(self.talkVersion)|\(self.enclosingCanvasWindow?.agentState ?? .idle)"
        }
        simple.turns = { [weak self] in
            guard let self, !self.talk.isEmpty else { return nil }
            // Built again only when the host sent new words or the agent
            // started or stopped (30.11: on every output it was part of a
            // main thread busy 97% of the time while the canvas moved).
            let working = self.enclosingCanvasWindow?.agentState == .working
            if let kept = self.keptTurns, kept.version == self.talkVersion, kept.working == working { return kept.turns }
            let turns = SimpleTranscript.turns(self.talk, working: working)
            self.keptTurns = (self.talkVersion, working, turns)
            return turns
        }
        simple.light = { [weak self] in self?.isLight ?? false }
        simple.send = { [weak self] data in self?.onInput?(data) }
        simple.quotesThroughHook = { [weak self] in
            guard let self, self.onQuote != nil, let w = self.enclosingCanvasWindow else { return false }
            return w.hookDriven || w.remoteClaude
        }
        simple.handQuote = { [weak self] words in self?.onQuote?(words) }
        simple.inTurn = { [weak self] in [.working, .asking].contains(self?.enclosingCanvasWindow?.agentState ?? .idle) }
        simple.label = { [weak self] in String(self?.enclosingCanvasWindow?.id.prefix(15) ?? "") }
        // Claude's file lives on the other Mac: the width rule alone.
        (terminal as? PaneTerminalView)?.cleanCopy = { raw, cols in CleanCopy.text(raw, cols: cols, messages: []) }
        layoutTerminal()
    }

    /// Prompt ticks and the pinned prompt, as in a terminal of this Mac
    /// (times only where Claude's file is at hand: on its own Mac).
    let promptMarks = PromptMarksView()
    private(set) var fedBytes: UInt64 = 0

    /// The host Claude's last turns (host 0.4.245+); empty: no simple view.
    var talk: [ClaudeTranscript.Message] = [] { didSet { talkVersion &+= 1 } }
    private var talkVersion = 0
    private var keptTurns: (version: Int, working: Bool, turns: [SimpleTurn])?
    /// A picture of the conversation came from the host: laid out again.
    func picturesArrived() { talkVersion &+= 1 }
    private(set) var simple: SimpleViewDriver!
    /// Letters typed here show before the host echoes them (mosh's idea).
    private(set) var echo: LocalEcho!
    var showsSimple: Bool { TerminalPane.simpleEnabled }

    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        simple?.windowChanged(window)
    }

    private func layoutTerminal() {
        var size = NSSize(width: max(0, bounds.width - 8), height: max(0, bounds.height - 8))
        if let hostDimensions {
            if terminal.terminalDimensions != hostDimensions {
                terminal.resize(cols: hostDimensions.cols, rows: hostDimensions.rows)
            }
            // The host grid is authoritative, even while the matching window
            // frame event is in flight. Do not briefly resize to the client's
            // bounds and back: that reflows already rendered TUI output.
            size = terminal.getOptimalFrameSize().size
            size.width += 0.01
            size.height += 0.01
        }
        let frame = NSRect(x: 6, y: 4, width: size.width, height: size.height)
        if terminal.frame != frame { terminal.frame = frame }
        if promptMarks.frame != frame { promptMarks.frame = frame }
        simple?.place()
        echo?.draw()
    }

    override func layout() {
        layoutTerminal()
        super.layout()
    }

    override func resizeSubviews(withOldSize oldSize: NSSize) {
        super.resizeSubviews(withOldSize: oldSize)
        layoutTerminal()
    }

    func applyHostGeometry(_ info: [String: Any]) {
        if let size = info["fontSize"] as? Double, size.isFinite, (8...72).contains(size),
           terminal.font.pointSize != CGFloat(size) {
            terminal.font = NSFont.monospacedSystemFont(ofSize: CGFloat(size), weight: .regular)
        }
        if let cols = info["cols"] as? Int, let rows = info["rows"] as? Int,
           (1...10_000).contains(cols), (1...10_000).contains(rows), cols * rows <= 1_000_000 {
            hostDimensions = TerminalDimensions(cols: cols, rows: rows)
        }
        layoutTerminal()
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) is not supported") }

    private func makeContextMenu() -> NSMenu {
        let menu = NSMenu()
        menu.delegate = AutoFillStripper.shared
        let sizeItem = NSMenuItem(title: L("Font Size"), action: nil, keyEquivalent: "")
        sizeItem.submenu = MenuSliderView.fontMenu(
            value: { [weak self] in Double(self?.terminal.font.pointSize ?? TerminalPane.defaultFontSize) },
            onChange: { [weak self] in self?.onFontChange?($0) })
        menu.addItem(sizeItem)
        // Mirrors lock like local terminals (0.4.62); RemoteClient keeps it.
        menu.addItem(.separator())
        menu.addItem(lockWindowMenuItem())
        return menu
    }

    func feed(_ data: Data) {
        terminal.feed(byteArray: ArraySlice([UInt8](data)))
        fedBytes += UInt64(data.count)
        burstBytes += data.count
        lastOutputAt = Date()
        terminal.enclosingCanvasWindow?.contentChanged()
        if burstBytes >= 2048 { onBurst?() }
        if burstBytes >= 1024 { ActivityCenter.shared.outputSeen() }
        echo?.hostOutput()
        simple?.outputArrived()
    }

    /// Replays the attach snapshot without the engine's answers to stale
    /// terminal queries leaking INTO THE HOST'S PTY as garbage input.
    func feedSnapshot(_ data: Data) {
        replaying = true
        terminal.feed(byteArray: ArraySlice([UInt8](data)))
        fedBytes += UInt64(data.count)
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.6) { [weak self] in
            self?.replaying = false
        }
    }

    private var replaying = false

    // MARK: - Light or dark: the host's look (0.4.94)

    /// A mirror paints the look the person chose on this Mac (0.4.385): with Light Terminals on, the other Mac's
    /// terminals stayed dark here while only this Mac's sleeping ones went light (08.12). Before, it painted the
    /// host's look.
    private(set) var isLight = false
    var onLookChange: (() -> Void)?

    func applyLook(light: Bool) {
        guard light != isLight else { return }
        isLight = light
        (terminal as? PaneTerminalView)?.paintsLight = light
        promptMarks.light = light
        let look = TerminalLook.of(light: light)
        layer?.backgroundColor = look.background.cgColor
        // No report to the program: it runs on the host, whose own terminal
        // already told it.
        look.apply(to: terminal, notify: false)
        onLookChange?()
    }

    // MARK: - TerminalViewDelegate: input goes to the network, the rest is
    // display-only (the host owns the real pty and its size).

    func send(source: TerminalView, data: ArraySlice<UInt8>) {
        if replaying { return }
        burstBytes = 0
        if TerminalPane.isEscape(data), simple?.dismissFloating() == true { return }
        onUserInput?()
        if data.elementsEqual([0x0D]) { simple?.personSent() }
        if TerminalPane.isTyping(data) || TerminalPane.isPaste(data) || TerminalPane.isErasing(data) { simple?.personTyped() }
        echo?.typed(data)
        onInput?(Data(TerminalKeyboard.compatibleControlKeys(data)))
    }

    func sizeChanged(source: TerminalView, newCols: Int, newRows: Int) {}
    func setTerminalTitle(source: TerminalView, title: String) {}
    func hostCurrentDirectoryUpdate(source: TerminalView, directory: String?) {}
    func scrolled(source: TerminalView, position: Double) { promptMarks.scrolled() }
    func bell(source: TerminalView) { onBell?() }
    func rangeChanged(source: TerminalView, startY: Int, endY: Int) {}
    func iTermContent(source: TerminalView, content: ArraySlice<UInt8>) {}

    func requestOpenLink(source: TerminalView, link: String, params: [String: String]) {
        if let url = URL(string: link), let scheme = url.scheme,
           ["http", "https"].contains(scheme.lowercased()) {
            NSWorkspace.shared.open(url)
        }
    }

    func clipboardCopy(source: TerminalView, content: Data) {
        if let text = String(data: content, encoding: .utf8) {
            NSPasteboard.general.clearContents()
            NSPasteboard.general.setString(text, forType: .string)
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
