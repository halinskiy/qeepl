import AppKit
import Network
import SwiftTerm

/// Canvas tools, Figma-style: V moves and edits, H pans and nothing else,
/// M selects (click or rubber-band), T places text right on the canvas.
enum CanvasTool {
    case cursor, hand, select, text
}

final class CanvasViewController: NSViewController, NSMenuItemValidation {
    static let worldSize: CGFloat = 400_000
    static var worldCenter: CGPoint { CGPoint(x: worldSize / 2, y: worldSize / 2) }

    let scrollView = CanvasScrollView()
    /// The last frame the camera moved (resting pictures wait for it to rest).
    var cameraMovedAt = Date.distantPast
    /// The camera the person sees while AppKit's is behind (CanvasViewController+Lens).
    var lens: (origin: NSPoint, zoom: CGFloat)?
    var lensWork: DispatchWorkItem?
    var ignoresPanMomentumAfterZoom = false
    var zoomDiagnosticTimes: [String: TimeInterval] = [:]
    var lastPinchEventAt: TimeInterval = 0
    static weak var lensOwner: CanvasViewController?
    /// Windows as pictures while the camera moves (MotionPictures.swift).
    var motionActive = false
    var motionDropWork: DispatchWorkItem?
    var motionDropQueue: [Weak<CanvasWindowView>] = []
    var motionTimer: Timer?
    /// Windows still to fall asleep or wake for the zoom (`updateDetail`).
    var detailQueue: [Weak<CanvasWindowView>] = []
    var detailWorkQueued = false
    var restingTimer: Timer?
    let worldView = WorldView()
    /// Notes shared with the other Mac (0.4.125); tests give each canvas its own.
    var noteSync: NoteSync = .shared
    /// Tests: sees each window as it is attached (and announced to clients).
    var onWindowAttachedForTests: ((CanvasWindowView) -> Void)?
    let grid = GridBackdropView()
    /// The ground of the Solid canvas (Wallpaper.swift): what is on it and the one being made.
    let wallpaperMaker = WallpaperMaker()
    var groundShown: Wallpaper?
    var groundKey = ""
    var groundIsLight = false
    /// Canvas text lives here, always ABOVE every window: the layer stays the
    /// last subview of the world, and window raises insert below it.
    let textLayer = TextLayerView()
    /// Linked Claude terminals (TerminalLinks.swift), drawn above the windows.
    let linkLayer = LinkLayerView()
    /// Docks the pointer's resize is pushing against right now (DockHold).
    var pointerHeldDocks: Set<String> = []
    let cellPlus = CellPlusLayerView()
    /// The plus whose card is open: it stays with its card.
    var cellPlusCardSlot: CanvasGrid.Slot?
    var links: [TerminalLink] = []
    /// Linked windows moved since the links were last judged: only their
    /// links can come apart (a link made in Nodes mode survives going back
    /// to Adjacent until one of its windows moves).
    var movedLinkWindows: Set<String> = []
    /// The windows part or close up for a docking mode: no link comes apart.
    var regapping = false
    /// A docking mode's regap is under way (its animation).
    var regapAnimating = false
    /// Windows of both Macs settle after a docking mode change (the other
    /// Mac's arrive a moment later): nobody gives way until then.
    var regapQuietUntil = Date.distantPast
    /// Mirrors that part along with this Mac's own windows during a regap:
    /// the other Mac's frames for them wait (`regapHeld`) and land as the
    /// animation's end, so they never trail the camera.
    var regapMoving: Set<String> = []
    var regapHeld: [String: NSRect] = [:]
    /// The regap's time (0...1) and way while it runs: the link layer
    /// morphs seams into lines and back by it (0.4.487).
    var regapMorph: (t: CGFloat, toNodes: Bool)?
    /// The animated regap under way: its timer and its end (26.12, one at a time).
    var regapRun: (timer: Timer, finish: () -> Void)?
    /// Pairs with a window of the other Mac that is away for now (0.4.144):
    /// saved with the session, docked again when that window is back.
    var dormantLinks: [(link: TerminalLink, since: Date)] = []
    /// Last step (tool call) of a subagent per terminal, from its hooks
    /// (`agent_id`): a subagent working in the background holds an update
    /// restart (`agentWorkReason`, 0.4.173).
    var subagentStepAt: [String: Date] = [:]
    /// The windows docked to the one being dragged, with where they started
    /// (0.4.146: a docked group moves as one).
    var dragGroup: [(window: CanvasWindowView, start: NSRect)] = []
    /// The selection being dragged with every window docked to it.
    var dragSelection: [CanvasWindowView] = []
    /// The windows a drag lifted over the docks' layer.
    var liftedForDrag: [CanvasWindowView] = []
    var dormantCheckScheduled = false
    /// Docked pairs on the Mac this one mirrors (0.4.126), in mirror ids;
    /// never saved, the host owns them.
    var remoteLinks: [TerminalLink] = []
    /// Docks and undocks this Mac asked the other Mac for, waiting for their toast.
    var askedDocks: [(link: TerminalLink, docks: Bool, at: Date)] = []
    /// A mirror overlap check is queued (`scheduleMirrorOverlapCheck`).
    var overlapCheckScheduled = false
    /// Terminals here docked to a terminal of the Mac connected to this one
    /// (0.4.130), by this terminal's id: who it is and how to reach it.
    var crossPartners: [String: CrossPartner] = [:]
    /// Terminals here a Mac connected to this one docked to its notes (0.4.132):
    /// terminal id -> (that Mac's note id -> its connection). This Mac has
    /// those notes as mirrors (`mirror-<id>`), the Claude here follows them.
    var crossNotes: [String: [String: ObjectIdentifier]] = [:]
    /// Note -> its text as the last order pass left it (22.11): unchanged notes are skipped.
    var laidOutTexts: [String: String] = [:]
    /// The note text each poll scan last read (0.4.160).
    var pollScanRevisions: [String: Int] = [:]
    /// `NotePane.textRevision` a layout pass found already in order (0.4.202).
    var laidOutRevisions: [String: Int] = [:]
    var linkValidation: DispatchWorkItem?
    lazy var jobWatch = JobWatch(controller: self)
    lazy var whatsNewPanel = WhatsNewPanel(frame: .zero)
    lazy var settingsPanel = SettingsPanel(frame: .zero)
    lazy var memoryWatch: MemoryWatch = { let m = MemoryWatch(); m.controller = self; return m }()
    let snapOverlay = GuideOverlayView()
    /// The canvas by link (0.4.469).
    let guestPointers = GuestPointersView()
    let sharePill = CanvasSharePill()
    let minimap = MinimapView()
    let toolbar = ToolbarView()
    let notificationHistory = NotificationHistoryView(frame: .zero)
    /// Questions of agents and note polls, bottom left (0.4.196, `AskDeck.swift`).
    let askDeck = AskDeckView(frame: .zero)
    /// Light at the screen edge toward waiting windows (0.4.197, `EdgeGlow.swift`).
    let edgeGlow = EdgeGlowView(frame: .zero)
    var askTimer: Timer?
    /// Cards answered here a moment ago: hidden until their agent moves on.
    var askAnswered: [String: Date] = [:]
    /// ⌘Z / ⌘⇧Z on the canvas (`CanvasHistory.swift`, 0.4.203).
    var undoSteps: [CanvasStep] = []
    var redoSteps: [CanvasStep] = []
    /// The last step made, undone or redone: ⌘Z in a terminal undoes typing
    /// only when the person typed there after it.
    var lastStepAt = Date.distantPast
    var layoutStepStart: [String: NSRect]?
    /// Cards put away with ✕ (`AskCard.dismissKey`).
    var askDismissed: Set<String> = []
    /// When each card first showed: the oldest question is on top.
    var askSeen: [String: Date] = [:]
    let windowSearch = WindowSearchView(frame: .zero)
    let notePicker = NoteArchivePicker(frame: .zero)
    var searchMatches: [CanvasWindowView] = []
    weak var searchSelection: CanvasWindowView?
    let quitProgress = QuitProgressView(frame: .zero)

    private(set) var tool: CanvasTool = .cursor

    func setTool(_ t: CanvasTool) {
        guard tool != t else { toolbar.flash(); return }
        tool = t
        toolbar.setActiveTool(t)
        toolbar.flash()
        switch t {
        case .hand: NSCursor.openHand.set()
        default: NSCursor.arrow.set()
        }
        // Keyboard focus parks on the canvas so the next V/H/M/T works too.
        view.window?.makeFirstResponder(worldView)
        Telemetry.shared.bump("tool_\(t)", group: "tool")
    }
    // The restore pass at launch moves the camera too; keep the minimap quiet
    // until the user actually drives it.
    var minimapQuietUntil = Date().addingTimeInterval(1.5)
    let animator = CameraAnimator()
    let session = SessionStore()
    let control = ControlServer()
    lazy var bench = DevBench(controller: self)
    /// The cursor after each move of `bench-hover`.
    var benchHoverSeen: [String] = []
    lazy var panSmoother: PanSmoother = {
        let s = PanSmoother(host: view)
        s.apply = { [weak self] dx, dy in self?.moveCamera(screenDX: dx, screenDY: dy) }
        return s
    }()
    /// Whether the camera's moves go on pictures (`CameraLoad`).
    lazy var cameraLoad = CameraLoad(controller: self)
    var benchResult: [String: Any]?

    private(set) weak var activeWindow: CanvasWindowView?
    var eventMonitors: [Any] = []
    var didShutdown = false
    private(set) var restoringFrames: [NSRect] = []
    private(set) var restoringWindows: [SessionWindow] = []
    /// From the start of a restore to its last window (0.4.143): the other
    /// Mac must not take a note that is not back yet for a closed one.
    var isRestoring = false
    private var restoreGeneration: UInt64 = 0
    // Scrollback and resume state must survive a crash too, not only a clean
    // quit, so a timer flushes them even when nothing moves on the canvas.
    private var persistTimer: Timer?
    private var attentionTimer: Timer?
    var lastResumeSignature = ""
    var lastPersistAt = Date.distantPast
    var lastPersistTerminalCount = -1
    var spacePanning = false
    var wheelOwnerIsCanvas: Bool?
    var spaceDragging = false
    /// The middle mouse button is held: the hand, from anywhere on the canvas (25.12).
    var middlePanning = false

    // Cached: this is on every hot path (snap, minimap, marquee, group drag,
    // several times per drag frame) and the compactMap bridges the NSArray of
    // subviews each call. WorldView invalidates on any subview change.
    private var windowsCache: [CanvasWindowView]?
    var canvasWindows: [CanvasWindowView] {
        if let c = windowsCache { return c }
        let c = worldView.subviews.compactMap { $0 as? CanvasWindowView }.filter { !$0.isClosing }
        windowsCache = c
        return c
    }

    func invalidateWindowsCache() {
        windowsCache = nil
        minimap.contentChanged()
        DispatchQueue.main.async { [weak self] in self?.updateCellPlus() }
        if !windowSearch.isHidden {
            DispatchQueue.main.async { [weak self] in self?.refreshWindowSearch(moveCamera: false) }
        }
    }

    /// Locked windows go see-through (configurable opacity) and click-through: no focus,
    /// selection, drag or swap; a right-click on one unlocks it.
    func setLocked(_ w: CanvasWindowView, _ locked: Bool) {
        guard w.isLocked != locked else { return }
        w.isLocked = locked
        if !locked, let pane = w.contentPane as? TerminalPane, pane.isFrozen {
            pane.thaw(command: resumeForThaw(w))
            Log.info("window", "terminal \(w.id.prefix(8)) thawed")
        }
        if locked {
            w.isSelected = false
            if activeWindow === w {
                w.setActive(false)
                activeWindow = nil
                if let next = orderedForCycling().first { activateWindow(next, raise: false, focus: true) }
                else { view.window?.makeFirstResponder(worldView) }
            }
        }
        // One lock for both Macs (0.4.126): a mirror's lock goes to its host,
        // a window locked here shows locked wherever it is mirrored.
        if w.isNoteMirror {
            noteSync.mirrorLockChanged(w)
            RemoteClient.shared.rememberMirrorLock(w)
        } else if w.kind == .remote {
            RemoteClient.shared.mirrorLockChanged(w)
        } else {
            RemoteBridge.shared.lockChanged(w)
            if w.kind == .note { noteSync.ownChanged(w) }
        }
        // A mirror's lock is its owner's, logged and counted there: every
        // reconnect locked some 30 mirrors anew, about 1000 events a day
        // (0.4.171).
        // A docked pair's seam shows who sleeps (0.4.175).
        if w.isDocked { linkLayer.refresh() }
        if !w.isMirror {
            Log.info("window", "\(w.kind.rawValue) \(w.id.prefix(8)) \(locked ? "locked" : "unlocked")")
            Telemetry.shared.track(locked ? "window_lock" : "window_unlock", ["kind": w.kind.rawValue])
        }
        windowMetadataChanged()
    }

    /// Why an update restart would cut this terminal's agent short, nil when
    /// it can resume where it is (0.4.173, `AgentWork`): its turn or a
    /// question to the person is open, a background command of it is work,
    /// or one of its subagents took a step lately.
    func agentWorkReason(_ w: CanvasWindowView) -> String? {
        guard !w.isMirror, w.kind == .terminal, let pane = w.contentPane as? TerminalPane, !pane.isFrozen else { return nil }
        // The agent goes on through the restart (0.4.195, 0.4.206).
        if PtyKeeper.shared.keepsShells { return nil }
        if w.hookDriven {
            if w.agentState == .working { return "its turn is running" }
            if w.agentState == .asking { return "it waits for an answer" }
        }
        let jobs = pane.agentWork()
        if !jobs.isEmpty { return "background: " + jobs.joined(separator: ", ") }
        if AgentWork.subagentActive(lastStep: subagentStepAt[w.id]) { return "a subagent is working" }
        return nil
    }

    /// Everything on this Mac an update restart would cut: agents at work and
    /// the other Mac's commands running here (`remote-run`). IPC `agent-work`;
    /// the quiet installer waits for an empty list on both Macs.
    func agentWorkBlockers() -> [[String: Any]] {
        var out: [[String: Any]] = canvasWindows.compactMap { w in
            agentWorkReason(w).map { ["id": w.id, "title": w.title, "why": $0] }
        }
        for run in RemoteRunHost.shared.runs.values where run.finished == nil {
            let title = canvasWindows.first(where: { $0.id == run.windowID })?.title ?? "remote run"
            out.append(["id": run.windowID, "title": title, "why": "a command of the other Mac runs here"])
        }
        return out
    }

    // MARK: - Lifecycle

    override func loadView() {
        view = NSView(frame: NSRect(x: 0, y: 0, width: 1440, height: 900))
        view.wantsLayer = true

        // The dot grid lives under the (transparent) scroll view as its own
        // GPU layer, not in the document's draw(_:).
        grid.frame = view.bounds
        grid.autoresizingMask = [.width, .height]
        view.addSubview(grid)

        worldView.frame = NSRect(x: 0, y: 0, width: Self.worldSize, height: Self.worldSize)
        worldView.controller = self

        scrollView.canvasController = self
        scrollView.documentView = worldView
        scrollView.hasHorizontalScroller = false
        scrollView.hasVerticalScroller = false
        scrollView.horizontalScrollElasticity = .none
        scrollView.verticalScrollElasticity = .none
        scrollView.usesPredominantAxisScrolling = false
        scrollView.allowsMagnification = true
        scrollView.minMagnification = 0.08
        scrollView.maxMagnification = 3.0
        // Transparent: the background and dots come from `grid` underneath.
        scrollView.drawsBackground = false
        scrollView.contentView.drawsBackground = false
        scrollView.automaticallyAdjustsContentInsets = false
        scrollView.contentInsets = NSEdgeInsets()
        scrollView.autoresizingMask = [.width, .height]
        scrollView.frame = view.bounds
        if let m = ProcessInfo.processInfo.environment["QEEPL_CAMERA_MARGIN"].flatMap(Double.init) {
            // Prototype: the scroll view reaches past the window, so windows
            // around the screen count as seen and are drawn before they come in.
            scrollView.frame = view.bounds.insetBy(dx: -view.bounds.width * m, dy: -view.bounds.height * m)
        }
        view.addSubview(scrollView)

        snapOverlay.frame = view.bounds
        snapOverlay.autoresizingMask = [.width, .height]
        view.addSubview(snapOverlay)

        textLayer.frame = worldView.bounds
        worldView.addSubview(textLayer)
        linkLayer.frame = worldView.bounds
        linkLayer.controller = self
        worldView.addSubview(linkLayer)
        setupCellPlus()

        toolbar.onSelect = { [weak self] t in self?.setTool(t) }
        view.addSubview(toolbar)

        minimap.frame = NSRect(x: 0, y: 0, width: 200, height: 140)
        minimap.snapshotProvider = { [weak self] in
            guard let self else { return MinimapView.Snapshot(windows: [], viewport: .zero, seams: []) }
            let wins = self.canvasWindows.map {
                (frame: $0.frame, kind: $0.kind, active: $0 === self.activeWindow,
                 state: $0.agentState, locked: $0.isLocked, linked: $0.isLinked, mirror: $0.isNoteMirror)
            }
            var seams: [CGPoint] = [], asleep: [Bool] = []
            for link in self.links {
                guard let s = self.seam(of: link) else { continue }
                seams.append(s.knob)
                let sides = self.sleepingSides(of: link, seam: s)
                asleep.append(sides.first || sides.second)
            }
            return MinimapView.Snapshot(windows: wins, viewport: self.seenVisibleRect,
                                        seams: seams, seamAsleep: asleep)
        }
        minimap.onTap = { [weak self] worldPoint in
            guard let self else { return }
            self.animator.fly(toCenter: worldPoint, zoom: self.camera().zoom)
        }
        view.addSubview(minimap)
        applyCanvasChrome()
        setupAskDeck()
        setupEdgeGlow()

        notificationHistory.frame = NSRect(x: 0, y: 0, width: 376, height: view.bounds.height)
        notificationHistory.autoresizingMask = [.height, .maxXMargin]
        notificationHistory.onSelect = {
            // Seen is done with: the card goes as its window opens.
            NotificationHistory.shared.resolve(windowID: $0)
            ActivityCenter.shared.clearNotification(windowID: $0)
            ActivityCenter.shared.focus(windowID: $0)
        }
        notificationHistory.onDismiss = { ids in
            let windows = Set(NotificationHistory.shared.notices.filter { ids.contains($0.id) }.map(\.windowID))
            NotificationHistory.shared.remove(ids: ids)
            for id in windows { ActivityCenter.shared.clearNotification(windowID: id) }
        }
        notificationHistory.onClearAll = {
            let windows = Set(NotificationHistory.shared.notices.map(\.windowID))
            NotificationHistory.shared.removeAll()
            for id in windows { ActivityCenter.shared.clearNotification(windowID: id) }
        }
        notificationHistory.setNotices(NotificationHistory.shared.notices)
        NotificationHistory.shared.onChange = { [weak self] in
            self?.notificationHistory.setNotices(NotificationHistory.shared.notices)
        }
        view.addSubview(notificationHistory)
        notificationHistory.isHidden = !CanvasChrome.showsNotifications

        quitProgress.frame = NSRect(x: 0, y: 0, width: view.bounds.width, height: 3)
        quitProgress.autoresizingMask = [.width, .maxYMargin]
        view.addSubview(quitProgress)

        windowSearch.frame = NSRect(x: (view.bounds.width - 460) / 2, y: view.bounds.height - 60, width: 460, height: 44)
        windowSearch.onQuery = { [weak self] in self?.refreshWindowSearch(moveCamera: true) }
        windowSearch.onStep = { [weak self] in self?.stepWindowSearch($0) }
        windowSearch.onClose = { [weak self] in self?.closeWindowSearch() }
        view.addSubview(windowSearch)
        notePicker.onChoose = { [weak self] in self?.finishNotePicker($0) }

        animator.controller = self
        control.controller = self
    }

    /// Top-right, below the update banner while it shows.
    func toolbarOrigin() -> NSPoint {
        NSPoint(x: view.bounds.width - toolbar.frame.width - 14,
                y: view.bounds.height - toolbar.frame.height - 14 - UpdateBanner.shared.reservedHeight)
    }

    func bannerChanged() {
        NSAnimationContext.runAnimationGroup { ctx in
            ctx.duration = 0.25
            toolbar.animator().setFrameOrigin(toolbarOrigin())
            placeSharePill()
        }
        // A banner that comes while Settings is open stays under the panel.
        if settingsPanel.isOpen, settingsPanel.superview === view {
            view.addSubview(settingsPanel, positioned: .above, relativeTo: nil)
        }
    }

    override func viewDidLayout() {
        super.viewDidLayout()
        minimap.setFrameOrigin(NSPoint(x: view.bounds.width - minimap.frame.width - 14,
                                       y: 14))
        toolbar.setFrameOrigin(toolbarOrigin())
        placeSharePill()
        notificationHistory.setFrameSize(NSSize(width: min(376, view.bounds.width), height: view.bounds.height))
        layoutAskDeck()
        windowSearch.frame = NSRect(x: max(10, (view.bounds.width - 460) / 2), y: view.bounds.height - 60,
                                    width: min(460, max(240, view.bounds.width - 20)), height: 44)
        updateGrid()
    }

    private func updateGrid() {
        grid.update(origin: scrollView.contentView.bounds.origin, zoom: scrollView.magnification)
    }

    override func viewDidLoad() {
        super.viewDidLoad()
        Self.lensOwner = self
        // Comments left on shared notes' pages land in the notes (0.4.99).
        NoteShare.shared.onViewers = { [weak self] noteID, viewers in
            self?.canvasWindows.first { $0.id == noteID }?.viewers = viewers
        }
        NoteShare.shared.onComments = { [weak self] noteID, comments in
            guard let self, let w = self.canvasWindows.first(where: { $0.id == noteID }),
                  let pane = w.contentPane as? NotePane else { return nil }
            var text = pane.text
            for c in comments {
                text = NoteText.addComment(to: text, task: c.task, number: c.n,
                                           lines: NoteText.webCommentLines(name: c.name, text: c.text))
            }
            NoteJournal.shared.snapshot(noteID, pane.text, source: "before:web")
            pane.applyExternalText(text)
            // A comment from the page comes whole: it shows sent. It is a
            // guest's, never the person's answer, and wakes no agent; it
            // never sends the person's draft above it either (26.12).
            let tasks = NoteText.tasks(in: text)
            let touched = Set(comments.compactMap { c -> String? in
                guard let key = c.task else { return nil }
                return tasks.contains { $0.text == key } ? key : c.n.flatMap { n in tasks.first { $0.number == n }?.text }
            })
            for task in touched { pane.markGuestSent(task: task) }
            w.title = NotePane.titleFrom(text: text)
            self.scheduleSessionSave()
            return comments.map(\.id)
        }
        NoteShare.shared.listen()
        setupCanvasShare()
        startRestingPictures()
        startMotionPictures()
        CloudflareShare.redeployIfNeeded()
        scrollView.contentView.postsBoundsChangedNotifications = true
        NotificationCenter.default.addObserver(self, selector: #selector(clipBoundsChanged),
                                               name: NSView.boundsDidChangeNotification,
                                               object: scrollView.contentView)
        NotificationCenter.default.addObserver(self, selector: #selector(windowResignedKey),
                                               name: NSWindow.didResignKeyNotification,
                                               object: nil)
        installEventMonitors()
        StallWatch.install()
    }

    @objc private func windowResignedKey(_ note: Notification) {
        if (note.object as? NSWindow) === view.window { cancelSpacePan() }
    }

    /// Called by the app delegate once the window is on screen.
    func bootstrap() {
        jobWatch.start()
        memoryWatch.start()
        startAutoArchive()
        if let data = session.load(), !data.windows.isEmpty {
            Log.info("session", "restoring \(data.windows.count) windows, zoom \(data.zoom)")
            Telemetry.shared.track("session_restore", [
                "windows": data.windows.count,
                "terminals": data.windows.filter { $0.type == PaneKind.terminal.rawValue }.count,
            ])
            restore(from: data)
        } else {
            setCamera(center: Self.worldCenter, zoom: 1)
            addTerminal()
        }
        control.start()
        persistTimer = Timer.scheduledTimer(withTimeInterval: 30, repeats: true) { [weak self] _ in
            self?.periodicPersist()
        }
        // Timers that may fire late without harm get tolerance: the system
        // can then coalesce our wakeups with everyone else's.
        persistTimer?.tolerance = 5
    }

    /// Raises the red "Done" chip on terminals whose agent printed a burst
    /// and went silent: the burst-then-quiet shape of a finished turn. The
    /// active window never chips (its person is looking at it).
    private func attentionTick() {
        for w in canvasWindows where !w.isWatched && !w.needsAttention && !w.hookDriven {
            // Claude and Codex say when they finish (hooks, their own state):
            // the guess is for programs that do not.
            if let t = w.contentPane as? TerminalPane, t.attentionReady(), !w.agentRuns() {
                Log.info("activity", "\(w.id.prefix(8)) done by a burst of output and quiet")
                w.needsAttention = true
            } else if let m = w.contentPane as? RemoteTerminalPane, m.attentionReady(), !w.agentRuns() {
                w.needsAttention = true
            }
        }
    }

    /// One-shot replacement for the old 5 s attention poll (720 wakeups an
    /// hour on an idle canvas). A pane crossing its burst threshold arms one
    /// tick slightly past the quiet window; the tick re-arms itself only
    /// while some pane still holds an unconsumed burst.
    func armAttentionTick() {
        guard attentionTimer == nil else { return }
        let t = Timer(timeInterval: 10.5, repeats: false) { [weak self] _ in
            Task { @MainActor [weak self] in
                guard let self else { return }
                self.attentionTimer = nil
                guard !self.didShutdown else { return }
                self.attentionTick()
                let pending = self.canvasWindows.contains {
                    ($0.contentPane as? TerminalPane)?.hasPendingBurst == true
                        || ($0.contentPane as? RemoteTerminalPane)?.hasPendingBurst == true
                }
                if pending { self.armAttentionTick() }
            }
        }
        t.tolerance = 2
        RunLoop.main.add(t, forMode: .common)
        attentionTimer = t
    }

    func restore(from data: SessionData) {
        var data = data
        rescueDuplicateResumes(&data.windows)
        restoreGeneration &+= 1
        let generation = restoreGeneration
        isRestoring = true
        dormantLinks = []
        restoringWindows = data.windows
        links = (data.links ?? []).compactMap { $0.count == 2 ? TerminalLink(a: $0[0], b: $0[1]) : nil }
        if let gap = data.gridGap, CanvasGrid.gapChoices.contains(CGFloat(gap)) { CanvasGrid.gap = CGFloat(gap) }
        restoringFrames = data.windows.filter { $0.type != "text" }.map {
            CanvasWindowView.sanitizedFrame(NSRect(x: $0.x, y: $0.y, width: $0.w, height: $0.h))
        }
        setCamera(center: CGPoint(x: data.cameraX, y: data.cameraY),
                  zoom: CGFloat(data.zoom))
        // One window per run-loop turn, not all at once: macOS 26/27 kills
        // the app when one display cycle collects too many layout passes,
        // and restoring a dozen panes (terminals, web views, notes) in a
        // single turn did exactly that: SIGTRAP two milliseconds after the
        // last restored window, before any user input. Spread out, every
        // window gets a display cycle of its own; the whole pass still
        // finishes within tens of milliseconds.
        let windows = data.windows
        func spawn(_ i: Int) {
            guard restoreGeneration == generation, !didShutdown else { return }
            guard i < windows.count else {
                restoringFrames = []
                isRestoring = false
                PtyKeeper.shared.releaseUnclaimed()
                noteSync.canvasRestored()
                // Sleeping windows took their stills before their history was
                // back (30.11: twenty came up empty after a restart): again.
                DispatchQueue.main.asyncAfter(deadline: .now() + 3) { [weak self] in
                    for w in self?.canvasWindows ?? [] where w.sleepView != nil { w.refreshStillAfterLookChange() }
                }
                // Notes of the other Mac come back by sync within seconds.
                DispatchQueue.main.asyncAfter(deadline: .now() + 20) { [weak self] in self?.stopSpinnersOfGoneAgents() }
                validateLinks()
                wakeDormantLinks()
                scheduleSessionSave()
                if let top = canvasWindows.last(where: { !$0.isLocked }) {
                    activateWindow(top, raise: false, focus: true)
                }
                return
            }
            let w = windows[i]
            restoringWindows = Array(windows.dropFirst(i + 1))
            let frame = CanvasWindowView.sanitizedFrame(
                NSRect(x: w.x, y: w.y, width: w.w, height: w.h))
            var restored: CanvasWindowView?
            switch w.type {
            case "browser", "vscode":
                // Gone since 0.4.198: never a terminal in their place.
                Log.info("session", "\(w.type) window \(w.id.prefix(8)) not restored: browsers and VS Code were removed")
            case PaneKind.note.rawValue:
                var noteText = w.text ?? ""
                if let newer = NoteJournal.shared.newerText(w.id, than: noteText, sessionSaved: session.activeFileModified) {
                    Log.info("note", "note \(w.id.prefix(8)) restored from its journal: newer than the session")
                    noteText = newer
                }
                // Spinners of this Mac's agents that did not come back alive
                // stop (0.4.103), and their tasks go back to their sections
                // (0.4.160). An agent whose shell outlived Qeepl (0.4.195) and
                // the other Mac's agents keep theirs (0.4.205).
                let spun = NoteText.tasks(in: noteText).filter { $0.box == ">" }.map(\.text).filter {
                    Self.spinnerEnded(note: w.id, task: $0)
                }
                if !spun.isEmpty, let calm = NoteText.clearWorking(in: noteText, keys: Set(spun)) { noteText = calm }
                NoteWorking.shared.forget(note: w.id, tasks: Set(spun))
                for key in spun {
                    guard let heading = NoteJournal.shared.spinOrigin(note: w.id, key: key) else { continue }
                    NoteJournal.shared.setSpinOrigin(note: w.id, key: key, heading: nil)
                    if let back = NoteText.returnToSection(noteText, key: key, heading: heading) { noteText = back }
                }
                // Tasks an older Qeepl put inside the agent's `%% …` notes (0.4.112).
                if let lifted = NoteText.liftTasksOutOfServiceBlocks(noteText) {
                    noteText = lifted
                    Log.info("note", "tasks moved out of the agent's notes block on restore")
                }
                restored = addNote(text: noteText, title: w.title, frame: frame,
                        focus: false, animate: false, id: w.id, color: w.color, preserveFrame: true,
                        created: w.created.map { Date(timeIntervalSince1970: $0) }, agent: w.agent)
            case "text":
                addTextItem(text: w.text ?? "", at: NSPoint(x: w.x, y: w.y),
                            id: w.id, edit: false)
            default:
                let command = w.resume.map { SSHSession.upgradeSavedCommand($0, windowID: w.id) }
                let live = PtyKeeper.shared.claim(w.id)
                restored = addTerminal(cwd: w.cwd, command: command, title: w.title, frame: frame,
                            focus: false, animate: false, id: w.id,
                            replay: session.loadScrollback(for: w.id), frozen: w.locked == true,
                            preserveFrame: true, restoring: true, wake: w.wake, live: live,
                            locked: w.locked == true)
                if let wake = w.wake, w.locked != true, live == nil {
                    Log.info("session", "terminal \(w.id.prefix(8)) resumes with a note about cut work (\(wake))")
                }
            }
            if w.locked == true, let restored { restored.isLocked = true }
            if let status = w.claude, let restored, restored.kind == .terminal { restored.claudeStatus = status }
            DispatchQueue.main.async { spawn(i + 1) }
        }
        spawn(0)
    }

    // MARK: - Profiles

    /// Saves the current canvas into its profile, then swaps the whole canvas
    /// for the chosen profile's windows. Terminals of the old profile are
    /// terminated.
    @discardableResult
    func switchProfile(to id: String) -> Bool {
        // Profiles are Qeepl Pro (05.12).
        guard Licensing.pro else { showSettings(.pro); return false }
        persistScrollbacks()
        guard session.switchProfile(to: id, saving: snapshot()) else { return false }
        applyActiveProfile()
        Log.info("profile", "switched to \(session.activeProfileName)")
        Telemetry.shared.track("profile_switch", ["windows": canvasWindows.count])
        return true
    }

    func createProfile(named name: String) {
        guard Licensing.pro else { showSettings(.pro); return }
        persistScrollbacks()
        // The canvas goes on as the new profile; the one left keeps its copy
        // under fresh window ids, with what is kept per window.
        let (p, ids) = session.createProfileCopy(named: name, snapshot: snapshot())
        NoteJournal.shared.copy(ids: ids)
        BoardDrafts.shared.copy(ids: ids)
        Log.info("profile", "created \(p.name)")
        Telemetry.shared.track("profile_new")
    }

    @discardableResult
    func deleteActiveProfile() -> Bool {
        guard Licensing.pro else { showSettings(.pro); return false }
        let old = session.activeProfileName
        guard let fallback = session.profiles.first(where: { $0.id != session.activeProfileID }),
              session.deleteActiveProfile(switchingTo: fallback.id) else { return false }
        applyActiveProfile()
        Log.info("profile", "deleted \(old), now on \(session.activeProfileName)")
        Telemetry.shared.track("profile_delete")
        return true
    }

    /// Tears down every window (killing terminal processes) and rebuilds the
    /// canvas from the active profile.
    private func applyActiveProfile() {
        restoreGeneration &+= 1
        restoringFrames = []
        restoringWindows = []
        isRestoring = false
        // Mirrors of another Mac survive profile switches: they belong to the
        // remote connection, not to this canvas's profiles.
        for w in canvasWindows where !w.isMirror {
            (w.contentPane as? TerminalPane)?.terminate()
            w.removeFromSuperview()
        }
        for t in textItems where !t.isMirror { t.removeFromSuperview() }
        activeWindow = nil
        if let data = session.load(), !data.windows.isEmpty {
            restore(from: data)
        } else {
            // An empty profile: no pair of the one before stays (26.12).
            links = []
            dormantLinks = []
            linksChanged()
            setCamera(center: Self.worldCenter, zoom: 1)
            addTerminal()
        }
        minimapQuietUntil = Date().addingTimeInterval(1.0)
        // The teardown above skips closeWindow, so remote subscribers never
        // saw close events: hand them a fresh snapshot instead.
        RemoteBridge.shared.canvasRebuilt()
        noteSync.canvasRebuilt()
    }

    func shutdown() {
        guard !didShutdown else { return }
        didShutdown = true
        persistTimer?.invalidate()
        attentionTimer?.invalidate()
        // Shells the keeper holds stay (0.4.195): stop reading them first, so
        // the saved history ends exactly where the next Qeepl reads on.
        var detached = Set<String>()
        for w in canvasWindows where w.kind == .terminal && !w.isMirror {
            if let t = w.contentPane as? TerminalPane, t.detachForRestart() { detached.insert(w.id) }
        }
        if !detached.isEmpty { Log.info("app", "\(detached.count) terminal(s) stay running for the next Qeepl") }
        persistScrollbacks(sync: true)
        NoteJournal.shared.flushAll()
        BoardDrafts.shared.flush()
        noteSync.flush()
        session.save(snapshot())
        for w in canvasWindows where !detached.contains(w.id) {
            (w.contentPane as? TerminalPane)?.terminate()
        }
        RemoteClient.shared.disconnect()
        RemoteBridge.shared.stop()
        control.stop()
        animator.invalidate()
        for m in eventMonitors { NSEvent.removeMonitor(m) }
        eventMonitors.removeAll()
    }

    // MARK: - Camera

    struct Camera {
        var center: CGPoint
        var zoom: CGFloat
    }

    func camera() -> Camera {
        if let lens {
            let size = scrollView.contentView.frame.size
            return Camera(center: CGPoint(x: lens.origin.x + size.width / lens.zoom / 2, y: lens.origin.y + size.height / lens.zoom / 2),
                          zoom: lens.zoom)
        }
        let b = scrollView.contentView.bounds
        return Camera(center: CGPoint(x: b.midX, y: b.midY), zoom: scrollView.magnification)
    }

    func setCamera(center: CGPoint, zoom: CGFloat) {
        let z = max(scrollView.minMagnification, min(scrollView.maxMagnification, zoom))
        commitLens()
        if abs(scrollView.magnification - z) > 0.00001 {
            scrollView.magnification = z
        }
        let size = scrollView.contentView.bounds.size
        applyOrigin(NSPoint(x: center.x - size.width / 2, y: center.y - size.height / 2))
    }

    /// The camera's origin to a fraction of a pixel. The clip view gets it
    /// rounded to whole pixels of the screen: moved by fractions, every
    /// window's text was rasterized again on every frame of a pan (macOS
    /// keeps layer text as recorded drawing and redraws it for each new
    /// sub-pixel offset), and eight terminals of text took 89% of the main
    /// thread while the canvas moved (30.11).
    var exactOrigin: NSPoint?

    func pixelSnapped(_ p: NSPoint) -> NSPoint {
        let unit = 1 / (max(scrollView.magnification, 0.01) * (view.window?.backingScaleFactor ?? 2))
        return NSPoint(x: (p.x / unit).rounded() * unit, y: (p.y / unit).rounded() * unit)
    }

    /// Where the camera is, with the fraction the clip view does not hold.
    func cameraOrigin() -> NSPoint {
        if let lens { return lens.origin }
        let b = scrollView.contentView.bounds.origin
        if let e = exactOrigin {
            let s = pixelSnapped(e)
            if abs(s.x - b.x) < 0.001, abs(s.y - b.y) < 0.001 { return e }
        }
        return b
    }

    func applyOrigin(_ origin: NSPoint) {
        // Through the lens only while it shows nothing undrawn: windows past
        // AppKit's edge as their pictures (0.4.310 brought them in black).
        if panThroughLens(to: origin) { return }
        commitLens()
        exactOrigin = origin
        let clip = scrollView.contentView
        clip.setBoundsOrigin(pixelSnapped(origin))
        scrollView.reflectScrolledClipView(clip)
    }

    /// User drove the camera directly; stop any fly-to in progress.
    func userMovedCamera() {
        panSmoother.cancel()
        animator.cancel()
    }

    /// Set when the camera moves, cleared by the next move of the pointer (`updateCellPlus`).
    var plusWaitsForPointer = false

    @objc private func clipBoundsChanged() {
        cameraMovedAt = Date()
        SimpleClock.cameraMovedAt = cameraMovedAt
        cameraMovesNow()
        VisibleRectThrottle.cameraMoved()
        stillsWhileMoving()
        if !panningFromPlus { plusWaitsForPointer = true }
        updateCellPlus()
        if Date() > minimapQuietUntil {
            minimap.bump()
        }
        updateGrid()
        updateParking()
        updateDetail()
        updateEdgeGlow()
        scheduleSessionSave()
    }

    // MARK: - Pictures while the camera moves

    /// Off by default since 0.4.294: on the Pro, among a dozen working windows,
    /// every new stroke drew each window again into a picture (`cacheDisplay`)
    /// and the pictures went to the screen converted into its colours, a
    /// slideshow that held up the whole Mac. `QEEPL_PAN_MODE=still` (pictures)
    /// and `raster` (Core Animation keeps each window as a bitmap) stay for
    /// measuring on a test copy.
    static let panMode = ProcessInfo.processInfo.environment["QEEPL_PAN_MODE"] ?? "live"
    private static var panStillsRest: TimeInterval { ProcessInfo.processInfo.environment["QEEPL_STILL_REST"].flatMap(Double.init) ?? 0.25 }

    /// Each frame of a pan or zoom turns up to two more windows in sight into
    /// their pictures (all at once would stall the first frame); a quarter
    /// second after the camera stops they are live again.
    private func stillsWhileMoving() {
        guard Self.panMode != "live", view.window != nil else { return }
        let seen = scrollView.contentView.bounds
        let scale = max(0.5, (view.window?.backingScaleFactor ?? 2) * min(1, scrollView.magnification))
        if Self.panMode == "raster" {
            for w in canvasWindows where !w.panRaster && !w.isParked && w.frame.intersects(seen) {
                w.layer?.rasterizationScale = (view.window?.backingScaleFactor ?? 2) * scrollView.magnification
                w.layer?.shouldRasterize = true
                w.panRaster = true
            }
            panStillWork?.cancel()
            let work = DispatchWorkItem { [weak self] in
                for w in self?.canvasWindows ?? [] where w.panRaster { w.layer?.shouldRasterize = false; w.panRaster = false }
            }
            panStillWork = work
            DispatchQueue.main.asyncAfter(deadline: .now() + Self.panStillsRest, execute: work)
            return
        }
        var made = 0
        // The window with the keyboard stays live: hidden, it would lose it.
        let typing = (view.window?.firstResponder as? NSView).flatMap { $0.enclosingCanvasWindow }
        for w in canvasWindows where made < 2 && w.panStill == nil && !w.isParked && !w.isBeingDragged
            && w !== typing && w.frame.intersects(seen) {
            w.showPanStill(scale: scale)
            made += 1
        }
        panStillWork?.cancel()
        let work = DispatchWorkItem { [weak self] in
            guard let self else { return }
            for w in self.canvasWindows where w.panStill != nil { w.dropPanStill() }
        }
        panStillWork = work
        DispatchQueue.main.asyncAfter(deadline: .now() + Self.panStillsRest, execute: work)
    }

    // MARK: - Low detail when zoomed far out

    static let lowDetailZoom: CGFloat = 0.5
    private(set) var lowDetail = false
    /// The resize cursor is on over a window's grip (`installGripCursorMonitor`).
    var gripCursorShown = false
    /// The cursor the canvas chose for the last event its monitor saw, reused
    /// once AppKit has handled that event (`settleCursor`).
    var lastCursorDecision: (time: TimeInterval, point: NSPoint, cursor: NSCursor?)?
    /// The canvas moving under a window carried to the screen edge (0.4.161).
    var edgePanTimer: Timer?
    var edgePanVelocity = CGVector.zero
    weak var edgePanWindow: CanvasWindowView?
    /// A line drawn to the edge (Nodes, 0.4.486) rides the pan like a window.
    var edgePanFollow: (() -> Void)?
    /// The camera before the edge pan of the drag going on.
    var edgePanStart: NSPoint?
    /// Looks after the drag going on (`watchDrag`).
    var dragWatch: Timer?
    weak var watchedDrag: CanvasWindowView?
    /// Since when the button is up with no mouse-up come.
    var buttonUpSince: Date?

    private var cursorRectsWork: DispatchWorkItem?
    private var cursorRectsZoom: CGFloat = 0

    func updateDetail() {
        let stallMark = StallWatch.begin("detail"); defer { StallWatch.end(stallMark) }
        // Resize grips are sized on screen, so their cursor rects follow the
        // zoom; refreshed once the camera rests, not every frame.
        if scrollView.magnification != cursorRectsZoom {
            cursorRectsZoom = scrollView.magnification
            cursorRectsWork?.cancel()
            let work = DispatchWorkItem { [weak self] in
                guard let self else { return }
                for w in self.canvasWindows {
                    w.window?.invalidateCursorRects(for: w)
                    if let text = (w.contentPane as? NotePane)?.textView { w.window?.invalidateCursorRects(for: text) }
                    // Terminals clip their I-beam to the grip-free area (0.4.91).
                    if let t = (w.contentPane as? TerminalPane)?.terminal { w.window?.invalidateCursorRects(for: t) }
                    if let t = (w.contentPane as? RemoteTerminalPane)?.terminal { w.window?.invalidateCursorRects(for: t) }
                    // Metal rasterises at the zoom it is seen at (0.4.354).
                    let term = (w.contentPane as? TerminalPane)?.terminal ?? (w.contentPane as? RemoteTerminalPane)?.terminal
                    (term as? PaneTerminalView)?.matchCanvasZoom()
                }
            }
            cursorRectsWork = work
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.3, execute: work)
        }
        let low = scrollView.magnification < Self.lowDetailZoom
        guard low != lowDetail else { return }
        lowDetail = low
        // Windows fall asleep (or wake) once the camera rests, two a frame,
        // the nearest first (01.12: all at once in the middle of a pinch, each
        // drawing its terminal on the CPU, the zoom stalled).
        detailQueue = canvasWindows.filter { $0.lowDetail != low }.map { Weak($0) }
        applyDetailWhenStill()
    }

    /// Main-thread time sleep and waking at the threshold take a frame.
    static let detailBudget: CFTimeInterval = 0.008

    private func applyDetailWhenStill() {
        let stallMark = StallWatch.begin("detail-still"); defer { StallWatch.end(stallMark) }
        guard !detailQueue.isEmpty, !detailWorkQueued else { return }
        detailWorkQueued = true
        DispatchQueue.main.asyncAfter(deadline: .now() + 1.0 / 60) { [weak self] in
            guard let self else { return }
            self.detailWorkQueued = false
            if self.lens != nil || Date().timeIntervalSince(self.cameraMovedAt) < 0.3
                || !RestWork.mayRun(keys: false) { return self.applyDetailWhenStill() }
            let seen = self.scrollView.contentView.bounds
            let middle = NSPoint(x: seen.midX, y: seen.midY)
            self.detailQueue.removeAll { $0.value == nil || $0.value?.lowDetail == self.lowDetail }
            self.detailQueue.sort {
                guard let a = $0.value, let b = $1.value else { return false }
                return hypot(a.frame.midX - middle.x, a.frame.midY - middle.y) < hypot(b.frame.midX - middle.x, b.frame.midY - middle.y)
            }
            // As many a frame as fit in `detailBudget`, at least one: a locked
            // window only changes its layer, one falling asleep draws its
            // terminal (till 23.12 two a frame, whatever they cost).
            RestWork.run {
                let start = CACurrentMediaTime()
                while !self.detailQueue.isEmpty {
                    self.detailQueue.removeFirst().value?.lowDetail = self.lowDetail
                    if CACurrentMediaTime() - start > Self.detailBudget { break }
                }
            }
            self.applyDetailWhenStill()
        }
    }

    // MARK: - Parking off-screen content

    private var parkWork: DispatchWorkItem?
    private var panStillWork: DispatchWorkItem?


    /// Unparks windows near the viewport at once (a whole screen of margin,
    /// so a pan reveals panes already painted); parks the rest only after the
    /// camera has been still for a moment, so a flight across the canvas does
    /// not toggle anything mid-way. The active window is never parked: a
    /// hidden view would lose keyboard focus.
    func updateParking() {
        applyParking(parkLeaving: false)
        parkWork?.cancel()
        let work = DispatchWorkItem { [weak self] in self?.applyParking(parkLeaving: true) }
        parkWork = work
        DispatchQueue.main.asyncAfter(deadline: .now() + 1.5, execute: work)
    }

    private func applyParking(parkLeaving: Bool) {
        let vis = scrollView.contentView.bounds
        let live = vis.insetBy(dx: -vis.width, dy: -vis.height)
        for w in canvasWindows {
            if w === activeWindow || w.frame.intersects(live) {
                w.isParked = false
            } else if parkLeaving {
                w.isParked = true
            }
        }
        if parkLeaving {
            let parked = canvasWindows.filter(\.isParked).count
            if parked != lastParkedCount {
                lastParkedCount = parked
                Log.info("park", "\(parked) of \(canvasWindows.count) windows parked off-screen")
            }
        }
    }

    private var lastParkedCount = 0

    func animateZoom(to zoom: CGFloat) {
        animator.fly(toCenter: camera().center, zoom: zoom)
    }

    func flyToWindow(_ w: CanvasWindowView, focus: Bool = true) {
        let padded = w.frame.insetBy(dx: -70, dy: -70)
        let viewport = scrollView.contentView.frame.size
        let fit = min(viewport.width / padded.width, viewport.height / padded.height)
        let zoom = min(1.0, fit)
        animator.fly(toCenter: CGPoint(x: w.frame.midX, y: w.frame.midY), zoom: zoom)
        activateWindow(w, raise: true, focus: focus)
        if !focus { view.window?.makeFirstResponder(worldView) }
    }

    func overview() {
        let windows = canvasWindows
        guard !windows.isEmpty else {
            animator.fly(toCenter: Self.worldCenter, zoom: 1)
            return
        }
        var union = windows[0].frame
        for w in windows.dropFirst() { union = union.union(w.frame) }
        union = union.insetBy(dx: -140, dy: -140)
        let viewport = scrollView.contentView.frame.size
        let fit = min(viewport.width / union.width, viewport.height / union.height)
        animator.fly(toCenter: CGPoint(x: union.midX, y: union.midY),
                     zoom: min(1.0, fit))
    }

    func handleSmartMagnify(_ event: NSEvent) {
        let worldPoint = seenWorldPoint(fromWindow: event.locationInWindow)
        if let hit = canvasWindows.reversed().first(where: { $0.frame.contains(worldPoint) }) {
            let viewport = scrollView.contentView.frame.size
            let padded = hit.frame.insetBy(dx: -70, dy: -70)
            let fit = min(1.0, min(viewport.width / padded.width, viewport.height / padded.height))
            if abs(camera().zoom - fit) < 0.06 {
                animator.fly(toCenter: worldPoint, zoom: 1)
            } else {
                flyToWindow(hit)
            }
        } else {
            if camera().zoom > 0.95 {
                overview()
            } else {
                animator.fly(toCenter: worldPoint, zoom: 1)
            }
        }
    }

    // MARK: - Window management

    @discardableResult
    func addTerminal(cwd: String? = nil, command: String? = nil, title: String? = nil,
                     frame: NSRect? = nil, focus: Bool = true, animate: Bool = true,
                     id: String = UUID().uuidString, replay: Data? = nil,
                     frozen: Bool = false, preserveFrame: Bool = false, restoring: Bool = false,
                     wake: String? = nil, live: PtyKeeper.Live? = nil,
                     locked: Bool = false) -> CanvasWindowView {
        // A shell that outlived the last Qeepl (0.4.195): nothing was cut,
        // nothing is typed into it, it just goes on.
        let frozen = frozen && live == nil
        // A Claude whose background work a restart cut starts with a prompt
        // about it; what it resumes stays the plain command (0.4.173).
        let pane = TerminalPane(cwd: cwd, command: live != nil ? nil
                                : frozen ? command : AgentWork.waking(command, wake: wake))
        pane.windowID = id
        if live == nil {
            if !frozen, let wake, !wake.isEmpty { pane.wakeMessage = AgentWork.wakeMessage(wake) }
            if restoring { pane.rememberResumeWhileStarting(command) }
        }
        let f = gridFrame(frame, kind: .terminal, preserveFrame: preserveFrame)
        let w = CanvasWindowView(id: id, kind: .terminal, contentPane: pane, frame: f)
        w.title = title ?? "zsh"
        pane.onTitleChange = { [weak w] t in
            guard let w, !t.isEmpty else { return }
            w.title = String(t.prefix(120))
        }
        pane.onProcessExit = { [weak self, weak w] in
            guard let self, let w else { return }
            Log.info("window", "terminal \(w.id.prefix(8)) shell exited")
            self.closeWindow(w, terminateProcess: false)
        }
        pane.windowID = id
        pane.onOutput = { [weak w, weak pane] data in
            guard let w else { return }
            RemoteBridge.shared.terminalOutput(id: w.id, data, typedAt: pane?.typedAt)
        }
        pane.onGeometryChange = { [weak w] in
            guard let w else { return }
            RemoteBridge.shared.terminalGeometryChanged(w)
        }
        pane.onBell = { [weak w] in
            guard let w, !w.isWatched, !w.hookDriven, !w.agentRuns() else { return }
            w.needsAttention = true
        }
        pane.onBurst = { [weak self] in self?.armAttentionTick() }
        pane.onUserInput = { [weak w] in
            w?.needsAttention = false
            w?.lastUsedAt = Date()
            w?.personSaw()
        }
        pane.onAgentEvent = { [weak w] e in
            w?.applyHookEvent(event: e["hook_event_name"] as? String ?? "", tool: e["tool_name"] as? String ?? "",
                              type: e["notification_type"] as? String ?? "", message: e["message"] as? String)
            // Its turn on the server ended: its spinners in a docked note stop.
            if let w, ["Stop", "SessionEnd"].contains(e["hook_event_name"] as? String ?? "") { w.controller?.stopSpinners(of: w.id) }
        }
        // Claude Code and Codex tell their state themselves (OSC 7501, 0.4.204).
        pane.onProgramStatus = { [weak w] state, kind, message in
            w?.applyProgramStatus(state: state, kind: kind, message: message)
        }
        // Locked before it is attached (0.4.135): attaching announces it to
        // a connected Mac, and a client that came back while the session was
        // still being restored got SPV and Trypillia unlocked.
        if frozen || locked { w.isLocked = true }
        // The other Mac gets the window with its history (0.4.365): announced
        // before the replay, a terminal restored after an update reached the
        // other Mac empty, and its mirror showed only what came after (06.12,
        // a backup run from the Pro looked blank there while it went on).
        let history = !(replay?.isEmpty ?? true)
        attach(w, focus: focus, animate: animate, announce: !history)
        if let replay, history {
            // Lay the pane out at its final size first: the engine must wrap
            // the replayed history at the same width it was written at.
            w.layoutSubtreeIfNeeded()
            pane.replaySaved(replay, live: live != nil)
            RemoteBridge.shared.windowOpened(w)
        }
        // A locked terminal comes back frozen: its last screen, no process.
        if let live {
            if replay == nil || replay!.isEmpty { w.layoutSubtreeIfNeeded() }
            pane.adopt(fd: live.fd, pid: live.pid, pending: live.pending,
                       cleanDetach: replay.map(TerminalPane.endsDetachedCleanly) ?? false,
                       savedCommand: command)
        } else if frozen {
            pane.freezeUnstarted()
        } else {
            pane.start()
        }
        Log.info("window", "terminal \(w.id.prefix(8)) open cwd=\(cwd ?? "~") cmd=\(live != nil ? "live \(live!.pid)" : command ?? "-")"
            + (replay != nil ? " replay=\(replay!.count)b" : ""))
        Telemetry.shared.track("window_open",
                               ["kind": "terminal", "restored": !animate])
        return w
    }

    @discardableResult
    func addNote(text: String = "", title: String? = nil, frame: NSRect? = nil,
                 focus: Bool = true, animate: Bool = true,
                 id: String = UUID().uuidString, color: String? = nil,
                 preserveFrame: Bool = false, created: Date? = nil, agent: Bool? = nil) -> CanvasWindowView {
        let pane = NotePane(text: text, agent: agent)
        if let created { pane.createdAt = created }
        let f = gridFrame(frame, kind: .note, preserveFrame: preserveFrame)
        let w = CanvasWindowView(id: id, kind: .note, contentPane: pane, frame: f)
        // A title saved before 0.4.343 could be the markup of an agent block.
        w.title = title.flatMap { NotePane.isMarkupTitle($0) ? nil : $0 } ?? NotePane.titleFrom(text: text)
        pane.noteID = id
        pane.onTextChange = { [weak self, weak w, weak pane] t in
            guard let self, let w else { return }
            w.title = NotePane.titleFrom(text: t)
            // On disk within a quarter second (0.4.99), not only with the
            // next session save.
            let agent = pane?.applyingExternal == true && pane?.externalByPerson != true
            NoteJournal.shared.textChanged(w.id, t, source: agent ? "agent" : "user")
            self.scheduleSessionSave()
            NoteShare.shared.noteChanged(noteID: w.id) { pane?.sharePayload }
            self.noteSync.ownChanged(w)
        }
        let applyTint = { [weak w, weak pane] in
            guard let w, let pane else { return }
            let c = Theme.noteColor(pane.colorId)
            w.applyNoteTint(background: c.background, text: c.text)
        }
        pane.onColorChange = { [weak self, weak pane, weak w] in
            applyTint()
            self?.scheduleSessionSave()
            NoteShare.shared.noteChanged(noteID: id) { pane?.sharePayload }
            if let w { self?.noteSync.ownChanged(w) }
        }
        pane.onMetaChange = { [weak self, weak w] in
            if let w { self?.noteSync.ownChanged(w) }
        }
        pane.applyColor(color)
        applyTint()
        attach(w, focus: focus, animate: animate)
        // Task dates from the first moment, not the first edit; a shared
        // note sends them to its page once at open (0.4.114).
        NoteJournal.shared.trackTasks(id, text)
        if NoteShare.shared.isShared(id) {
            NoteShare.shared.noteChanged(noteID: id) { [weak pane] in pane?.sharePayload }
        }
        Log.info("window", "note \(w.id.prefix(8)) open")
        Telemetry.shared.track("window_open", ["kind": "note", "restored": !animate])
        noteSync.ownChanged(w)
        return w
    }

    // MARK: - Canvas text (tool T)

    var textItems: [CanvasTextItem] {
        textLayer.subviews.compactMap { $0 as? CanvasTextItem }
    }

    @discardableResult
    func addTextItem(text: String = "", at origin: NSPoint,
                     id: String = UUID().uuidString, edit: Bool = true) -> CanvasTextItem {
        let item = CanvasTextItem(text: text, origin: origin, id: id)
        item.onChanged = { [weak self, weak item] in
            self?.scheduleSessionSave()
            if let item { RemoteBridge.shared.textChanged(item) }
        }
        item.onFinished = { [weak self] it in
            it.removeFromSuperview()
            self?.scheduleSessionSave()
            RemoteBridge.shared.textClosed(it)
        }
        item.onEditEnded = { [weak self] in
            guard let self, self.tool == .text else { return }
            self.setTool(.cursor)
        }
        textLayer.addSubview(item)
        if edit { item.beginEditing() }
        scheduleSessionSave()
        return item
    }

    private func attach(_ w: CanvasWindowView, focus: Bool, animate: Bool, announce: Bool = true) {
        onWindowAttachedForTests?(w)
        w.controller = self
        worldView.addSubview(w, positioned: .below, relativeTo: textLayer)
        w.lowDetail = lowDetail
        invalidateWindowsCache()
        if animate { w.animateIn() }
        if focus {
            if animate { flyToWindow(w) }
            else { activateWindow(w, raise: false, focus: true) }
            view.window?.makeFirstResponder(w.contentPane.creationFocusTarget)
        }
        scheduleSessionSave()
        if announce { RemoteBridge.shared.windowOpened(w) }
    }

    /// Adds a mirror of a remote terminal: same chrome, but never part of
    /// the saved session (the host owns it).
    func attachMirror(_ w: CanvasWindowView) {
        // One canvas on both Macs (0.4.140): a mirror stands exactly where its
        // window stands on the other Mac. When it lands on a window here, one
        // of the two Macs moves its own window aside (`resolveMirrorOverlaps`).
        w.controller = self
        worldView.addSubview(w, positioned: .below, relativeTo: textLayer)
        w.lowDetail = lowDetail
        invalidateWindowsCache()
        w.animateIn()
        scheduleMirrorOverlapCheck()
        scheduleDormantLinkCheck()
        // A reconnect brings the other Mac's windows back as new views: the
        // seam drew them asleep while they waited and must wake with them
        // (a moon on a live terminal after the Air's restart).
        // It is docked as the old view was: without the flag its lock, which
        // comes right after, left the seam drawing it awake (two
        // sleeping windows, a dashed rail on one side only).
        syncLinkedFlags()
        linkLayer.refresh()
    }

    func mirrorsRemoved() {
        if activeWindow?.kind == .remote { activeWindow = nil }
    }

    /// A note of the other Mac left the canvas (0.4.125).
    func mirrorWindowRemoved(_ w: CanvasWindowView) {
        guard activeWindow === w else { return }
        activeWindow = nil
        view.window?.makeFirstResponder(worldView)
    }

    func closeWindow(_ w: CanvasWindowView, terminateProcess: Bool = true,
                     closeOnHost: Bool = true, archive: Bool = true) {
        guard !w.isClosing, w.superview === worldView else { return }
        // Closing a mirror closes the real terminal on the host; the mirror
        // goes away with the host's close broadcast (confirmed). Close All
        // passes closeOnHost: false; clearing this canvas must not kill the
        // other Mac's layout.
        if w.kind == .remote, closeOnHost, let hostID = RemoteClient.shared.hostID(of: w),
           RemoteClient.shared.requestCloseHostWindow(for: w) {
            // ⌘Z here asks the host for it back.
            pushStep(.closedThere(id: hostID, note: false, peer: nil))
            return
        }
        // A note of the other Mac is closed (archived) there; Close All
        // only stops showing it (0.4.125).
        if w.isNoteMirror {
            if closeOnHost {
                if let m = noteSync.mirror(for: w) { pushStep(.closedThere(id: m.id, note: true, peer: m.peerID)) }
                noteSync.closeMirror(w)
            } else {
                noteSync.dropMirror(w)
            }
            return
        }
        w.cancelDrag()
        // ⌘Z / ⌘⇧T bring it back (0.4.203).
        rememberClosed(w)
        // Its picker goes with it (0.4.160: focus leaving no longer ends it).
        if notePicker.host === w {
            notePicker.host = nil
            notePicker.dismiss()
        }
        // A note keeps its text in the archive (0.4.93), whoever closes it.
        if archive { archiveNote(w) }
        w.isClosing = true
        if links.contains(where: { $0.has(w.id) }) {
            links.removeAll { $0.has(w.id) }
            linksChanged()
        }
        w.isSelected = false
        w.setActive(false)
        invalidateWindowsCache()
        Log.info("window", "\(w.kind.rawValue) \(w.id.prefix(8)) close")
        Telemetry.shared.track("window_close", ["kind": w.kind.rawValue])
        if terminateProcess, let pane = w.contentPane as? TerminalPane {
            pane.terminate()
        }
        // A deliberately closed terminal is gone for good; its saved history
        // must not haunt a future window that reuses the id. Profile switches
        // tear windows down without closeWindow, keeping their files.
        if w.kind == .terminal { session.deleteScrollback(for: w.id) }
        RemoteBridge.shared.windowClosed(w)
        noteSync.ownClosed(w)
        if w.kind == .remote { RemoteClient.shared.mirrorClosedLocally(w.id) }
        if activeWindow === w {
            activeWindow = nil
            view.window?.makeFirstResponder(worldView)
        }
        scheduleSessionSave()
        w.animateOut { [weak self] in
            w.removeFromSuperview()
            guard let self else { return }
            if self.activeWindow == nil, let top = self.canvasWindows.last {
                self.activateWindow(top, raise: false, focus: true)
            }
            self.scheduleSessionSave()
        }
    }

    func activateWindow(_ w: CanvasWindowView, raise: Bool, focus: Bool) {
        guard !w.isClosing, !w.isLocked else { return }
        w.lastUsedAt = Date()
        // Activating a window outside the multi-selection dissolves it; a
        // click inside the selection keeps the group (so it can be dragged).
        if !w.isSelected {
            for s in canvasWindows where s.isSelected { s.isSelected = false }
        }
        // A parked pane is hidden; it must be live before it takes focus.
        w.isParked = false
        if activeWindow !== w {
            activeWindow?.setActive(false)
            w.setActive(true)
            activeWindow = w
        }
        if raise, worldView.subviews.last(where: { $0 is CanvasWindowView }) !== w {
            // Above every other window, but always below the text layer.
            worldView.addSubview(w, positioned: .below, relativeTo: textLayer)
            w.lowDetail = lowDetail
        }
        if focus {
            // Only an already active Qeepl takes the keyboard. Background
            // agent commands must never activate the app over the user's work.
            if NSApp.isActive { view.window?.makeKey() }
            view.window?.makeFirstResponder(w.focusTarget)
            w.needsAttention = false
            if NSApp.isActive { w.personSaw() }
        }
    }

    /// A plain click on a window of a selection of several ends it (20.12: it
    /// stayed lit until a click outside it). Inside the window at once. Its
    /// header, and all of it with the Select tool, also carries the group:
    /// there the click ends it on the release, unless the windows were moved.
    func plainPress(on w: CanvasWindowView, header: Bool) {
        guard w.isSelected else { return }
        guard header || tool == .select else { return endSelection(clicked: w) }
        DispatchQueue.main.async { [weak self, weak w] in
            // What the window holds took the press: no drag, no release to wait for.
            if let self, let w, !w.isBeingMoved { self.endSelection(clicked: w) }
        }
    }

    /// With the Select tool the clicked window stays selected, alone.
    func endSelection(clicked w: CanvasWindowView) {
        for s in canvasWindows where s.isSelected && !(tool == .select && s === w) { s.isSelected = false }
    }

    /// Click on empty canvas: no window is highlighted any more, so two-finger
    /// scrolling pans everywhere instead of scrolling the last terminal.
    func deselectAll() {
        for s in canvasWindows where s.isSelected { s.isSelected = false }
        if let active = activeWindow {
            active.setActive(false)
            activeWindow = nil
        }
    }

    /// Shared click selection, independent of the content pane's responder.
    func selectWindow(_ w: CanvasWindowView, extendingSelection: Bool) {
        guard !w.isLocked else { return }
        if extendingSelection {
            if !canvasWindows.contains(where: { $0.isSelected }), let activeWindow {
                activeWindow.isSelected = true
            }
            w.isSelected.toggle()
            if !w.isSelected {
                if activeWindow === w, let remaining = canvasWindows.last(where: { $0.isSelected }) {
                    activateWindow(remaining, raise: false, focus: false)
                }
                return
            }
        }
        activateWindow(w, raise: true, focus: false)
        w.isSelected = true
    }

    var windowsToClose: [CanvasWindowView] {
        let selected = canvasWindows.filter { $0.isSelected }
        if !selected.isEmpty { return selected }
        if let focused = canvasWindow(containing: view.window?.firstResponder) { return [focused] }
        return activeWindow.map { [$0] } ?? []
    }

    /// Group drag: the grabbed window leads (and snaps), the rest of the
    /// selection follows by the same delta.
    func moveOtherSelected(by delta: NSPoint, excluding leader: CanvasWindowView) {
        for w in selectionMovers(leader) where w !== leader {
            w.frame = w.frame.offsetBy(dx: delta.x, dy: delta.y)
        }
    }

    /// The selected windows and everything docked to them (0.4.426): a
    /// selected terminal used to leave its docked note behind and tear the dock.
    func selectionWithDocks() -> [CanvasWindowView] {
        var out: [CanvasWindowView] = []
        for s in canvasWindows where s.isSelected {
            for m in dockedGroup(of: s) where !out.contains(where: { $0 === m }) { out.append(m) }
        }
        return out
    }

    /// What moves with `w`: the selection with its docks while `w` is in it.
    func selectionMovers(_ w: CanvasWindowView) -> [CanvasWindowView] {
        guard w.isSelected else { return [w] }
        return dragSelection.contains(where: { $0 === w }) ? dragSelection : selectionWithDocks()
    }

    /// Option+drag on empty canvas: rubber-band selection (world rect).
    func updateMarquee(_ rect: NSRect) {
        snapOverlay.marqueeRect = snapOverlay.convert(rect, from: worldView)
        for w in canvasWindows {
            let inRect = !w.isLocked && w.frame.intersects(rect)
            if w.isSelected != inRect { w.isSelected = inRect }
        }
    }

    func endMarquee() {
        snapOverlay.marqueeRect = nil
        if let last = canvasWindows.last(where: { $0.isSelected }) {
            activateWindow(last, raise: false, focus: false)
        }
    }

    func liftWindowForDrag(_ w: CanvasWindowView) {
        // Carried, the windows go over everything, the docks' seams and knobs
        // too (11.12: a sleeping dock's knobs were drawn over the window in
        // the hand). The dragged one last, on top.
        let carried = dragGroup.map(\.window) + dragSelection.filter { $0 !== w } + [w]
        restack(carried, onTop: true)
        liftedForDrag = carried
        activateWindow(w, raise: true, focus: tool != .select)
        if tool == .select { view.window?.makeFirstResponder(worldView) }
    }

    /// Back under the text layer once dropped, still over the other windows.
    func lowerCarriedWindows() {
        guard !liftedForDrag.isEmpty else { return }
        restack(liftedForDrag, onTop: false)
        liftedForDrag = []
    }

    /// Puts windows over everything on the canvas, or back under the text
    /// layer, in their order (the last on top), keeping the keyboard where it was.
    private func restack(_ windows: [CanvasWindowView], onTop: Bool) {
        let responder = view.window?.firstResponder
        for m in windows where m.superview === worldView {
            worldView.addSubview(m, positioned: onTop ? .above : .below, relativeTo: onTop ? nil : textLayer)
        }
        if let r = responder as? NSView, r.window === view.window, view.window?.firstResponder !== r {
            view.window?.makeFirstResponder(r)
        }
    }

    func windowMetadataChanged() {
        refreshWindowSearch(moveCamera: false)
        scheduleSessionSave()
    }

    /// Any window frame change (drag, resize, programmatic): local terminals
    /// are mirrored to remote subscribers, a dragged mirror moves its host
    /// window; session autosave is already debounced elsewhere.
    func canvasWindowFrameDidChange(_ w: CanvasWindowView) {
        // A regap moves every window each frame: the minimap and the links
        // are redrawn once per frame by the regap itself (0.4.489: here, once
        // per window, the animation stuttered on a full canvas).
        if regapping {
            if w.isParked {
                let vis = scrollView.contentView.bounds
                if w.frame.intersects(vis.insetBy(dx: -vis.width, dy: -vis.height)) { w.isParked = false }
            }
            return
        }
        minimap.contentChanged()
        if links.contains(where: { $0.has(w.id) }) {
            linkLayer.refresh()
            if !regapping {
                movedLinkWindows.insert(w.id)
                scheduleLinkValidation()
            }
        } else if remoteLinks.contains(where: { $0.has(w.id) }) {
            linkLayer.refresh()
        }
        // Moved into view by IPC or the other Mac while parked: wake now,
        // not on the next camera move.
        if w.isParked {
            let vis = scrollView.contentView.bounds
            if w.frame.intersects(vis.insetBy(dx: -vis.width, dy: -vis.height)) { w.isParked = false }
        }
        if w.isNoteMirror {
            noteSync.mirrorFrameChanged(w)
        } else if w.kind == .remote {
            RemoteClient.shared.mirrorFrameChanged(w)
        } else {
            RemoteBridge.shared.windowFrameChanged(w)
            noteSync.ownFrameChanged(w)
            // Moved onto a window of the other Mac (a script, a resize): one
            // of the two gives way (0.4.140). A drag waits for its drop.
            if !w.isBeingDragged, canvasWindows.contains(where: { $0.isMirror }) { scheduleMirrorOverlapCheck() }
        }
    }

    func orderedForCycling() -> [CanvasWindowView] {
        canvasWindows.filter { !$0.isLocked }.sorted {
            if abs($0.frame.minX - $1.frame.minX) > 1 { return $0.frame.minX < $1.frame.minX }
            return $0.frame.minY < $1.frame.minY
        }
    }

    /// All framed panes share one spatial order. Keeping focus on the canvas
    /// allows repeated plain Tabs; Ctrl+Tab continues input in the next pane.
    func cycleWindow(_ delta: Int, focus: Bool = true) {
        let ordered = orderedForCycling()
        guard !ordered.isEmpty else { return }
        var index = delta > 0 ? 0 : ordered.count - 1
        if let active = activeWindow, let i = ordered.firstIndex(where: { $0 === active }) {
            index = (i + delta + ordered.count) % ordered.count
        }
        flyToWindow(ordered[index], focus: focus)
    }

    // MARK: - Menu actions

    /// All creation paths share attach's animation, camera flight and focus.
    @objc func newTerminalAction(_ sender: Any?) { newTerminalByPerson(frame: nil) }

    @objc func newNoteAction(_ sender: Any?) { newNoteByPerson(frame: nil) }

    /// Cmd+W: selected windows, else the focused/active window of any kind.
    /// A note with text still asks first.
    @objc func closeActiveWindowAction(_ sender: Any?) {
        if let item = focusedTextItem {
            item.onFinished?(item)
            view.window?.makeFirstResponder(worldView)
            return
        }
        let targets = windowsToClose
        if targets.count > 1 {
            Log.info("window", "close \(targets.count) selected windows")
            Telemetry.shared.track("close_selected", ["windows": targets.count])
        }
        let archived = targets.filter { closeWindowInteractively($0, tells: targets.count == 1) }.map(\.id)
        // Each note told of itself alone, and Undo brought back only the last.
        if targets.count > 1, !archived.isEmpty { tellArchived(archived) }
    }

    /// Red dot / Cmd+W. A note with text goes to the archive (0.4.93) and
    /// comes back with Option+Cmd+N, so closing no longer asks. Only when the
    /// archive cannot be written does the old warning return: one slip of
    /// the hand once deleted a real note.
    /// True when a note of this Mac went to the archive.
    @discardableResult
    func closeWindowInteractively(_ w: CanvasWindowView, tells: Bool = true) -> Bool {
        if w.kind == .note, !w.isNoteMirror, let pane = w.contentPane as? NotePane,
           !pane.text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            if archiveNote(w) {
                closeWindow(w, archive: false)
                if tells { tellArchived([w.id]) }
                return true
            }
            let alert = NSAlert()
            alert.messageText = L("Close the note “%@”?", w.title)
            alert.informativeText = L("The archive could not be saved, so its text is deleted with it.")
            alert.addButton(withTitle: L("Close Note"))
            alert.addButton(withTitle: L("Cancel"))
            guard alert.runModal() == .alertFirstButtonReturn else { return false }
            closeWindow(w, archive: false)
            return false
        }
        closeWindow(w)
        return false
    }

    private func tellArchived(_ ids: [String]) {
        let words = ids.count == 1 ? L("Note archived. \u{2325}\u{2318}N brings it back")
            : L("%d notes archived", ids.count)
        Toast.shared.show(words, kind: .success, duration: 5, button: ToastButton(title: L("Undo")) { [weak self] in
            for id in ids { self?.reopenClosed(id: id) }
        })
    }

    /// Clears the whole canvas after an explicit confirmation: terminals kill
    /// their processes, mirrors just stop showing (the host keeps its windows).
    @objc func closeAllWindowsAction(_ sender: Any?) {
        let windows = canvasWindows
        guard !windows.isEmpty else { return }
        let terminals = windows.filter { $0.kind == .terminal }.count
        let mirrors = windows.filter { $0.isMirror }.count
        let alert = NSAlert()
        alert.messageText = L("Close all %d windows?", windows.count)
        var info = L("The canvas is cleared.")
        if terminals > 0 {
            info += " " + (terminals == 1 ? L("1 terminal will quit.") : L("%d terminals will quit.", terminals))
        }
        if mirrors > 0 {
            info += " " + L("Mirrors only stop showing: the other Mac keeps its windows.")
        }
        alert.informativeText = info
        alert.addButton(withTitle: L("Close All"))
        alert.addButton(withTitle: L("Cancel"))
        guard alert.runModal() == .alertFirstButtonReturn else { return }
        for w in windows { closeWindow(w, closeOnHost: false) }
        Log.info("window", "closed all \(windows.count) windows")
        Telemetry.shared.track("close_all", ["windows": windows.count])
    }

    @objc func zoomInAction(_ sender: Any?) { animateZoom(to: camera().zoom * 1.45) }
    @objc func zoomOutAction(_ sender: Any?) { animateZoom(to: camera().zoom / 1.45) }
    @objc func zoomActualAction(_ sender: Any?) { animateZoom(to: 1) }
    @objc func overviewAction(_ sender: Any?) { overview() }
    @objc func nextWindowAction(_ sender: Any?) { cycleWindow(1) }
    @objc func previousWindowAction(_ sender: Any?) { cycleWindow(-1) }

    func validateMenuItem(_ menuItem: NSMenuItem) -> Bool {
        switch menuItem.action {
        case #selector(closeActiveWindowAction(_:)):
            return focusedTextItem != nil || !windowsToClose.isEmpty
        case #selector(closeAllWindowsAction(_:)):
            return !canvasWindows.isEmpty
        case #selector(nextWindowAction(_:)), #selector(previousWindowAction(_:)):
            return canvasWindows.count > 1
        case #selector(toggleEdgeGlowAction(_:)):
            menuItem.state = EdgeGlow.enabled ? .on : .off
            return true
        case #selector(toggleToolsAction(_:)):
            menuItem.state = CanvasChrome.showsTools ? .on : .off
            return true
        case #selector(toggleMinimapAction(_:)):
            menuItem.state = CanvasChrome.showsMinimap ? .on : .off
            return true
        default:
            return true
        }
    }

}
