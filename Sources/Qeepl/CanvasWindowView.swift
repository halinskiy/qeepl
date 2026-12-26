import AppKit

enum PaneKind: String {
    case terminal
    case note
    /// Mirror of a terminal on another Mac (never saved into the session).
    case remote

    /// Size of a new window of this kind when nothing else is asked for
    /// (menu, context menu, IPC without w/h, remote-term).
    var defaultSize: NSSize {
        switch self {
        case .terminal, .remote: return CanvasGrid.size(for: .terminal)
        case .note: return CanvasGrid.size(for: .note)
        }
    }
}

/// Plain container with top-left origin, so chrome children lay out
/// in the same coordinate space as the canvas window itself.
final class FlippedContainerView: NSView {
    override var isFlipped: Bool { true }
}

/// A window that lives on the infinite canvas: chrome (title bar, border,
/// shadow) around any CanvasPane, including browser-hosted local files.
final class CanvasWindowView: NSView {
    override var isFlipped: Bool { true }

    let id: String
    let kind: PaneKind
    let contentPane: NSView & CanvasPane
    weak var controller: CanvasViewController?

    /// The window's frame: its background, border and corners, and the title
    /// bar and content inside it, faded as one when the window is dimmed.
    let chrome = FlippedContainerView()
    /// Sleep stays quiet; connection status is opaque and readable above the dimmed chrome.
    /// Its appearance is selected by refreshOpacity, not inherited from the window's fading.
    let statusChip = ChipView(background: Palette.ink.withAlphaComponent(0.05),
                              text: Palette.ink.withAlphaComponent(0.3), weight: .medium)
    /// "Codex" beside "Asleep", the same quiet pill (0.4.284): among similar
    /// titles the few Codex windows are told apart without waking them.
    /// Claude's windows get none: waking one just opens Claude again.
    let codexChip = ChipView(background: Palette.ink.withAlphaComponent(0.05),
                             text: Palette.ink.withAlphaComponent(0.3), weight: .medium)
    private let titlebar = TitlebarView()
    /// The agent works now: the title lights up when Highlight Working is on (ActivityCenter sets it).
    var showsWorking: Bool {
        get { titlebar.working }
        set { if titlebar.working != newValue { titlebar.working = newValue; markPictureStale() } }
    }
    private(set) var isActiveWindow = false
    /// When this view was made: a restore or a reconnect makes windows anew,
    /// and an agent "finishing" right after that has only come back (0.4.190).
    let bornAt = Date()
    /// Render sleep (RenderSleep.swift): the still shown instead of the
    /// live terminal, and when it was drawn.
    var sleepView: TerminalSleepView?
    /// What sleeps with the terminal (the simple view over it), shown again on waking.
    var sleepHid: [NSView] = []
    /// The content's picture while the camera moves (`showPanStill`).
    var panStill: PanStillView?
    /// When its content last changed: a window resting longer becomes a picture.
    var contentChangedAt = Date()
    /// What the picture hid, shown again when the window wakes.
    var panStillHid: [NSView] = []
    var panRaster = false
    /// The window drawn while the canvas rests, all but its live Metal
    /// terminal (see-through there), shown while the camera moves (MotionPictures.swift).
    var motionPicture: (image: CGImage, outer: CGImage?, scale: CGFloat, size: NSSize, at: Date)?
    var motionStill: PanStillView?
    /// The picture of what stands over the frame (the "Asleep" chip).
    var motionOuterStill: PanStillView?
    /// When something the picture shows last changed (not the terminal's output).
    var pictureStaleAt = Date()
    func markPictureStale() {
        pictureStaleAt = Date()
        guard motionStill != nil else { return }
        // Zoomed out far the picture stands till the camera rests: the words
        // are too small to tell, and the lens goes on (24.12: every change of
        // a working window handed a pinch to AppKit, and it lagged).
        if let c = controller, c.motionFar, motionPicture?.size == bounds.size { return }
        dropMotionPicture()
        // A picture may have let the lens move past AppKit's drawn edge.
        // Hand the visible camera back before revealing the newly changed view.
        controller?.commitLens()
    }
    var motionHid: [NSView] = []
    var stillStamp = Date.distantPast
    /// The terminal's size when its still was taken (the still itself may
    /// reach further, over the simple view's area).
    var stillTerminalSize = NSSize.zero
    /// Removed from the live model immediately; the view may still fade out.
    var isClosing = false

    /// Content parked far outside the viewport: a hidden pane does not draw
    /// (terminal output keeps parsing into the engine, nothing renders). The
    /// chrome (frame, shadow, titlebar) stays, so the minimap and the overview
    /// look the same.
    var isParked = false {
        didSet {
            guard isParked != oldValue else { return }
            if isParked, panStill != nil {
                // Out of reach: its picture goes too, the memory with it.
                dropPanStill()
            }
            contentPane.isHidden = isParked
            if !isParked { contentPane.needsDisplay = true }
        }
    }

    /// Zoomed far out (`CanvasViewController.updateDetail`). A see-through
    /// window (locked, offline mirror) then draws from one flattened bitmap:
    /// its translucency was blended layer by layer every frame, and with ~20
    /// locked terminals in view the GPU needed 11 ms a frame, over the 8.3 ms
    /// budget at 120 Hz; flattened it is ~4.7 ms and looks the same (0.4.63).
    var lowDetail = false {
        didSet {
            guard lowDetail != oldValue else { return }
            updateRasterization()
            refreshRenderSleep()
        }
    }

    private func updateRasterization() {
        let flatten = lowDetail && chrome.alphaValue < 1
        guard let layer = chrome.layer, layer.shouldRasterize != flatten else { return }
        // Pixel-exact at the low-detail threshold, sharper below it.
        layer.rasterizationScale = (window?.backingScaleFactor ?? 2) * CanvasViewController.lowDetailZoom
        layer.shouldRasterize = flatten
    }

    /// People with the shared note's page open (0.4.109).
    var viewers: [NoteShare.Viewer] {
        get { titlebar.viewers }
        set { titlebar.viewers = newValue }
    }

    var title: String {
        get { titlebar.title }
        set {
            // Dedup matters: Claude Code animates a spinner in the terminal
            // title several times a second. Without the guard every spinner
            // frame repainted the titlebar, re-armed the 1.2 s session-save
            // debounce (so the session never saved while a spinner ran) and
            // shipped a network `title` event to every subscriber.
            guard newValue != titlebar.title else { return }
            // A turn of that spinner is no change for the window's picture:
            // a working window never had a fresh one, and zooming past it the
            // lens gave the camera to AppKit (24.12).
            let spinnerTurn = Self.titleWords(titlebar.title) == Self.titleWords(newValue)
            titlebar.setTitle(newValue, spinnerTurn: spinnerTurn)
            if !spinnerTurn { markPictureStale() }
            controller?.windowMetadataChanged()
            RemoteBridge.shared.windowTitleChanged(self)
        }
    }

    /// The title from its first letter or digit: what stands before it
    /// (Claude's spinner, "✳" once it rests) turns on its own.
    nonisolated static func titleWords(_ title: String) -> Substring {
        title.drop { !$0.isLetter && !$0.isNumber }
    }

    var titleSearchQuery: String {
        get { titlebar.searchQuery }
        set { titlebar.searchQuery = newValue }
    }
    var isSearchResult = false {
        didSet { if isSearchResult != oldValue { refreshOpacity() } }
    }
    /// How strongly the window is drawn (locked, offline): its chrome's alpha.
    var dimmedTo: CGFloat { chrome.alphaValue }

    func refreshOpacity() {
        let lockedOpacity = LockedWindowAppearance.opacity()
        let dim = isLocked ? (isSearchResult ? max(0.85, lockedOpacity) : lockedOpacity)
                           : (isOfflineMirror ? (isNoteMirror ? 0.8 : 0.55) : 1)
        // The chrome dims, not the window: the chip saying why stays readable.
        chrome.alphaValue = dim < 1 ? Wallpaper.strength(dim) : 1
        let shadow = shadowStyle()
        layer?.removeAnimation(forKey: "shadowOpacity")
        layer?.shadowOpacity = shadow.opacity
        layer?.shadowRadius = shadow.radius
        let text = statusText
        if statusChip.text != (text ?? "") {
            dropMotionPicture()
            markPictureStale()
        }
        let connectionStatus = isOfflineMirror
        // On a light ground the pale window is denser, and so are the words on it.
        let quiet: CGFloat = Wallpaper.isLight ? 0.62 : 0.3
        statusChip.setAppearance(background: Palette.gray(connectionStatus ? 0.16 : 1,
                                                          alpha: connectionStatus ? 1 : 0.05),
                                 text: Palette.ink.withAlphaComponent(connectionStatus ? 0.95 : quiet))
        codexChip.setAppearance(background: Palette.ink.withAlphaComponent(0.05), text: Palette.ink.withAlphaComponent(quiet))
        statusChip.text = text ?? ""
        statusChip.isHidden = text == nil
        codexChip.text = "Codex"
        codexChip.isHidden = !isLocked || !isCodexWindow
        needsLayout = true
        updateRasterization()
    }

    static let minSize = NSSize(width: 340, height: 220)
    /// Resize grips hold a size on screen, not in the world: 6 world points
    /// were ~4 px at the usual zoom and notes needed a pixel hunt (0.4.70).
    private var gripZoom: CGFloat { max(0.05, controller?.scrollView.magnification ?? 1) }
    private var edgeGrip: CGFloat { min(max(6, 10 / gripZoom), 60) }
    private var cornerGrip: CGFloat { min(max(18, 22 / gripZoom), 120) }
    /// Left and top grips (0.4.91) are narrower: the left one borders the
    /// first terminal column and the close dot, the top one lives inside the
    /// titlebar, which still has to move the window.
    private var sideGrip: CGFloat { min(max(4, 6 / gripZoom), 36) }
    private var topGrip: CGFloat { min(sideGrip, Theme.titlebarHeight / 4) }

    /// Every window frame arriving from outside the UI (IPC, a saved session,
    /// a remote peer) passes through here. Unchecked numbers reach layout
    /// otherwise: a height below the titlebar makes the terminal's rows
    /// negative (UInt16 trap), a 1e12-wide layer aborts in CoreAnimation, and
    /// NaN poisons every rect it touches.
    static func sanitizedFrame(_ f: NSRect, kind: PaneKind? = nil) -> NSRect {
        func fin(_ v: CGFloat, _ fallback: CGFloat) -> CGFloat { v.isFinite ? v : fallback }
        let maxSide: CGFloat = 50_000
        let minimum = minSize
        let w = min(maxSide, max(minimum.width, fin(f.width, minimum.width))).rounded()
        let h = min(maxSide, max(minimum.height, fin(f.height, minimum.height))).rounded()
        let world = CanvasViewController.worldSize
        let x = min(world - w, max(0, fin(f.origin.x, world / 2))).rounded()
        let y = min(world - h, max(0, fin(f.origin.y, world / 2))).rounded()
        return NSRect(x: x, y: y, width: w, height: h)
    }

    init(id: String = UUID().uuidString, kind: PaneKind, contentPane: NSView & CanvasPane, frame: NSRect) {
        self.id = id
        self.kind = kind
        self.contentPane = contentPane
        super.init(frame: Self.sanitizedFrame(frame, kind: kind))

        wantsLayer = true
        layer?.masksToBounds = false
        layer?.shadowColor = Palette.shade.cgColor
        layer?.shadowOpacity = 0.55
        // A docked window's border is the theme's accent, kept in the layer: a new theme repaints it.
        NotificationCenter.default.addObserver(self, selector: #selector(colorThemeChanged),
                                               name: .qeeplColorThemeChanged, object: nil)
        layer?.shadowRadius = 14
        layer?.shadowOffset = CGSize(width: 0, height: -7)

        chrome.wantsLayer = true
        let paneBackground: NSColor
        switch kind {
        case .terminal, .remote: paneBackground = Self.terminalLook(of: contentPane).background
        case .note: paneBackground = Theme.noteColor(nil).background
        }
        chrome.layer?.backgroundColor = paneBackground.cgColor
        chrome.layer?.cornerRadius = Theme.windowCornerRadius
        chrome.layer?.cornerCurve = .continuous
        chrome.layer?.masksToBounds = true
        // Terminals and notes have no frame of their own (only red when they wait, or a selection), from the
        // first moment: a mirror made after a restart kept this 1 pt line until its chrome was refreshed (08.12).
        chrome.layer?.borderWidth = kind == .note || kind == .terminal || kind == .remote ? 0 : 1
        chrome.layer?.borderColor = (kind == .terminal || kind == .remote ? Self.terminalLook(of: contentPane).borderInactive
                                     : Theme.borderInactive).cgColor
        addSubview(chrome)

        titlebar.windowView = self
        switch kind {
        case .terminal, .remote:
            // Like a note (0.4.87): the titlebar is the terminal itself, no
            // icon, the title a quiet hint; the border still shows focus.
            titlebar.showsIcon = false
            paintTerminalTitlebar(Self.terminalLook(of: contentPane))
        case .note:
            titlebar.showsIcon = false
            let c = Theme.noteColor(nil)
            titlebar.layer?.backgroundColor = c.background.cgColor
            titlebar.textColor = c.text.withAlphaComponent(0.38)
            // How much the note weighs, against the size Qeepl takes (0.4.146).
            if let pane = contentPane as? NotePane {
                titlebar.noteBytes = pane.text.utf8.count
                pane.onSizeChange = { [weak self] bytes in self?.titlebar.noteBytes = bytes }
            }
        }
        chrome.addSubview(titlebar)
        chrome.addSubview(contentPane)
        statusChip.isHidden = true
        addSubview(statusChip)
        codexChip.isHidden = true
        addSubview(codexChip)

        // Files dragged onto a terminal paste their paths into its input
        // (Terminal.app style); onto a mirror they go to the other Mac.
        if kind == .terminal || kind == .remote {
            registerForDraggedTypes([.fileURL])
        }
        if let pane = contentPane as? TerminalPane {
            pane.onLookChange = { [weak self] in self?.applyTerminalLook() }
        } else if let pane = contentPane as? RemoteTerminalPane {
            pane.onLookChange = { [weak self] in self?.applyTerminalLook() }
        }

        layoutChrome()
    }

    // MARK: - Light or dark terminal (0.4.94)

    /// The look of a terminal or mirror pane; anything else counts as dark.
    static func terminalLook(of pane: NSView) -> TerminalLook {
        let light = (pane as? TerminalPane)?.isLight ?? (pane as? RemoteTerminalPane)?.isLight ?? false
        return TerminalLook.of(light: light)
    }

    var terminalLook: TerminalLook { Self.terminalLook(of: contentPane) }

    /// The title as drawn in the titlebar (tests).
    var shownTitle: NSAttributedString { titlebar.highlightedTitle }

    /// What the chrome paints right now (tests).
    var chromeColors: (background: CGColor?, border: CGColor?, titlebar: CGColor?, title: NSColor) {
        (chrome.layer?.backgroundColor, chrome.layer?.borderColor, titlebar.layer?.backgroundColor, titlebar.textColor)
    }

    private func paintTerminalTitlebar(_ look: TerminalLook) {
        titlebar.layer?.backgroundColor = look.background.cgColor
        titlebar.textColor = look.titleText
        titlebar.setBadgeColors(text: look.badgeText, background: look.badgeBackground)
    }

    /// Repaints the chrome after the pane switched between light and dark.
    func applyTerminalLook() {
        guard kind == .terminal || kind == .remote else { return }
        let look = terminalLook
        chrome.layer?.backgroundColor = look.background.cgColor
        paintTerminalTitlebar(look)
        refreshChrome()
        refreshStillAfterLookChange()
    }

    // MARK: - File drop into a terminal

    var acceptsFileDrop: Bool {
        (kind == .terminal || kind == .remote) && !isLocked && !isOfflineMirror
            && (contentPane as? TerminalPane)?.isFrozen != true
    }

    override func draggingEntered(_ sender: NSDraggingInfo) -> NSDragOperation {
        guard acceptsFileDrop,
              sender.draggingPasteboard.canReadObject(forClasses: [NSURL.self]) else { return [] }
        setDropHighlight(true)
        return .copy
    }

    override func draggingExited(_ sender: NSDraggingInfo?) {
        setDropHighlight(false)
    }

    override func draggingEnded(_ sender: NSDraggingInfo) {
        setDropHighlight(false)
    }

    override func performDragOperation(_ sender: NSDraggingInfo) -> Bool {
        setDropHighlight(false)
        guard acceptsFileDrop else { return false }
        let urls = (sender.draggingPasteboard.readObjects(forClasses: [NSURL.self],
                                                          options: [.urlReadingFileURLsOnly: true]) as? [URL]) ?? []
        guard !urls.isEmpty else { return false }
        if kind == .remote { return RemoteClient.shared.sendFiles(urls, to: self) }
        guard let pane = contentPane as? TerminalPane else { return false }
        pane.send(text: urls.map { TerminalPane.shellQuote($0.path) }.joined(separator: " ") + " ")
        controller?.activateWindow(self, raise: true, focus: true)
        Log.info("window", "terminal \(id.prefix(8)) file drop: \(urls.count) path(s)")
        Telemetry.shared.track("file_drop_terminal", ["count": urls.count])
        return true
    }

    /// Bright accent border while a file drag hovers the terminal, so it is
    /// obvious which window takes the drop.
    private func setDropHighlight(_ on: Bool) {
        if on {
            chrome.layer?.borderWidth = 2
            chrome.layer?.borderColor = (terminalLook.isLight ? terminalLook.borderActive : Theme.accent).cgColor
        } else {
            refreshChrome()
        }
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) is not supported") }

    override func layout() {
        super.layout()
        layoutChrome()
    }

    override var frame: NSRect {
        get { super.frame }
        set {
            let previous = super.frame
            super.frame = newValue
            if frame.size != previous.size { layoutChrome() }
            if frame != previous {
                controller?.canvasWindowFrameDidChange(self)
                // Metal sits on whole screen pixels; a new place moves them (0.4.355).
                (liveTerminal as? PaneTerminalView)?.matchCanvasZoomSoon()
            }
        }
    }

    /// Claude's model, context and limits while Claude runs in this
    /// terminal, here or on the other Mac. Claude draws the line itself, in
    /// the terminal (0.4.208); Qeepl only keeps the numbers.
    var claudeStatus: ClaudeStatus?

    private func layoutChrome() {
        chrome.frame = bounds
        if !statusChip.isHidden {
            // After the close dot, in the title bar.
            let w = min(max(statusChip.chipWidth, 44), max(44, bounds.width - 60))
            statusChip.frame = NSRect(x: 26, y: ((Theme.titlebarHeight - 18) / 2).rounded(), width: w, height: 18)
        }
        if !codexChip.isHidden {
            let x = statusChip.isHidden ? 26 : statusChip.frame.maxX + 4
            codexChip.frame = NSRect(x: x, y: ((Theme.titlebarHeight - 18) / 2).rounded(), width: max(codexChip.chipWidth, 44), height: 18)
        }
        titlebar.frame = NSRect(x: 0, y: 0, width: bounds.width, height: Theme.titlebarHeight)
        contentPane.frame = NSRect(x: 0, y: Theme.titlebarHeight,
                                   width: bounds.width,
                                   height: max(0, bounds.height - Theme.titlebarHeight))
        layer?.shadowPath = CGPath(roundedRect: bounds,
                                   cornerWidth: Theme.windowCornerRadius,
                                   cornerHeight: Theme.windowCornerRadius, transform: nil)
    }

    // MARK: - Focus / visual state

    var focusTarget: NSView { contentPane.focusTarget }

    /// Commands the agent here runs out of sight (`JobWatch`).
    /// What this window and everything running in it take (0.4.118).
    var memoryBytes: UInt64? {
        didSet { if memoryBytes != oldValue { titlebar.memoryBytes = memoryBytes } }
    }

    /// The last time the person activated or typed into this window: a
    /// terminal untouched for hours locks itself (0.4.118).
    var lastUsedAt = Date()

    /// The header in the canvas window's coordinates (the bench's pointer path).
    var headerInWindow: NSRect { header.convert(header.bounds, to: nil) }

    /// The program Qeepl started in this terminal, until it is up (`TerminalPane.watchStart`).
    var programStart: (phase: ProgramStart, program: String)? {
        get { titlebar.start }
        set { titlebar.start = newValue }
    }

    /// The guest who can type into this terminal, named in the header.
    var typingGuest: (name: String, color: NSColor)? {
        get { titlebar.typingGuest }
        set { titlebar.typingGuest = newValue }
    }

    /// The terminal here is waking up: the picture over it says what is
    /// awaited, and goes when this is nil (`LoadingWatch`; a mirror hears it
    /// from its Mac).
    var loading: LoadingMoment? {
        didSet {
            guard loading != oldValue else { return }
            if kind == .terminal { RemoteBridge.shared.loadingChanged(self) }
            guard let loading else { loadingView?.leave(); loadingView = nil; return }
            // A new start after a failed card gets a new cover.
            if let v = loadingView, v.failed, loading.failure == nil { v.leave(); loadingView = nil }
            if let loadingView { loadingView.moment = loading }
            // A failure is news: its card comes also after Esc and with the
            // loading screen switched off.
            else if loading.failure != nil || (oldValue == nil || oldValue?.failure != nil) && LoadingScreen.enabled {
                let v = LoadingView(loading, frame: contentPane.bounds)
                v.light = { [weak self] in
                    (self?.contentPane as? TerminalPane)?.isLight ?? (self?.contentPane as? RemoteTerminalPane)?.isLight ?? false
                }
                v.onClose = { [weak self] in self?.closeRequested() }
                loadingView = v
                markPictureStale()
            }
            // Over what came meanwhile (the simple view, the prompt ticks).
            if let v = loadingView, contentPane.subviews.last !== v { contentPane.addSubview(v, positioned: .above, relativeTo: nil) }
        }
    }
    private(set) var loadingView: LoadingView?

    /// Keys typed at a waking terminal show on its cover; Esc takes the cover away.
    /// Any key puts a failed card away: the terminal is the person's (0.4.500).
    func typedWhileLoading(_ data: ArraySlice<UInt8>) {
        guard let v = loadingView else { return }
        if v.failed {
            v.leave()
            loadingView = nil
            loading = nil
            (contentPane as? TerminalPane)?.forgetLoadingFailure()
            return
        }
        if TerminalPane.isEscape(data), !TerminalPane.isMetaPrefix(NSApp.currentEvent) { v.leave(); loadingView = nil } else if !TerminalPane.isEscape(data) { v.type(data) }
    }

    var jobsText: String? {
        get { titlebar.jobsText }
        set {
            guard newValue != titlebar.jobsText else { return }
            if newValue == nil { titlebar.jobs = [] }
            titlebar.jobsText = newValue
            // Mirrors on the other Mac show the chip too (0.4.56).
            if kind == .terminal { RemoteBridge.shared.jobsChanged(self) }
        }
    }

    /// Every command behind the chip, for its column (0.4.193).
    var jobs: [RunningJob] { titlebar.jobs }
    /// The jobs chip for `terminal-read`: hidden or not, its frame in the header.
    var jobsChipState: String {
        let chip = titlebar.jobsChip
        return (chip.isHidden ? "hidden " : "shown ") + NSStringFromRect(chip.frame)
            + (titlebar.isHiddenOrHasHiddenAncestor ? " header hidden" : "")
    }
    /// The header, for tests.
    var header: TitlebarView { titlebar }

    /// The chip's words and its commands at once: one event to the other Mac.
    func setJobs(_ list: [RunningJob], text: String?) {
        let list = text == nil ? [] : list
        guard list != titlebar.jobs || text != titlebar.jobsText else { return }
        titlebar.jobs = list
        titlebar.jobsText = text
        if kind == .terminal { RemoteBridge.shared.jobsChanged(self) }
    }

    /// A local terminal running an interactive ssh: amber like a mirror,
    /// with the server named in the host capsule (`JobWatch`, 0.4.58).
    /// Docked to another Claude terminal (TerminalLinks.swift): blue frame.
    var isLinked = false { didSet { if isLinked != oldValue { refreshChrome() } } }
    var sshHost: String? {
        didSet {
            guard sshHost != oldValue, kind == .terminal else { return }
            hostBadge = sshHost
            refreshChrome()
        }
    }

    /// Exposes the titlebar's host capsule (remote mirrors name their Mac).
    var hostBadge: String? {
        get { titlebar.badgeText }
        set { titlebar.badgeText = newValue }
    }

    /// The battery of the Mac this mirror belongs to, in its Mac chip.
    var hostBattery: MacBattery? {
        get { titlebar.battery }
        set { titlebar.battery = newValue }
    }
    /// What the Mac chip says when it opens, and the battery it draws.
    var hostWords: String { titlebar.hostWords }
    var hostChipBattery: MacBattery? { titlebar.hostChipBattery }

    /// The agent in this terminal finished (`done`) or asks something
    /// (`asking`) and waits for a human: the red chip stays up until the
    /// window is visited or the person types there. Feeds the menu bar item,
    /// the Dock badge and notifications (`ActivityCenter`, 0.4.9).
    private(set) var attention: AgentState?
    /// What Claude Code asked, for the menu and the notification.
    private(set) var agentMessage: String?
    /// State reported by Claude Code hooks; nil falls back to the output heuristic.
    private(set) var hookState: AgentState? {
        didSet {
            if hookState == .working, oldValue != .working { turnSince = Date() }
            if hookState != .working { currentTool = nil }
        }
    }
    /// The tool the agent runs now (from PreToolUse to PostToolUse) and when
    /// its turn began: what its jobs chip says while nothing else explains
    /// the working dots (`busyReason`).
    private(set) var currentTool: String?
    private(set) var turnSince: Date?
    /// A hook spoke for this terminal since the last agent session start:
    /// the burst-then-quiet guess would only add false "Done" chips.
    private(set) var hookDriven = false

    func setAttention(_ state: AgentState?, message: String? = nil) {
        let state = isLocked ? nil : state
        let message = isLocked ? nil : message
        guard state != attention || message != agentMessage else { return }
        markPictureStale()
        attention = state
        agentMessage = state == .asking ? message : nil
        titlebar.attentionText = switch state {
        case .asking: "Needs You"
        case .done: "Done"
        default: nil
        }
        if state == nil { ActivityCenter.shared.clearNotification(windowID: id) }
        refreshChrome()
        ActivityCenter.shared.attentionChanged(self, to: state, message: message)
        controller?.minimap.contentChanged()
    }

    /// Old boolean face of `attention` (bell, heuristic, focus, typing).
    var needsAttention: Bool {
        get { attention != nil }
        set {
            // A note keeps its frame while a poll in it waits (0.4.160).
            if newValue { if attention == nil { setAttention(.done) } } else if pendingPolls.isEmpty { setAttention(nil) }
        }
    }

    /// Polls in this note nobody answered yet (task texts, 0.4.160).
    var pendingPolls: Set<String> = []

    /// The person is looking at this window right now.
    var isWatched: Bool { isActiveWindow && NSApp.isActive }

    /// A Claude Code hook event (or its state forwarded from the host Mac).
    /// Turns the agent finished, as seen from its state events (a mirror
    /// has no transcript here; `partner say --wait` counts these, 0.4.130).
    var worldWorkKind: String?
    var agentTurns = 0
    /// A mirror whose host says Claude runs in it (0.4.131): its hooks may be
    /// quiet (idle), the session is still there.
    var remoteClaude = false
    /// A mirror whose host says Codex runs in it (0.4.284).
    var remoteCodex = false { didSet { if remoteCodex != oldValue { refreshOpacity() } } }

    /// Codex runs in this terminal or sleeps in it, here or on the other Mac.
    var isCodexWindow: Bool {
        if remoteCodex { return true }
        if let pane = contentPane as? TerminalPane { return pane.isCodexTerminal }
        return (contentPane as? RemoteTerminalPane)?.simple?.lastAgent == "codex"
    }

    func applyAgent(_ state: AgentState, message: String? = nil) {
        guard !isLocked else { return }
        if hookState == .working, state != .working { agentTurns += 1 }
        hookDriven = true
        switch state {
        case .working:
            hookState = .working
            if attention != nil { setAttention(nil) }
        case .done, .asking:
            hookState = nil
            if isWatched { setAttention(nil) } else { setAttention(state, message: message) }
        case .idle:
            hookState = nil
            hookDriven = false
        }
        ActivityCenter.shared.refresh()
        if kind == .terminal { RemoteBridge.shared.agentStateChanged(self, state: state, message: message) }
    }

    /// One Claude Code hook event, from `qeeplctl agent-hook` (local) or from
    /// the OSC 1337 `QeeplAgent` sequence a server's hook prints (ssh).
    func applyHookEvent(event: String, tool: String, type: String, message: String?) {
        if event == "PreToolUse" { worldWorkKind = WorldSnapshot.workKind(tool: tool) }
        switch event {
        case "PreToolUse": currentTool = tool.isEmpty ? nil : tool
        case "PostToolUse", "UserPromptSubmit", "Stop", "StopFailure", "SessionEnd": currentTool = nil
        default: break
        }
        if ["UserPromptSubmit", "Stop", "StopFailure", "SessionEnd"].contains(event) { worldWorkKind = nil }
        switch event {
        case "UserPromptSubmit", "PostToolUse":
            applyAgent(.working)
        case "PreToolUse":
            switch tool {
            case "AskUserQuestion": applyAgent(.asking, message: L("Asks a question"))
            case "ExitPlanMode": applyAgent(.asking, message: L("Plan ready for review"))
            default: applyAgent(.working)
            }
        case "Stop", "StopFailure":
            // StopFailure: the turn died on an API error, usage limit
            // included. Without it the window stayed blue "working" (0.4.61).
            applyAgent(.done)
        case "Notification":
            // The "idle for a minute" nudge only repeats the finished turn.
            if type == "idle_prompt" || (message ?? "").contains("waiting for your input") { return }
            applyAgent(.asking, message: message)
        case "SessionEnd":
            applyAgent(.idle)
        default:
            break
        }
    }

    /// The agent's own report (OSC 7501, 0.4.204): the same states the hooks
    /// give, and for Codex and an agent over ssh the only ones there are.
    func applyProgramStatus(state: String, kind: String?, message: String?) {
        switch state {
        case "working":
            // Claude goes on saying "working" after its turn while a command
            // it left running lives ("1 shell still running"): a watcher of a
            // note kept a window's dots running for hours (19.12). The command
            // has its own chip; the turn is over.
            if Self.onlyCommandsLeft(message) {
                if hookState == .working { applyAgent(.done) }
            } else {
                applyAgent(.working)
            }
        case "blocked":
            let text: String
            switch kind {
            case "permission": text = L("Needs your permission")
            case "question": text = L("Asks a question")
            case "auth": text = L("Needs you to sign in")
            default: text = L("Waiting for you")
            }
            applyAgent(.asking, message: message.flatMap { $0.isEmpty ? nil : $0 } ?? text)
        case "done", "error":
            applyAgent(.done)
        case "idle":
            // A turn that ends in idle rather than done still ended.
            if hookState == .working { applyAgent(.done) }
        case "clear":
            // Claude clears its state once its window is looked at, and goes
            // on running: taking that for its end turned the burst-then-quiet
            // guess back on, and its status line's next redraw raised "Done"
            // some seconds after every click (30.11, Question Hepler). Only an
            // agent that left gives up its hooks.
            guard hookDriven else { break }
            if agentRuns() {
                Log.info("activity", "\(id.prefix(8)) agent cleared its state, still running")
            } else {
                applyAgent(.idle)
            }
        default:
            break
        }
    }

    /// "1 shell still running", "2 shells still running", "1 monitor still
    /// running": nothing but commands is left of Claude's turn. Its agents and
    /// workflows work on for it and are not meant here.
    static func onlyCommandsLeft(_ message: String?) -> Bool {
        let tail = " still running"
        guard let message, message.hasSuffix(tail) else { return false }
        let left = message.dropLast(tail.count).replacingOccurrences(of: " and ", with: ", ").components(separatedBy: ", ")
        return left.allSatisfy { $0.range(of: #"^\d+ (.* )?(shell|monitor)s?$"#, options: .regularExpression) != nil }
    }

    /// Claude or Codex still runs in this terminal (a mirror: as its host said).
    func agentRuns() -> Bool {
        if let pane = contentPane as? TerminalPane { return pane.runsClaude || pane.runsCodex || pane.runsAgy }
        return remoteClaude || remoteCodex
    }

    /// A mirror whose host terminal is run by Claude hooks (snapshot flag):
    /// the burst-then-quiet guess stays off from the first byte.
    func markHookDriven() { hookDriven = true }

    /// Why the window counts as working, in words, for its jobs chip when
    /// nothing else there says so: no working dots without a named chip
    /// (10.12, three dots and no chip on Qeepl Helper).
    var busyReason: RunningJob? {
        guard kind == .terminal, agentState == .working else { return nil }
        let agent = isCodexWindow ? "Codex" : "Claude"
        guard hookState == .working else { return RunningJob(command: L("Output is coming in"), since: nil, words: true) }
        guard let tool = currentTool else { return RunningJob(command: L("%@ is answering", agent), since: turnSince, words: true) }
        return RunningJob(command: L("%@ runs %@", agent, Self.toolWords(tool)), since: turnSince, words: true)
    }

    /// A tool as a person reads it: "mcp__qeepl__qeepl_task_update" is
    /// "qeepl_task_update".
    static func toolWords(_ tool: String) -> String {
        guard tool.hasPrefix("mcp__"), let last = tool.components(separatedBy: "__").last, !last.isEmpty else { return tool }
        return last
    }

    /// What the menu bar counts this window as.
    var agentState: AgentState {
        if isLocked { return .idle }
        if let attention { return attention }
        if hookState == .working { return .working }
        if hookDriven { return .idle }
        if let t = contentPane as? TerminalPane, t.isStreaming { return .working }
        if let m = contentPane as? RemoteTerminalPane, m.isStreaming { return .working }
        return .idle
    }

    /// `agentState` without the guess by output: what the agent itself said,
    /// by its hooks or in its output. The other Mac gets this one (19.12).
    var toldAgentState: AgentState {
        hookDriven || attention != nil ? agentState : .idle
    }

    /// A mirror made from its host's snapshot takes what the agent there does
    /// now. Only what the agent said counts (`hooked`): a host before 0.4.466
    /// sent its guess by output too, and a Mac just woken redraws every
    /// terminal, so its idle agents came here as working, with no event ever
    /// to end it (19.12). Done is not raised again: the person may have seen
    /// it before the reconnect.
    func takeHostAgent(_ info: [String: Any]) {
        guard info["hooked"] as? Bool == true, let raw = info["agent"] as? String, let state = AgentState(rawValue: raw),
              state == .working || state == .asking else { return }
        applyAgent(state)
    }

    /// Repaints a note window's chrome when its card color changes: the
    /// titlebar goes a step lighter than the card, like the warm default.
    func applyNoteTint(background: NSColor, text: NSColor) {
        guard kind == .note else { return }
        chrome.layer?.backgroundColor = background.cgColor
        // One solid card (0.4.78): the titlebar is the card itself, its
        // title a quiet hint; the red dot still closes it.
        titlebar.layer?.backgroundColor = background.cgColor
        titlebar.textColor = text.withAlphaComponent(0.38)
    }

    /// Locked (see `CanvasViewController.setLocked`): faded, and invisible
    /// to the mouse; the canvas event monitor unlocks it on right-click.
    var isLocked = false {
        didSet {
            guard isLocked != oldValue else { return }
            if isLocked {
                hookState = nil
                hookDriven = false
                setAttention(nil)
            }
            refreshOpacity()
            refreshRenderSleep()
            window?.invalidateCursorRects(for: self)
            // The seam shows who of a docked pair sleeps (0.4.175).
            if isDocked { controller?.linkLayer.refresh() }
        }
    }

    /// Part of the multi-selection (Cmd+A, group drags). Selection shares the
    /// active border so the group reads at a glance; focus stays with the one
    /// active window.
    var isSelected = false {
        didSet { if isSelected != oldValue { refreshChrome() } }
    }

    func setActive(_ active: Bool) {
        guard active != isActiveWindow else { return }
        isActiveWindow = active
        refreshChrome()
        refreshRenderSleep()
    }

    /// The connection behind this mirror dropped: the window stays on the
    /// canvas (the layout survives a host reboot) but goes gray and dim
    /// until the reconnect replaces it.
    /// A note that lives on the other Mac (0.4.125, `NoteSync`): never
    /// saved here, its edits go to that Mac.
    var isNoteMirror = false { didSet { if isNoteMirror != oldValue { refreshChrome() } } }

    /// Shown here, owned by the other Mac: terminal and note mirrors
    /// (browsers and VS Code are gone since 0.4.198).
    var isMirror: Bool { kind == .remote || isNoteMirror }
    /// When the other Mac last sent this note copy whole (a reconnect or a
    /// restart there): its spinners settle in the minute after.
    var mirrorResyncedAt: Date?

    /// The chip that says why this window is dimmed (0.4.146).
    var mirrorLoading = false
    var mirrorUnavailableSince: Date?

    var statusText: String? {
        if isOfflineMirror {
            let host = hostBadge ?? L("the other Mac")
            if mirrorLoading { return L("Loading from %@…", host) }
            if let since = mirrorUnavailableSince {
                let clock = DateFormatter.localizedString(from: since, dateStyle: .none, timeStyle: .short)
                return L("%@ unavailable since %@", host, clock)
            }
            return L("No connection to %@", host)
        }
        return isLocked ? L("Asleep") : nil
    }

    var isOfflineMirror = false {
        didSet {
            guard isOfflineMirror != oldValue else { return }
            if isOfflineMirror {
                mirrorUnavailableSince = mirrorUnavailableSince ?? Date()
                // Nobody would tell it that the program is up.
                loading = nil
            } else {
                mirrorUnavailableSince = nil
                mirrorLoading = false
            }
            refreshOpacity()
            refreshChrome()
            // Waiting for its Mac looks asleep on the seam too (0.4.181).
            if isDocked { controller?.linkLayer.refresh() }
        }
    }

    /// The seam of a docked pair draws this window asleep (moon, dashed
    /// rail): locked, or a window of the other Mac waiting for it to come
    /// back from a restart or a lost connection (0.4.181).
    var seamSleeps: Bool { isLocked || isOfflineMirror }

    /// In a docked pair, by the flag or by the pairs themselves: a mirror
    /// made anew after a reconnect may not have the flag yet.
    var isDocked: Bool { isLinked || controller?.allLinks.contains(where: { $0.has(id) }) == true }

    @objc private func colorThemeChanged() { refreshChrome() }

    private func refreshChrome() {
        // Focus, lock and dock show on the minimap too.
        controller?.minimap.contentChanged()
        let highlighted = isActiveWindow || isSelected
        titlebar.focused = isActiveWindow
        // Terminals draw their light or dark look's border (0.4.94). A window of the other Mac looks like this
        // Mac's own (0.4.387): its amber line meant nothing to the person, the battery chip says whose it is.
        let look = (kind == .terminal || kind == .remote) ? terminalLook : TerminalLook.dark
        var border = (highlighted && !isOfflineMirror ? look.borderActive : look.borderInactive).cgColor
        if isLinked { border = LinkLayerView.blue.withAlphaComponent(highlighted ? 1 : 0.7).cgColor }
        // Done / Needs You: a red frame, so a finished terminal is visible
        // from across the canvas, not only by its titlebar chip.
        let flagged = attention != nil && !isOfflineMirror
        if flagged { border = Theme.attentionBackground.cgColor }
        titlebar.flagged = flagged && (kind == .terminal || kind == .remote)
        chrome.layer?.borderWidth = flagged ? 2 : 1
        // Notes are one solid card, no outline (0.4.78); only a selection
        // (select tool) still draws one.
        if kind == .note, !flagged { chrome.layer?.borderWidth = isSelected ? 1 : 0 }
        // Terminals have no frame (0.4.247): only the red one when it waits
        // for the person; a selection still shows.
        if kind == .terminal || kind == .remote, !flagged { chrome.layer?.borderWidth = isSelected ? 1 : 0 }
        let (shadowRadius, shadowOpacity) = shadowStyle()

        animateLayer(chrome.layer, keyPath: "borderColor", to: border, duration: 0.18)
        chrome.layer?.borderColor = border
        animateLayer(layer, keyPath: "shadowRadius", to: shadowRadius, duration: 0.22)
        layer?.shadowRadius = shadowRadius
        animateLayer(layer, keyPath: "shadowOpacity", to: shadowOpacity, duration: 0.22)
        layer?.shadowOpacity = shadowOpacity
    }

    private func animateLayer(_ layer: CALayer?, keyPath: String, to value: Any, duration: CFTimeInterval) {
        guard let layer else { return }
        let animation = CABasicAnimation(keyPath: keyPath)
        animation.fromValue = layer.presentation()?.value(forKeyPath: keyPath) ?? layer.value(forKeyPath: keyPath)
        animation.toValue = value
        animation.duration = duration
        animation.timingFunction = CAMediaTimingFunction(name: .easeOut)
        layer.add(animation, forKey: "qeepl." + keyPath)
    }

    // MARK: - Appear / disappear

    /// White flash over the whole window, like the system screenshot: confirms
    /// ⌘⇧C copied this window (0.4.53). A sublayer on top, gone after the fade.
    func flashCapture() {
        guard let layer else { return }
        let flash = CALayer()
        flash.frame = layer.bounds
        flash.cornerRadius = Theme.windowCornerRadius
        flash.backgroundColor = Palette.ink.cgColor
        flash.opacity = 0
        flash.zPosition = 1_000
        layer.addSublayer(flash)
        let fade = CAKeyframeAnimation(keyPath: "opacity")
        fade.values = [0, 0.85, 0]
        fade.keyTimes = [0, 0.12, 1]
        fade.duration = 0.45
        fade.timingFunctions = [CAMediaTimingFunction(name: .easeOut), CAMediaTimingFunction(name: .easeIn)]
        CATransaction.begin()
        CATransaction.setCompletionBlock { flash.removeFromSuperlayer() }
        flash.add(fade, forKey: "qeepl.capture")
        CATransaction.commit()
    }

    func animateIn() {
        guard let layer else { return }
        let from = Self.scaleAboutCenter(0.9, size: bounds.size)
        let spring = CASpringAnimation(keyPath: "transform")
        spring.fromValue = from
        spring.toValue = CATransform3DIdentity
        spring.mass = 1
        spring.stiffness = 340
        spring.damping = 27
        spring.duration = spring.settlingDuration
        let fade = CABasicAnimation(keyPath: "opacity")
        fade.fromValue = 0
        fade.toValue = 1
        fade.duration = 0.2
        layer.add(spring, forKey: "qeepl.in.transform")
        layer.add(fade, forKey: "qeepl.in.opacity")
    }

    func animateOut(completion: @escaping () -> Void) {
        guard let layer else { completion(); return }
        CATransaction.begin()
        CATransaction.setCompletionBlock(completion)
        let shrink = CABasicAnimation(keyPath: "transform")
        shrink.toValue = Self.scaleAboutCenter(0.94, size: bounds.size)
        shrink.duration = 0.16
        shrink.timingFunction = CAMediaTimingFunction(name: .easeIn)
        shrink.fillMode = .forwards
        shrink.isRemovedOnCompletion = false
        let fade = CABasicAnimation(keyPath: "opacity")
        fade.toValue = 0
        fade.duration = 0.16
        fade.fillMode = .forwards
        fade.isRemovedOnCompletion = false
        layer.add(shrink, forKey: "qeepl.out.transform")
        layer.add(fade, forKey: "qeepl.out.opacity")
        CATransaction.commit()
    }

    static func scaleAboutCenter(_ scale: CGFloat, size: NSSize) -> CATransform3D {
        var transform = CATransform3DMakeTranslation(size.width * (1 - scale) / 2,
                                                     size.height * (1 - scale) / 2, 0)
        transform = CATransform3DScale(transform, scale, scale, 1)
        return transform
    }

    // MARK: - Dragging (from the title bar) and resizing (edges)

    private enum DragMode {
        case move(grab: NSPoint, start: NSRect)
        case resize(edges: ResizeEdges, anchor: NSRect)
    }

    private struct ResizeEdges: OptionSet {
        let rawValue: Int
        static let right = ResizeEdges(rawValue: 1)
        static let bottom = ResizeEdges(rawValue: 2)
        static let left = ResizeEdges(rawValue: 4)
        static let top = ResizeEdges(rawValue: 8)
    }

    private var dragMode: DragMode?
    /// Moved or resized by the mouse right now: not pushed aside mid-drag.
    var isBeingDragged: Bool { dragMode != nil }
    /// The other Mac is dragging this window (or its mirror) right now:
    /// its frames come marked `drag` until the drop (0.4.160). Nothing gives
    /// way to a window still in the hand; a stale mark lapses after 30 s.
    var remoteDragAt: Date?
    var isRemotelyDragged: Bool { remoteDragAt.map { Date().timeIntervalSince($0) < 30 } ?? false }
    /// Reads the `drag` mark of a frame from the other Mac.
    func noteRemoteDrag(_ msg: [String: Any]) {
        remoteDragAt = (msg["drag"] as? Bool) == true ? Date() : nil
    }
    /// Last move that came from the other Mac (its person drags the mirror):
    /// the overlap check waits until such a drag goes quiet (0.4.140).
    var remoteMovedAt: Date?

    var isBeingMoved: Bool { if case .move = dragMode { return true } else { return false } }

    func beginMove(with event: NSEvent) {
        guard let superview else { return }
        lastDragPoint = nil
        let p = superview.convert(event.locationInWindow, from: nil)
        dragMode = .move(grab: NSPoint(x: p.x - frame.minX, y: p.y - frame.minY), start: frame)
        controller?.beginGroupDrag(self)
        controller?.liftWindowForDrag(self)
        controller?.watchDrag(self)
        setDragShadow(lifted: true)
        NSCursor.closedHand.set()
    }

    /// The close dot, a little padded: it beats the grips around it.
    var closeDotRect: NSRect {
        let dot = titlebar.closeButtonFrame
        // Not laid out yet: nothing to step aside for.
        guard !dot.isEmpty else { return .zero }
        return titlebar.convert(dot, to: self).insetBy(dx: -3, dy: -3)
    }

    /// All four sides and corners since 0.4.91 (right and bottom only before).
    private func resizeEdges(at local: NSPoint) -> ResizeEdges {
        // Mirrors resize too (0.3.15): the frame change ships to the host,
        // which resizes the real window, so both grids stay in step.
        if closeDotRect.contains(local) { return [] }
        // A terminal's prompt ticks stand on its scroller, inside the right
        // grip: on a tick the click is the tick's.
        if let marks = (contentPane as? TerminalPane)?.promptMarks ?? (contentPane as? RemoteTerminalPane)?.promptMarks,
           marks.claims(marks.convert(local, from: self)) { return [] }
        let w = bounds.width, h = bounds.height, c = cornerGrip
        let nearLeft = local.x <= sideGrip
        let nearRight = local.x >= w - edgeGrip
        let nearTop = local.y <= topGrip
        let nearBottom = local.y >= h - edgeGrip
        // Bottom corners are squares; the top ones run along both edges.
        if local.x >= w - c && local.y >= h - c { return [.right, .bottom] }
        if local.x <= c && local.y >= h - c { return [.left, .bottom] }
        if (nearTop && local.x <= c) || (nearLeft && local.y <= c) { return [.left, .top] }
        if (nearTop && local.x >= w - c) || (nearRight && local.y <= c) { return [.right, .top] }
        var edges: ResizeEdges = []
        if nearLeft { edges.insert(.left) }
        if nearRight { edges.insert(.right) }
        if nearTop { edges.insert(.top) }
        if nearBottom { edges.insert(.bottom) }
        return edges
    }

    /// Option and a press on a sleeping window (30.11, Kostya: close and
    /// resize it too, not only move it): the close dot closes it, an edge
    /// resizes it, anywhere else carries it. True when a drag follows.
    func optionPressWhileAsleep(with event: NSEvent) -> Bool {
        let local = convert(event.locationInWindow, from: nil)
        if closeDotRect.contains(local) {
            closeRequested()
            return false
        }
        let edges = resizeEdges(at: local)
        if !edges.isEmpty {
            dragMode = .resize(edges: edges, anchor: frame)
            controller?.beginLayoutStep()
            controller?.watchDrag(self)
        } else {
            beginMove(with: event)
        }
        return true
    }

    override func mouseDown(with event: NSEvent) {
        let local = convert(event.locationInWindow, from: nil)
        let edges = resizeEdges(at: local)
        if !edges.isEmpty {
            dragMode = .resize(edges: edges, anchor: frame)
            controller?.beginLayoutStep()
            controller?.watchDrag(self)
            return
        }
        // Select tool: the whole window is a drag handle, Figma-style.
        if controller?.tool == .select {
            beginMove(with: event)
            return
        }
        // Nothing in the window took the press (an empty part of its
        // content). It stops here: passed on, the canvas took it as a press
        // on itself, put the keyboard away and went along with the mouse.
    }

    /// The same for the right button: the canvas's card came up over a
    /// terminal with an empty conversation, and there was no way to lock it
    /// (14.12). The card of what the window holds instead.
    override func rightMouseDown(with event: NSEvent) {
        showCard(for: event)
    }

    override func rightMouseUp(with event: NSEvent) {}

    override func mouseDragged(with event: NSEvent) {
        guard superview != nil else { return }
        switch dragMode {
        case .move(let grab, let start):
            lastDragPoint = event.locationInWindow
            carry(to: event.locationInWindow, grab: grab, start: start)
            // At the edge of the screen the canvas comes along (0.4.161).
            controller?.edgePan(windowPoint: event.locationInWindow, carrying: self)
        case .resize(let edges, let anchor):
            resizeDrag(to: event, edges: edges, anchor: anchor)
        case nil:
            break
        }
    }

    /// The pointer of the move, in window coordinates (for the edge pan).
    private(set) var lastDragPoint: NSPoint?

    /// The camera moved under the window in the hand: it stays under the pointer.
    func followPointerAfterPan() {
        guard case .move(let grab, let start) = dragMode, let p = lastDragPoint else { return }
        carry(to: p, grab: grab, start: start)
    }

    /// When the drop may be planned again for its preview: at most a fifth
    /// of the time goes into it, however slow the Mac is.
    private var nextPreviewAt: CFTimeInterval = 0

    private func previewDrop(from start: NSRect) {
        let began = CACurrentMediaTime()
        guard began >= nextPreviewAt else { return }
        controller?.showGridFeedback(for: self, own: start, resizing: false)
        let end = CACurrentMediaTime()
        nextPreviewAt = end - began > 0.004 ? end + (end - began) * 4 : 0
    }

    private func carry(to windowPoint: NSPoint, grab: NSPoint, start: NSRect) {
        guard let superview else { return }
        do {
            // Free while dragging; the drop settles into a cell (CanvasGrid).
            let p = superview.convert(windowPoint, from: nil)
            var f = frame
            f.origin = NSPoint(x: (p.x - grab.x).rounded(), y: (p.y - grab.y).rounded())
            // Through the frame setter, not setFrameOrigin: AppKit's
            // setFrameOrigin bypasses the didSet that feeds remote sync.
            let delta = NSPoint(x: f.minX - frame.minX, y: f.minY - frame.minY)
            frame = f
            if isSelected, delta != .zero {
                controller?.moveOtherSelected(by: delta, excluding: self)
            } else if delta != .zero {
                controller?.moveDragGroup(by: delta)
            }
            previewDrop(from: start)
            // No windowMetadataChanged here: one closure + debounce re-arm
            // per drag frame bought nothing: mouseUp saves the final frame.
        }
    }

    private func resizeDrag(to event: NSEvent, edges: ResizeEdges, anchor: NSRect) {
        guard let superview else { return }
        do {
            let p = superview.convert(event.locationInWindow, from: nil)
            var f = anchor
            if edges.contains(.right) {
                f.size.width = max(Self.minSize.width, (p.x - anchor.minX).rounded())
            }
            if edges.contains(.left) {
                // The right edge stays where it was.
                let x = min(p.x.rounded(), anchor.maxX - Self.minSize.width)
                f.origin.x = x
                f.size.width = anchor.maxX - x
            }
            if edges.contains(.bottom) {
                f.size.height = max(Self.minSize.height, (p.y - anchor.minY).rounded())
            }
            if edges.contains(.top) {
                let y = min(p.y.rounded(), anchor.maxY - Self.minSize.height)
                f.origin.y = y
                f.size.height = anchor.maxY - y
            }
            // Whole cells only. Windows in the way stay put, their cells go
            // orange, and the release moves them to free cells (as WGrid).
            if let controller {
                f = controller.gridResizeFrame(f, anchor: anchor,
                    fromLeft: edges.contains(.left), fromTop: edges.contains(.top),
                    minimum: (1, 1))
                // A dock holds the size (0.4.328): the window stops at the
                // smallest size that keeps it, the knob in the way goes red.
                let held = controller.dockHeldResize(self, anchor: anchor, proposed: f,
                    fromLeft: edges.contains(.left), fromTop: edges.contains(.top))
                f = held.frame
                controller.showDocksHolding(held.held, fromPointer: true)
            }
            controller?.showGridFeedback(for: self, own: anchor, resizing: true)
            guard f != frame else { return }
            frame = f
        }
    }

    /// The window closes under the hand (0.4.160): its mouseUp never comes,
    /// and the cell outlines of the drag stayed on the canvas.
    func cancelDrag() {
        guard dragMode != nil else { return }
        if case .move = dragMode { setDragShadow(lifted: false) }
        dragMode = nil
        controller?.clearGridFeedback()
        controller?.dragFinished()
    }

    /// The drag ends with every window where it was taken: Esc, or a
    /// mouse-up that never came.
    func putBackDrag() {
        guard dragMode != nil else { return }
        if case .move = dragMode { setDragShadow(lifted: false) }
        dragMode = nil
        controller?.putBackWindows(of: self)
        controller?.clearGridFeedback()
        controller?.windowMetadataChanged()
        controller?.dragFinished()
    }

    override func mouseUp(with event: NSEvent) {
        if case .move = dragMode { setDragShadow(lifted: false) }
        if let mode = dragMode {
            dragMode = nil
            switch mode {
            case .move(_, let start):
                // Pressed and let go in place: a click, not a drag of the group.
                if lastDragPoint == nil, isSelected, event.modifierFlags.isDisjoint(with: [.command, .option, .control, .shift]) {
                    controller?.endSelection(clicked: self)
                }
                controller?.settleDrag(self, from: start)
            case .resize: controller?.settleResize(self)
            }
            controller?.clearGridFeedback()
            controller?.windowMetadataChanged()
            controller?.dragFinished()
            return
        }
        super.mouseUp(with: event)
    }

    /// The window's shadow. None while the window is see-through (asleep, a
    /// mirror without connection): since 0.4.146 only its chrome fades, and a
    /// shadow under it showed through, so the window looked darker with
    /// smudged edges, and after a drag the full shadow stayed.
    func shadowStyle(lifted: Bool = false) -> (radius: CGFloat, opacity: Float) {
        if chrome.alphaValue < 1 { return (14, 0) }
        if lifted { return (30, 0.75) }
        // The same for the window in focus: its bright title shows it.
        return (14, 0.5)
    }

    private func setDragShadow(lifted: Bool) {
        let (radius, opacity) = shadowStyle(lifted: lifted)
        animateLayer(layer, keyPath: "shadowRadius", to: radius, duration: 0.25)
        layer?.shadowRadius = radius
        animateLayer(layer, keyPath: "shadowOpacity", to: opacity, duration: 0.25)
        layer?.shadowOpacity = opacity
    }

    /// The resize cursor for a point in window coordinates, nil off the grips.
    /// Content that sets its own cursor (the note's text view) asks this, so
    /// the I-beam no longer hides the grips.
    func gripCursor(atWindowPoint point: NSPoint) -> NSCursor? {
        // A sleeping window resizes with Option held (30.11), as it moves.
        if isClosing || (isLocked && !NSEvent.modifierFlags.contains(.option)) { return nil }
        let local = convert(point, from: nil)
        guard bounds.contains(local) || takesOuterGrip(local) else { return nil }
        return Self.cursor(for: resizeEdges(at: local))
    }

    private static func cursor(for edges: ResizeEdges) -> NSCursor? {
        if edges.contains(.left) || edges.contains(.right),
           edges.contains(.top) || edges.contains(.bottom) {
            guard #available(macOS 15.0, *) else { return .crosshair }
            let position: NSCursor.FrameResizePosition =
                edges == [.right, .bottom] ? .bottomRight
                : edges == [.left, .bottom] ? .bottomLeft
                : edges == [.left, .top] ? .topLeft : .topRight
            return .frameResize(position: position, directions: .all)
        }
        if edges.contains(.left) || edges.contains(.right) { return .resizeLeftRight }
        if edges.contains(.top) || edges.contains(.bottom) { return .resizeUpDown }
        return nil
    }

    /// The window minus its resize grips (own coordinates): where content
    /// may show its own cursor.
    var gripFreeRect: NSRect {
        NSRect(x: sideGrip, y: topGrip,
               width: max(0, bounds.width - sideGrip - edgeGrip),
               height: max(0, bounds.height - topGrip - edgeGrip))
    }

    override func resetCursorRects() {
        if isLocked { return }
        let w = bounds.width, h = bounds.height, c = cornerGrip
        let rects: [(NSRect, ResizeEdges)] = [
            (NSRect(x: w - edgeGrip, y: c, width: edgeGrip, height: max(0, h - 2 * c)), .right),
            (NSRect(x: 0, y: c, width: sideGrip, height: max(0, h - 2 * c)), .left),
            (NSRect(x: c, y: h - edgeGrip, width: max(0, w - 2 * c), height: edgeGrip), .bottom),
            (NSRect(x: c, y: 0, width: max(0, w - 2 * c), height: topGrip), .top),
            (NSRect(x: w - c, y: h - c, width: c, height: c), [.right, .bottom]),
            (NSRect(x: 0, y: h - c, width: c, height: c), [.left, .bottom]),
            (NSRect(x: 0, y: 0, width: c, height: topGrip), [.left, .top]),
            (NSRect(x: 0, y: 0, width: sideGrip, height: c), [.left, .top]),
            (NSRect(x: w - c, y: 0, width: c, height: topGrip), [.right, .top]),
            (NSRect(x: w - edgeGrip, y: 0, width: edgeGrip, height: c), [.right, .top]),
        ]
        for (r, edges) in rects {
            if let cursor = Self.cursor(for: edges) { addCursorRect(r, cursor: cursor) }
        }
    }

    func closeRequested() {
        controller?.closeWindowInteractively(self)
    }

    /// Resize grips beat the content: a note reaches the very edge of the
    /// window, and without this its NSTextView swallowed the mouse there.
    /// A point just outside this window that belongs to its edge (0.4.156).
    private func takesOuterGrip(_ local: NSPoint) -> Bool {
        guard !bounds.contains(local), let superview else { return false }
        let canvas = controller ?? (superview as? WorldView)?.controller
        return canvas?.outerGripOwner(at: superview.convert(local, from: self)) === self
            && !resizeEdges(at: local).isEmpty
    }

    override func hitTest(_ point: NSPoint) -> NSView? {
        if isClosing || isLocked { return nil }
        // A seam's knob beats the window's edge and its grip outside it
        // (29.11: the press on the knob of a pair, one side asleep, started a
        // resize of the other window and never undocked).
        if let superview, let links = (controller ?? (superview as? WorldView)?.controller)?.linkLayer,
           links.superview === superview, links.hitTest(point) != nil {
            return nil
        }
        if let superview {
            let local = convert(point, from: superview)
            if !bounds.contains(local) { return takesOuterGrip(local) ? self : nil }
            if bounds.contains(local), !resizeEdges(at: local).isEmpty { return self }
            // Select tool: the content never sees the mouse, the window is
            // one draggable object (keyboard focus stays where it was).
            if controller?.tool == .select, bounds.contains(local) { return self }
        }
        return super.hitTest(point)
    }
}

extension CanvasWindowView {
    /// A press inside a window makes it the active one, with the keyboard.
    /// The canvas's mouse monitor does this for every press the app sends
    /// on, but a press can reach the view without it (30.11: a selection
    /// made in another window left the old one active and lit). Views that
    /// take presses call this first; it does nothing when the monitor
    /// already did the work.
    func pressedInside() {
        guard let controller, controller.activeWindow !== self, controller.tool != .select else { return }
        controller.activateWindow(self, raise: false, focus: true)
    }
}

extension NSView {
    /// "Lock Window" for any right-click menu inside a canvas window.
    func lockWindowMenuItem() -> NSMenuItem {
        let item = NSMenuItem(title: L("Lock Window"), action: #selector(lockEnclosingWindowAction(_:)),
                              keyEquivalent: "")
        item.target = self
        item.toolTip = L("See-through and click-through; right-click it to unlock")
        return item
    }

    @objc func lockEnclosingWindowAction(_ sender: Any?) {
        guard let w = enclosingCanvasWindow else { return }
        w.controller?.setLocked(w, true)
    }

    /// The canvas window this view lives in, if any.
    var enclosingCanvasWindow: CanvasWindowView? {
        var v: NSView? = self
        while let cur = v {
            if let cw = cur as? CanvasWindowView { return cw }
            v = cur.superview
        }
        return nil
    }
}

/// AppKit slips an "AutoFill" submenu (contacts, passwords) into the
/// context menu of every text-input view, terminals included; nothing on
/// the canvas wants it. Set as the delegate of a context menu to drop it.
final class AutoFillStripper: NSObject, NSMenuDelegate {
    static let shared = AutoFillStripper()

    func menuWillOpen(_ menu: NSMenu) {
        for item in menu.items where Self.isAutoFill(item) {
            menu.removeItem(item)
        }
        // No separator left dangling at either end.
        while let first = menu.items.first, first.isSeparatorItem { menu.removeItem(first) }
        while let last = menu.items.last, last.isSeparatorItem { menu.removeItem(last) }
    }

    private static func isAutoFill(_ item: NSMenuItem) -> Bool {
        let id = item.identifier?.rawValue.lowercased() ?? ""
        return item.title == "AutoFill" || id.contains("autofill")
    }
}
