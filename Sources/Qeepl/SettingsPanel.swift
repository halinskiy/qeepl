import AppKit
import QuartzCore

/// Settings as a panel at the right edge of the canvas (0.4.333), the mirror
/// of What's New on the left. What were windows and dialogs of their own are
/// pages of it: Terminal Presets and each preset, the bot, Note Sharing,
/// Folder Access, Profiles, Controls. A page deeper comes in as its own card
/// over the one before; the cards under it step left, a little smaller and
/// darker, so their edges stay in sight and a click on one goes back there.
/// The arrow in a card's header and Esc go back a step, ✕ and a click on
/// the canvas close it all. Every change applies at once; agents change the
/// same values (IPC `settings`, MCP `qeepl_settings`) and an open page shows them.

enum SettingsPage: Equatable {
    case root, wallpaper, theme, loading, presets, preset(Int), bot, sharing, canvasSharing, folders, profiles, newProfile, renameProfile, deleteProfile, controls, pro, admin

    /// What Pro this page sets up; on Free it opens the Pro page instead.
    var feature: ProFeature? {
        switch self {
        case .presets, .preset: return .presets
        case .bot: return .bot
        case .sharing: return .sharing
        case .canvasSharing: return .canvas
        case .profiles, .newProfile, .renameProfile, .deleteProfile: return .profiles
        default: return nil
        }
    }

    /// The page that opens for it now.
    var opened: SettingsPage { feature != nil && !Licensing.pro ? .pro : self }

    /// Its name for IPC (`bench-settings`), as in "preset:2".
    var name: String {
        switch self {
        case .root: return "root"
        case .wallpaper: return "wallpaper"
        case .theme: return "theme"
        case .loading: return "loading"
        case .presets: return "presets"
        case .preset(let i): return "preset:\(i)"
        case .bot: return "bot"
        case .sharing: return "sharing"
        case .canvasSharing: return "canvas-sharing"
        case .folders: return "folders"
        case .profiles: return "profiles"
        case .newProfile: return "new-profile"
        case .renameProfile: return "rename-profile"
        case .deleteProfile: return "delete-profile"
        case .controls: return "controls"
        case .pro: return "pro"
        case .admin: return "admin"
        }
    }

    init?(name: String) {
        if name.hasPrefix("preset:"), let i = Int(name.dropFirst(7)) { self = .preset(i); return }
        let all: [SettingsPage] = [.root, .wallpaper, .theme, .loading, .presets, .bot, .sharing, .canvasSharing, .folders, .profiles, .newProfile,
                                   .renameProfile, .deleteProfile, .controls, .pro, .admin]
        guard let page = all.first(where: { $0.name == name }) else { return nil }
        self = page
    }

    /// The pages from the root to this one, for a deep link.
    var path: [SettingsPage] {
        if opened != self { return [.root, opened] }
        switch self {
        case .root: return [.root]
        case .preset: return [.root, .presets, self]
        case .newProfile, .renameProfile, .deleteProfile: return [.root, .profiles, self]
        default: return [.root, self]
        }
    }
}

@MainActor
final class SettingsPanel: NSView, CursorProviding {
    static let width: CGFloat = 420
    static let margin: CGFloat = 12
    static let header = PanelHeader.height
    /// How far each card under the top one shows on its left, how much
    /// smaller and how much darker it gets per step.
    static let step: CGFloat = 22
    static let shrink: CGFloat = 0.035
    static let darken: Float = 0.12
    /// Room on the left of the cards for the edges of those under the top one.
    static let peekRoom: CGFloat = 80
    static let ease = CAMediaTimingFunction(controlPoints: 0.32, 0.72, 0, 1)

    weak var canvas: CanvasViewController?
    private(set) var cards: [SettingsCard] = []
    var pages: [SettingsPage] { cards.map(\.page) }
    private(set) var isOpen = false
    let presets = PresetsEditor()

    // What the pages remember while the panel is open.
    var botLink: URL?
    /// The bot's setup, step by step: @BotFather opened, the token pasted
    /// (kept here only, until Connect checks it), checked and its name,
    /// Start pressed in Telegram, the last thing that failed.
    var botOpened = false
    var botToken: String?
    var botChecking = false
    var botName: String?
    var botWaiting = false
    var botError: String?
    /// Sharing's setup the same way: Cloudflare opened, the token pasted,
    /// the step under way (`sharingStatus`), the last failure.
    var sharingOpened = false
    var sharingToken: String?
    var sharingError: String?
    var sharingStatus: String?
    /// The Pro page's last word: waiting for the payment, a key that failed.
    var proStatus: String?
    var proBusy = false
    var sharingBusy = false
    var readableFolders: [String]?
    /// Share Note waits for sharing to be set up, then goes on.
    var sharingDone: ((Bool) -> Void)?

    private var clickMonitor: Any?
    private var keyMonitor: Any?
    private var timer: Timer?
    private var observers: [NSObjectProtocol] = []
    private var drawnGround = ""
    private var signature = ""
    private var ownsWheel = false

    override var isFlipped: Bool { true }
    override var acceptsFirstResponder: Bool { true }

    override init(frame: NSRect) {
        super.init(frame: frame)
        isHidden = true
        presets.onChange = { [weak self] in
            self?.rebuild { page in
                if case .preset = page { return true }
                return page == .presets || page == .root
            }
        }
    }

    required init?(coder: NSCoder) { fatalError("not used") }

    static var reduceMotion: Bool { NSWorkspace.shared.accessibilityDisplayShouldReduceMotion }

    // MARK: Opening and closing

    /// Opens on `path` (the root first) in `host`, or, open already, goes to it.
    func open(_ path: [SettingsPage], in host: NSView, animated: Bool = true) {
        let path = path.isEmpty ? [.root] : path
        if superview !== host { removeFromSuperview(); host.addSubview(self) }
        else { host.addSubview(self, positioned: .above, relativeTo: nil) }
        place(in: host)
        if isOpen {
            goTo(path, animated: animated)
            return
        }
        presets.reload()
        cards.forEach { $0.removeFromSuperview() }
        cards = []
        for page in path { addCard(page) }
        applyDepths(animated: false)
        isHidden = false
        isOpen = true
        if animated, !Self.reduceMotion, let top = cards.last {
            let off = Self.offTransform(width: top.bounds.width)
            Self.animate(top.layer, "transform", from: NSValue(caTransform3D: off), to: NSValue(caTransform3D: CATransform3DIdentity),
                         duration: 0.22, timing: CAMediaTimingFunction(name: .easeOut))
            for card in cards {
                Self.animate(card.layer, "opacity", from: 0 as Float, to: 1 as Float, duration: 0.22,
                             timing: CAMediaTimingFunction(name: .easeOut))
            }
        }
        focus(cards.last)
        startWatching()
        Telemetry.shared.track("settings_open", ["page": path.last?.name ?? "root"])
    }

    /// The panel's frame in `host`: under the update banner while it shows,
    /// as the tools are, so the banner never covers the panel's header.
    /// The whole height of the canvas, over the tools and the update banner (08.12: under the banner it
    /// came out short and low).
    static func frame(in host: NSRect) -> NSRect {
        let w = min(width, max(260, host.width - 2 * margin))
        return NSRect(x: host.width - margin - w - peekRoom, y: margin,
                      width: w + peekRoom, height: max(200, host.height - 2 * margin))
    }

    func place(in host: NSView, animated: Bool = false) {
        let target = Self.frame(in: host.bounds)
        autoresizingMask = [.minXMargin, .height]
        guard animated, isOpen, !Self.reduceMotion else { frame = target; return }
        NSAnimationContext.runAnimationGroup { ctx in
            ctx.duration = 0.25
            animator().frame = target
        }
    }

    /// Closes the whole stack; the cards slide out to the right.
    func close(animated: Bool = true) {
        guard isOpen else { return }
        endEditing()
        isOpen = false
        stopWatching()
        if let w = window, let r = w.firstResponder as? NSView, r === self || r.isDescendant(of: self) {
            w.makeFirstResponder(nil)
        }
        sharingDone = nil
        let leaving = cards
        cards = []
        let duration = animated && !Self.reduceMotion ? 0.18 : 0
        for card in leaving {
            card.leaving = true
            let off = CATransform3DConcat(card.layer?.transform ?? CATransform3DIdentity,
                                          CATransform3DMakeTranslation(card.bounds.width + 24, 0, 0))
            Self.animate(card.layer, "transform", to: NSValue(caTransform3D: off), duration: duration,
                         timing: CAMediaTimingFunction(name: .easeIn))
            Self.animate(card.layer, "opacity", to: 0 as Float, duration: duration, timing: CAMediaTimingFunction(name: .easeIn))
        }
        DispatchQueue.main.asyncAfter(deadline: .now() + duration + 0.02) { [weak self] in
            leaving.forEach { $0.removeFromSuperview() }
            guard let self, !self.isOpen else { return }
            self.isHidden = true
            self.presets.reload()
        }
    }

    // MARK: Pages

    /// A page deeper, as a card over the others.
    func push(_ page: SettingsPage, animated: Bool = true) {
        guard isOpen else { return }
        let page = page.opened
        endEditing()
        let card = addCard(page)
        if animated, !Self.reduceMotion {
            Self.animate(card.layer, "transform", from: NSValue(caTransform3D: Self.offTransform(width: card.bounds.width)),
                         to: NSValue(caTransform3D: CATransform3DIdentity), duration: 0.34, timing: Self.ease)
        }
        applyDepths(animated: animated)
        focus(card)
    }

    /// Back a step, or closed from the root.
    func back() {
        if cards.count > 1 { back(to: cards.count - 2) } else { close() }
    }

    /// Back to the card at `index`: the ones over it slide out to the right.
    func back(to index: Int, animated: Bool = true) {
        guard isOpen, index >= 0, index < cards.count - 1 else { return }
        endEditing()
        let gone = Array(cards[(index + 1)...])
        cards.removeLast(cards.count - index - 1)
        let duration = animated && !Self.reduceMotion ? 0.3 : 0
        for card in gone {
            card.leaving = true
            let off = Self.offTransform(width: card.bounds.width)
            Self.animate(card.layer, "transform", to: NSValue(caTransform3D: off), duration: duration, timing: Self.ease)
        }
        DispatchQueue.main.asyncAfter(deadline: .now() + duration + 0.02) { gone.forEach { $0.removeFromSuperview() } }
        // What the page below shows may have changed up there.
        if let top = cards.last { rebuildCard(top) }
        applyDepths(animated: animated)
        focus(cards.last)
    }

    /// From the stack there is to `path`: back to what they share, then deeper.
    func goTo(_ path: [SettingsPage], animated: Bool = true) {
        var shared = 0
        while shared < min(path.count, cards.count), path[shared] == cards[shared].page { shared += 1 }
        if shared == 0 {
            close(animated: false)
            if let host = superview { open(path, in: host, animated: animated) }
            return
        }
        if shared < cards.count { back(to: shared - 1, animated: animated) }
        for page in path[shared...] { push(page, animated: animated) }
    }

    @discardableResult
    private func addCard(_ page: SettingsPage) -> SettingsCard {
        let parent = cards.last.map { title(of: $0.page) }
        let card = SettingsCard(page: page, title: title(of: page),
                                subtitle: parent ?? "Qeepl \(Changelog.currentVersion)", isRoot: cards.isEmpty)
        card.frame = NSRect(x: Self.peekRoom, y: 0, width: bounds.width - Self.peekRoom, height: bounds.height)
        card.autoresizingMask = [.height]
        card.onBack = { [weak self] in self?.back() }
        card.onClose = { [weak self] in self?.close() }
        addSubview(card)
        cards.append(card)
        card.layoutSubtreeIfNeeded()
        card.setContent(pageView(for: page))
        return card
    }

    func title(of page: SettingsPage) -> String {
        switch page {
        case .root: return L("Settings")
        case .wallpaper: return L("Wallpaper")
        case .theme: return L("Color Theme")
        case .loading: return L("Animation")
        case .presets: return L("Terminal Presets")
        case .preset(let id):
            let name = presets.index(ofID: id).map { presets.rows[$0].name } ?? ""
            return name.isEmpty ? L("New Preset") : name
        case .bot: return Self.botTitle
        case .sharing: return L("Note Sharing")
        case .canvasSharing: return L("Canvas Sharing")
        case .folders: return L("Folder Access")
        case .profiles: return L("Profiles")
        case .newProfile: return L("New Profile")
        case .renameProfile: return L("Rename Profile")
        case .deleteProfile: return L("Delete Profile")
        case .controls: return L("Controls")
        case .pro: return L("Qeepl Pro")
        case .admin: return L("Admin")
        }
    }

    /// Draws the pages that `matching` picks again, each where it was scrolled;
    /// not a page whose field is being typed in.
    func rebuild(_ matching: (SettingsPage) -> Bool) {
        for card in cards where matching(card.page) { rebuildCard(card) }
    }

    func rebuildCard(_ card: SettingsCard) {
        if let editor = window?.firstResponder as? NSView, editor.isDescendant(of: card),
           window?.firstResponder is NSText { return }
        card.title = title(of: card.page)
        card.setContent(pageView(for: card.page))
    }

    func refreshValues() {
        for card in cards { card.pageView?.refreshValues() }
    }

    // MARK: The stack's look

    /// A card `depth` steps under the top one: smaller about its right
    /// middle, then left so that `step` of it shows beside the card above.
    static func transform(depth: Int, size: NSSize, anchor: CGPoint) -> CATransform3D {
        guard depth > 0 else { return CATransform3DIdentity }
        let d = CGFloat(depth), s = 1 - shrink * d
        var t = CATransform3DMakeScale(s, s, 1)
        t.m41 = (1 - s) * (size.width - anchor.x * size.width) - (step * d + size.width * (1 - s))
        t.m42 = (1 - s) * (size.height / 2 - anchor.y * size.height)
        return t
    }

    /// Out of sight to the right.
    static func offTransform(width: CGFloat) -> CATransform3D {
        CATransform3DMakeTranslation(width + 24, 0, 0)
    }

    func applyDepths(animated: Bool) {
        let duration = animated && !Self.reduceMotion ? 0.34 : 0
        for (i, card) in cards.enumerated() {
            guard let layer = card.layer else { continue }
            let depth = cards.count - 1 - i
            let t = Self.transform(depth: depth, size: card.bounds.size, anchor: layer.anchorPoint)
            Self.animate(layer, "transform", to: NSValue(caTransform3D: t), duration: duration, timing: Self.ease)
            Self.animate(card.dimmer.layer, "opacity", to: Self.darken * Float(depth), duration: duration, timing: Self.ease)
            card.isUnder = depth > 0
            card.showPage(depth == 0, duration: duration)
        }
    }

    override func layout() {
        super.layout()
        // The transforms depend on the size.
        for (i, card) in cards.enumerated() {
            guard let layer = card.layer, layer.animationKeys()?.contains("transform") != true else { continue }
            CATransaction.begin()
            CATransaction.setDisableActions(true)
            layer.transform = Self.transform(depth: cards.count - 1 - i, size: card.bounds.size, anchor: layer.anchorPoint)
            CATransaction.commit()
        }
    }

    static func animate(_ layer: CALayer?, _ key: String, from: Any? = nil, to value: Any,
                        duration: CFTimeInterval, timing: CAMediaTimingFunction) {
        guard let layer else { return }
        // Already on its way there: the running animation stays. A pushed card
        // slides in and the depths that follow ask it for the same place;
        // restarted from where it was put (03.12), it came in without moving.
        if from == nil, layer.animation(forKey: key) != nil,
           let now = layer.value(forKeyPath: key) as? NSObject, now.isEqual(value) { return }
        let start = from ?? layer.presentation()?.value(forKeyPath: key) ?? layer.value(forKeyPath: key)
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        layer.setValue(value, forKeyPath: key)
        CATransaction.commit()
        guard duration > 0 else { layer.removeAnimation(forKey: key); return }
        let a = CABasicAnimation(keyPath: key)
        a.fromValue = start
        a.toValue = value
        a.duration = duration
        a.timingFunction = timing
        layer.add(a, forKey: key)
    }

    // MARK: Clicks, keys, wheel

    /// The card under the top one whose edge is at `p` (this view's coordinates).
    func underCard(at p: NSPoint) -> Int? {
        guard let top = cards.last else { return nil }
        var right = top.frame.minX
        for i in stride(from: cards.count - 2, through: 0, by: -1) {
            let d = CGFloat(cards.count - 1 - i), c = cards[i].frame
            let left = c.minX - Self.step * d
            let inset = c.height * Self.shrink * d / 2
            if NSRect(x: left, y: c.minY + inset, width: right - left, height: c.height - 2 * inset).contains(p) { return i }
            right = left
        }
        return nil
    }

    /// The panel takes a click here (window coordinates).
    func takes(windowPoint: NSPoint) -> Bool {
        guard isOpen else { return false }
        let p = convert(windowPoint, from: nil)
        return cards.last?.frame.contains(p) == true || underCard(at: p) != nil
    }

    override func hitTest(_ point: NSPoint) -> NSView? {
        guard isOpen, !isHidden else { return nil }
        let p = convert(point, from: superview)
        if cards.last?.frame.contains(p) == true { return super.hitTest(point) }
        return underCard(at: p) != nil ? self : nil
    }

    // Qeepl behind another app: the first click on an edge already goes back.
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }
    override func mouseDown(with event: NSEvent) {}

    override func mouseUp(with event: NSEvent) {
        if let i = underCard(at: convert(event.locationInWindow, from: nil)) { back(to: i) }
    }

    func cursor(atWindowPoint point: NSPoint) -> NSCursor? {
        underCard(at: convert(point, from: nil)) != nil ? .pointingHand : nil
    }

    override func keyDown(with event: NSEvent) {
        if event.keyCode == 53 { back() } else { super.keyDown(with: event) }
    }
    override func cancelOperation(_ sender: Any?) { back() }

    /// The keyboard is on the panel or a field of it.
    func ownsFocus(_ responder: NSResponder?) -> Bool {
        guard isOpen else { return false }
        if responder === self { return true }
        if let v = responder as? NSView, v.isDescendant(of: self) { return true }
        // A field being typed in hands the keys to the window's field editor.
        if let text = responder as? NSTextView, let field = text.delegate as? NSView, field.isDescendant(of: self) { return true }
        return false
    }

    /// Ends typing in a field (its text is saved) and keeps the keys here.
    func endEditing() {
        guard let w = window, ownsFocus(w.firstResponder), w.firstResponder !== self else { return }
        w.makeFirstResponder(self)
    }

    private func focus(_ card: SettingsCard?) {
        guard let w = window else { return }
        if let field = card?.pageView?.firstField {
            w.makeFirstResponder((field as? CommandField)?.textView ?? field)
        } else {
            w.makeFirstResponder(self)
        }
    }

    /// The wheel over the top card scrolls its page, not the canvas.
    func routeScroll(_ event: NSEvent) -> Bool {
        let fresh = event.phase.contains(.began) || event.phase.contains(.mayBegin)
            || (event.phase.isEmpty && event.momentumPhase.isEmpty)
        if fresh { ownsWheel = isOpen && !isHidden && takes(windowPoint: event.locationInWindow) }
        guard ownsWheel, isOpen else { return false }
        cards.last?.scroll.scrollWheel(with: event)
        return true
    }

    private func startWatching() {
        stopWatching()
        // A click anywhere outside closes it, and goes on to what it hit.
        clickMonitor = NSEvent.addLocalMonitorForEvents(matching: [.leftMouseDown, .rightMouseDown]) { [weak self] e in
            guard let self, self.isOpen, e.window === self.window else { return e }
            if !self.takes(windowPoint: e.locationInWindow) { self.close() }
            return e
        }
        // Esc in a field ends the typing first; the next one goes back.
        keyMonitor = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { [weak self] e in
            guard let self, e.keyCode == 53, e.window === self.window, let w = self.window,
                  w.firstResponder is NSText, self.ownsFocus(w.firstResponder) else { return e }
            w.makeFirstResponder(self)
            return nil
        }
        observers.append(NotificationCenter.default.addObserver(forName: .qeeplSettingsChanged, object: nil, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated { self?.refreshValues() }
        })
        signature = stateSignature
        drawnGround = groundSignature
        let t = Timer(timeInterval: 2, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated { self?.tick() }
        }
        RunLoop.main.add(t, forMode: .common)
        timer = t
    }

    private func stopWatching() {
        if let clickMonitor { NSEvent.removeMonitor(clickMonitor) }
        if let keyMonitor { NSEvent.removeMonitor(keyMonitor) }
        clickMonitor = nil
        keyMonitor = nil
        observers.forEach(NotificationCenter.default.removeObserver)
        observers = []
        timer?.invalidate()
        timer = nil
    }

    /// The Macs come and go, the bot connects, sharing and folder access
    /// get set up: those pages are drawn again; the rest only takes values.
    private func tick() {
        guard isOpen else { return }
        let now = stateSignature
        if now != signature {
            signature = now
            rebuild { [.root, .bot, .sharing, .canvasSharing, .folders, .profiles].contains($0) }
        } else if groundSignature != drawnGround {
            rebuildGround()
        } else {
            refreshValues()
        }
    }

    /// Wallpaper stands under Background only with Solid, and an agent may
    /// switch either: the two pages that show the ground are drawn again.
    func rebuildGround(pages: [SettingsPage] = [.root, .wallpaper, .loading]) {
        drawnGround = groundSignature
        rebuild { pages.contains($0) }
    }

    /// The docking mode too: Window Gap is the gap of the mode (0.4.514),
    /// and the other Mac or an agent may switch it.
    private var groundSignature: String {
        "\(DockMode.current.rawValue)#\(QeeplSettings.background.rawValue)#\(QeeplSettings.wallpaper)#\(Wallpaper.own?.file?.lastPathComponent ?? "")#\(QeeplSettings.loadingScreen)#\(QeeplSettings.loadingAnimation)"
    }

    private var stateSignature: String {
        let client = RemoteClient.shared
        var parts = client.discovered.map(\.name) + client.awayHosts
        parts.append(client.connectedHost ?? "")
        parts.append("\(Self.botIsSetUp)#\(Self.botDetail)#\(Self.hasFullDiskAccess)#\(NoteShare.shared.isSetUp)#\(NoteShare.shared.isEnabled)#\(CanvasShare.enabled)")
        parts.append("\(Licensing.shared.access)#\(Licensing.shared.waitingNonce != nil)#\(proStatus ?? "")")
        parts.append("\(TelegramBot.shared.pairingCode != nil)")
        if let session = canvas?.session { parts += session.profiles.map(\.name) + [session.activeProfileID] }
        return parts.joined(separator: "|")
    }

    // MARK: State the pages show

    static let botTitle = "Telegram Bot"
    static var botIsSetUp: Bool { TelegramBot.Settings.owner != nil }

    static var botDetail: String {
        guard TelegramBot.Settings.enabled else { return L("Off") }
        return botRunning ? L("Connected") : L("Not running")
    }

    static var botRunning: Bool { MainActor.assumeIsolated { TelegramBot.shared.running } }

    /// Full Disk Access: folders never ask (29.11).
    static var hasFullDiskAccess: Bool {
        if let fullDiskAccessForTesting { return fullDiskAccessForTesting }
        // Readable only with Full Disk Access, and reading never asks. Not the
        // person's own TCC.db: macOS 26 keeps that one shut even with Full
        // Disk Access (29.11: the check said no on a Mac that had it).
        let fd = Darwin.open("/Library/Application Support/com.apple.TCC/TCC.db", O_RDONLY)
        if fd >= 0 { Darwin.close(fd); return true }
        return (try? FileManager.default.contentsOfDirectory(atPath: NSHomeDirectory() + "/Library/Safari")) != nil
    }
    static var fullDiskAccessForTesting: Bool?
}

/// One page as a card: its header (back, title, what it came from, ✕) and
/// the page below, scrolling.
final class SettingsCard: NSView {
    let page: SettingsPage
    let scroll = NSScrollView()
    private let titleLabel = NSTextField(labelWithString: "")
    private let subtitleLabel = NSTextField(labelWithString: "")
    let closeButton = IconButton(symbol: IconButton.closeSymbol, label: L("Close"), motion: .turn, pointSize: IconButton.closePointSize)
    let backButton: IconButton?
    /// Darkens the card while others lie over it.
    let dimmer = PassView()
    private(set) var pageView: SettingsPageView?
    var onBack: (() -> Void)?
    var onClose: (() -> Void)?
    /// Sliding out: clicks go past it.
    var leaving = false
    var isUnder = false {
        didSet { setAccessibilityHidden(isUnder) }
    }

    /// Under another card only the card's edge shows, an empty one: its
    /// header and page fade out, and back in when it is on top again.
    func showPage(_ shown: Bool, duration: CFTimeInterval) {
        let parts: [NSView] = [titleLabel, subtitleLabel, closeButton, scroll] + (backButton.map { [$0] } ?? [])
        let alpha: CGFloat = shown ? 1 : 0
        guard duration > 0 else { parts.forEach { $0.alphaValue = alpha }; return }
        NSAnimationContext.runAnimationGroup { ctx in
            ctx.duration = shown ? duration : duration * 0.6
            ctx.timingFunction = SettingsPanel.ease
            parts.forEach { $0.animator().alphaValue = alpha }
        }
    }
    var title: String {
        get { titleLabel.stringValue }
        set { titleLabel.stringValue = newValue }
    }
    var subtitle: String { subtitleLabel.stringValue }

    override var isFlipped: Bool { true }

    init(page: SettingsPage, title: String, subtitle: String, isRoot: Bool) {
        self.page = page
        backButton = isRoot ? nil : IconButton(symbol: "chevron.left", label: L("Back"), motion: .none, pointSize: 13)
        super.init(frame: .zero)
        wantsLayer = true
        // The surface of What's New and the question cards.
        layer?.backgroundColor = AskCardView.surface.cgColor
        layer?.cornerRadius = 22
        layer?.cornerCurve = .continuous
        layer?.borderWidth = 1
        layer?.borderColor = Palette.ink.withAlphaComponent(0.10).cgColor
        shadow = NSShadow()
        layer?.shadowColor = Palette.shade.cgColor
        layer?.shadowOpacity = 0.35
        layer?.shadowRadius = 18

        titleLabel.stringValue = title
        subtitleLabel.stringValue = subtitle
        PanelHeader.style(title: titleLabel, subtitle: subtitleLabel)
        closeButton.onClick = { [weak self] in self?.onClose?() }
        closeButton.setHoverTip(L("Close"), key: isRoot ? "Esc" : nil, after: HoverTip.pause)
        backButton?.onClick = { [weak self] in self?.onBack?() }
        backButton?.setHoverTip(L("Back"), key: "Esc", after: HoverTip.pause)

        scroll.drawsBackground = false
        scroll.hasVerticalScroller = true
        scroll.scrollerStyle = .overlay
        scroll.autohidesScrollers = true
        scroll.wantsLayer = true
        scroll.layer?.cornerRadius = 22
        scroll.layer?.cornerCurve = .continuous
        scroll.layer?.masksToBounds = true

        dimmer.wantsLayer = true
        dimmer.layer?.backgroundColor = Palette.shade.cgColor
        dimmer.layer?.cornerRadius = 22
        dimmer.layer?.cornerCurve = .continuous
        dimmer.layer?.opacity = 0
        var parts: [NSView] = [titleLabel, subtitleLabel, closeButton, scroll]
        if let backButton { parts.append(backButton) }
        parts.append(dimmer)
        parts.forEach(addSubview)
    }

    required init?(coder: NSCoder) { fatalError("not used") }

    override func layout() {
        super.layout()
        let w = bounds.width
        let x: CGFloat = backButton == nil ? 22 : 50
        backButton?.frame = NSRect(x: 14, y: 16, width: 30, height: 30)
        PanelHeader.place(title: titleLabel, subtitle: subtitleLabel, x: x, width: w - x - 60)
        closeButton.frame = NSRect(x: w - 46, y: 14, width: 30, height: 30)
        scroll.frame = NSRect(x: 0, y: SettingsPanel.header, width: w, height: max(0, bounds.height - SettingsPanel.header))
        dimmer.frame = bounds
        fitPage()
    }

    /// The page in place of the one shown, scrolled where that one was.
    func setContent(_ view: SettingsPageView) {
        let origin = scroll.contentView.bounds.origin
        scroll.documentView = view
        pageView = view
        fitPage()
        let room = max(0, view.frame.height - scroll.contentSize.height)
        scroll.contentView.scroll(to: NSPoint(x: 0, y: min(origin.y, room)))
        scroll.reflectScrolledClipView(scroll.contentView)
    }

    private func fitPage() {
        guard let pageView else { return }
        let w = scroll.contentSize.width
        guard w > 0 else { return }
        pageView.frame = NSRect(x: 0, y: 0, width: w, height: max(pageView.contentHeight, scroll.contentSize.height))
    }

    override func hitTest(_ point: NSPoint) -> NSView? { leaving ? nil : super.hitTest(point) }
    // A click on the card's own background stays on it.
    override func mouseDown(with event: NSEvent) {}
}

/// A view clicks go through.
final class PassView: NSView {
    override func hitTest(_ point: NSPoint) -> NSView? { nil }
}

/// What a page is made of, top to bottom.
enum SettingsBlock {
    /// `step` is a line of numbered steps: plain, close to the next one.
    enum Tone { case quiet, plain, error }
    /// A section title (or none) over a rounded group of rows.
    case section(String?, [SettingsRow])
    case presetList(PresetListView)
    /// Grounds to pick, under their title.
    case tiles(String, WallpaperTiles)
    case text(String, Tone)
    case buttons([NSButton])
    /// A field with its label over it, `lines` high.
    case field(String?, NSView, lines: Int)
    /// A field with a button on its right (a token and Connect).
    case fieldWithButton(NSTextField, NSButton)
}

/// A page laid out from its blocks at the panel's width.
final class SettingsPageView: NSView {
    override var isFlipped: Bool { true }
    private(set) var contentHeight: CGFloat = 0
    private(set) var rows: [SettingsRow] = []
    private(set) var tiles: [WallpaperTiles] = []
    /// The field that takes the keys when the page opens.
    var firstField: NSView?
    static let inset: CGFloat = 20
    static let textInset: CGFloat = 22

    init(_ blocks: [SettingsBlock], width: CGFloat = 420) {
        super.init(frame: NSRect(x: 0, y: 0, width: width, height: 100))
        var y: CGFloat = 8
        let tx = Self.textInset, tw = width - 2 * tx
        for block in blocks {
            switch block {
            case .section(let title, let rows):
                guard !rows.isEmpty else { continue }
                if let title {
                    let head = Self.caption(title)
                    head.frame = NSRect(x: Self.inset + SettingsRow.inset, y: y, width: width - 2 * (Self.inset + SettingsRow.inset), height: 16)
                    addSubview(head)
                    y += 24
                }
                let group = SettingsGroupView(frame: NSRect(x: Self.inset, y: y, width: width - 2 * Self.inset, height: 0))
                var gy: CGFloat = 0, lines: [CGFloat] = []
                for (i, row) in rows.enumerated() {
                    if i > 0 { lines.append(gy) }
                    row.frame = NSRect(x: 0, y: gy, width: group.frame.width, height: row.height)
                    group.addSubview(row)
                    row.refresh()
                    gy += row.height
                }
                // Over the rows, so a row's hover fill does not hide them.
                lines.forEach(group.addSeparator)
                group.frame.size.height = gy
                addSubview(group)
                self.rows += rows
                y += gy + 26
            case .presetList(let list):
                list.frame = NSRect(x: Self.inset, y: y, width: width - 2 * Self.inset, height: list.height)
                list.arrange()
                addSubview(list)
                y += list.height + 14
            case .tiles(let title, let tiles):
                let head = Self.caption(title)
                // A label keeps 2 points before its words: they start where the tiles do.
                head.frame = NSRect(x: Self.inset - 2, y: y, width: width - 2 * Self.inset, height: 16)
                addSubview(head)
                y += 24
                tiles.arrange(width: width - 2 * Self.inset)
                tiles.setFrameOrigin(NSPoint(x: Self.inset, y: y))
                addSubview(tiles)
                self.tiles.append(tiles)
                y += tiles.frame.height + 22
            case .text(let s, let tone):
                let label = NSTextField(wrappingLabelWithString: s)
                label.font = .systemFont(ofSize: 12.5)
                label.textColor = tone == .quiet ? Palette.ink.withAlphaComponent(0.55)
                    : tone == .error ? Palette.error.dark : Palette.ink.withAlphaComponent(0.85)
                label.isSelectable = false
                let h = ceil(label.cell?.cellSize(forBounds: NSRect(x: 0, y: 0, width: tw, height: .greatestFiniteMagnitude)).height ?? 16)
                label.frame = NSRect(x: tx, y: y, width: tw, height: h)
                addSubview(label)
                y += h + 14
            case .buttons(let buttons):
                var x = tx, h: CGFloat = 0
                for b in buttons {
                    b.sizeToFit()
                    b.frame.origin = NSPoint(x: x, y: y)
                    addSubview(b)
                    x += b.frame.width + 8
                    h = max(h, b.frame.height)
                }
                y += h + 16
            case .field(let title, let field, let lines):
                if let title {
                    let l = NSTextField(labelWithString: title)
                    l.font = .systemFont(ofSize: 12, weight: .semibold)
                    l.textColor = Palette.ink.withAlphaComponent(0.55)
                    l.frame = NSRect(x: tx, y: y, width: tw, height: 16)
                    addSubview(l)
                    y += 22
                }
                (field as? NSControl)?.sizeToFit()
                let h = lines > 1 ? CGFloat(lines) * 15 + 2 * CommandField.inset.height : field.frame.height
                field.frame = NSRect(x: tx, y: y, width: tw, height: h)
                addSubview(field)
                if firstField == nil { firstField = field }
                y += h + 16
            case .fieldWithButton(let field, let button):
                button.sizeToFit()
                field.sizeToFit()
                let h = max(field.frame.height, button.frame.height)
                button.frame.origin = NSPoint(x: tx + tw - button.frame.width, y: y + ((h - button.frame.height) / 2).rounded())
                field.frame = NSRect(x: tx, y: y + ((h - field.frame.height) / 2).rounded(),
                                     width: tw - button.frame.width - 8, height: field.frame.height)
                addSubview(field)
                addSubview(button)
                y += h + 16
            }
        }
        contentHeight = y + 12
        frame.size.height = contentHeight
    }

    required init?(coder: NSCoder) { fatalError("not used") }

    private static func caption(_ title: String) -> NSTextField {
        let head = NSTextField(labelWithString: title)
        head.font = .systemFont(ofSize: 12, weight: .semibold)
        head.textColor = Palette.ink.withAlphaComponent(0.55)
        return head
    }

    func refreshValues() {
        rows.forEach { $0.refresh() }
        tiles.forEach { $0.refresh() }
    }
}

/// The presets a new terminal offers, as the panel edits them: the store's
/// list plus rows not finished yet (a name without a command is not saved,
/// but stays on the page while the panel is open).
@MainActor
final class PresetsEditor {
    private(set) var rows: [TerminalPreset] = []
    /// Each row's own id, in the order of `rows`: a preset's page
    /// (`SettingsPage.preset`) names its row by id, so an agent's change to
    /// the list while the page is open never turns it to another preset
    /// (26.12). Fresh rows from the store count 0, 1, 2...
    private(set) var ids: [Int] = []
    private var nextID = 0
    /// The id of each preset as the store has it, by `TerminalPresets.key`.
    private var storeIDs: [String: Int] = [:]
    /// Our own save: the store's notice must not reload the half-filled row.
    private var saving = false
    var onChange: (() -> Void)?
    private var observer: NSObjectProtocol?

    init() {
        reload()
        observer = NotificationCenter.default.addObserver(forName: TerminalPresets.didChange, object: nil, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated { self?.storeChanged() }
        }
    }

    /// The rows from the store.
    func reload() {
        rows = TerminalPresets.shared.presets
        ids = Array(rows.indices)
        nextID = rows.count
        rememberStoreIDs()
    }

    /// The row with this id now, nil once it is gone.
    func index(ofID id: Int) -> Int? { ids.firstIndex(of: id) }

    /// A new empty row at the end; its index.
    @discardableResult
    func addRow() -> Int {
        rows.append(TerminalPreset(name: "", command: ""))
        ids.append(nextID)
        nextID += 1
        return rows.count - 1
    }

    /// Typing: the row changes, the store waits for the end of the edit.
    func update(_ value: String, column: String, row: Int) {
        guard rows.indices.contains(row) else { return }
        if column == "name" { rows[row].name = value } else { rows[row].command = value }
    }

    /// One field edited: saved at once.
    func set(_ value: String, column: String, row: Int) {
        update(value, column: column, row: row)
        save()
    }

    func remove(row: Int) {
        guard rows.indices.contains(row) else { return }
        rows.remove(at: row)
        ids.remove(at: row)
        save()
    }

    /// The rows picked go in before `target` (a row index, `rows.count` for
    /// the end), in their order; saved at once.
    func move(_ picked: IndexSet, to target: Int) {
        let moving = picked.filter { rows.indices.contains($0) }
        guard !moving.isEmpty else { return }
        let carried = moving.map { (rows[$0], ids[$0]) }
        var rest = rows.indices.filter { !moving.contains($0) }.map { (rows[$0], ids[$0]) }
        let at = target - moving.filter { $0 < target }.count
        rest.insert(contentsOf: carried, at: max(0, min(at, rest.count)))
        rows = rest.map(\.0)
        ids = rest.map(\.1)
        save()
    }

    func save() {
        saving = true
        defer { saving = false }
        TerminalPresets.shared.replaceAll(rows)
        rememberStoreIDs()
    }

    /// Which row each stored preset is: the first finished row of each name,
    /// as `replaceAll` keeps it.
    private func rememberStoreIDs() {
        storeIDs = [:]
        for (row, id) in zip(rows, ids) where Self.finished(row) {
            let key = TerminalPresets.key(row.name)
            if storeIDs[key] == nil { storeIDs[key] = id }
        }
    }

    private static func finished(_ p: TerminalPreset) -> Bool {
        !p.name.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
            && !p.command.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
    }

    private func storeChanged() {
        // An agent changed the list (IPC, MCP) while the panel is open: each
        // preset keeps the id it had, a new one gets a new id.
        guard !saving else { return }
        let unfinished = zip(rows, ids).filter { !Self.finished($0.0) }
        var used = Set(unfinished.map(\.1)), next: [(TerminalPreset, Int)] = []
        for p in TerminalPresets.shared.presets {
            let id: Int
            if let known = storeIDs[TerminalPresets.key(p.name)], !used.contains(known) { id = known } else { id = nextID; nextID += 1 }
            used.insert(id)
            next.append((p, id))
        }
        next += unfinished
        rows = next.map(\.0)
        ids = next.map(\.1)
        rememberStoreIDs()
        onChange?()
    }
}

/// The presets as rows of a group: name and command, a click opens one, a
/// row dragged up or down moves and the others make room as it passes.
final class PresetListView: SettingsGroupView {
    static let rowHeight: CGFloat = 56
    private(set) var rows: [PresetRowView] = []
    var onOpen: ((Int) -> Void)?
    var onMove: ((Int, Int) -> Void)?
    private var dragging: PresetRowView?
    private var grabY: CGFloat = 0
    private var slot = 0

    var height: CGFloat { CGFloat(rows.count) * Self.rowHeight }

    init(_ presets: [TerminalPreset]) {
        super.init(frame: .zero)
        rows = presets.enumerated().map { i, p in
            let row = PresetRowView(p)
            row.list = self
            row.index = i
            return row
        }
        rows.forEach(addSubview)
    }

    required init?(coder: NSCoder) { fatalError("not used") }

    /// Every row at its place, a separator over each but the first.
    func arrange(animated: Bool = false, except held: PresetRowView? = nil) {
        let order = currentOrder()
        for (place, row) in order.enumerated() where row !== held {
            let f = NSRect(x: 0, y: CGFloat(place) * Self.rowHeight, width: bounds.width, height: Self.rowHeight)
            row.showsSeparator = place > 0 && held == nil
            if animated {
                NSAnimationContext.runAnimationGroup { ctx in
                    ctx.duration = 0.18
                    row.animator().frame = f
                }
            } else {
                row.frame = f
            }
        }
    }

    /// The rows in the order they show: while one is held, it is out and
    /// stands at its slot.
    private func currentOrder() -> [PresetRowView] {
        guard let dragging else { return rows }
        var rest = rows.filter { $0 !== dragging }
        rest.insert(dragging, at: min(slot, rest.count))
        return rest
    }

    fileprivate func began(_ row: PresetRowView, at y: CGFloat) {
        dragging = row
        slot = row.index
        grabY = y - row.frame.minY
        addSubview(row, positioned: .above, relativeTo: nil)
        row.lifted = true
        rows.forEach { $0.showsSeparator = false }
    }

    fileprivate func dragged(to y: CGFloat) {
        guard let row = dragging else { return }
        let top = min(max(0, y - grabY), height - Self.rowHeight)
        row.setFrameOrigin(NSPoint(x: 0, y: top))
        let next = max(0, min(rows.count - 1, Int((top + Self.rowHeight / 2) / Self.rowHeight)))
        if next != slot {
            slot = next
            arrange(animated: true, except: row)
        }
    }

    fileprivate func ended() {
        guard let row = dragging else { return }
        let from = row.index, to = slot
        dragging = nil
        row.lifted = false
        NSAnimationContext.runAnimationGroup({ ctx in
            ctx.duration = 0.15
            row.animator().frame = NSRect(x: 0, y: CGFloat(to) * Self.rowHeight, width: bounds.width, height: Self.rowHeight)
        }, completionHandler: { [weak self] in
            MainActor.assumeIsolated {
                if from != to { self?.onMove?(from, to) } else { self?.arrange() }
            }
        })
    }
}

/// One preset: six dots, its name and command, a chevron; the whole row
/// opens it or, dragged, moves.
final class PresetRowView: NSView {
    weak var list: PresetListView?
    var index = 0
    private let grip = NSImageView()
    private let name = NSTextField(labelWithString: "")
    private let command = NSTextField(labelWithString: "")
    private let chevron = NSImageView(image: SettingsRow.chevronImage ?? NSImage())
    private let separator = NSView()
    private var downAt: NSPoint?
    private var isDragging = false
    private var hovered = false { didSet { restyle() } }
    var lifted = false { didSet { restyle() } }
    var showsSeparator = false { didSet { separator.isHidden = !showsSeparator } }
    override var isFlipped: Bool { true }

    init(_ preset: TerminalPreset) {
        super.init(frame: .zero)
        wantsLayer = true
        grip.image = Lucide.image("grip-vertical", size: 14, color: Palette.ink.withAlphaComponent(0.3))
        name.stringValue = preset.name.isEmpty ? L("Untitled") : preset.name
        name.font = .systemFont(ofSize: 13)
        name.textColor = preset.name.isEmpty ? Palette.ink.withAlphaComponent(0.55) : Palette.ink.withAlphaComponent(0.85)
        name.lineBreakMode = .byTruncatingTail
        command.stringValue = preset.command.isEmpty ? L("No command yet") : preset.command
        command.font = .monospacedSystemFont(ofSize: 11.5, weight: .regular)
        command.textColor = Palette.ink.withAlphaComponent(0.55)
        command.lineBreakMode = .byTruncatingTail
        separator.wantsLayer = true
        separator.layer?.backgroundColor = Palette.ink.withAlphaComponent(0.08).cgColor
        separator.isHidden = true
        [separator, grip, name, command, chevron].forEach(addSubview)
        showsHandCursor()
        addTrackingArea(NSTrackingArea(rect: .zero, options: [.mouseEnteredAndExited, .activeAlways, .inVisibleRect],
                                       owner: self, userInfo: nil))
        setAccessibilityElement(true)
        setAccessibilityRole(.button)
        setAccessibilityLabel(preset.name)
    }

    required init?(coder: NSCoder) { fatalError("not used") }

    override func layout() {
        super.layout()
        let w = bounds.width
        separator.frame = NSRect(x: 12, y: 0, width: w - 24, height: 1)
        grip.frame = NSRect(x: 10, y: 21, width: 14, height: 14)
        name.frame = NSRect(x: 32, y: 10, width: w - 32 - 30, height: 17)
        command.frame = NSRect(x: 32, y: 29, width: w - 32 - 30, height: 15)
        chevron.frame = NSRect(x: w - 24, y: 21, width: 14, height: 14)
    }

    private func restyle() {
        layer?.backgroundColor = lifted ? Palette.gray(0.24).cgColor
            : Palette.ink.withAlphaComponent(hovered ? 0.05 : 0).cgColor
        layer?.shadowColor = Palette.shade.cgColor
        layer?.shadowOpacity = lifted ? 0.4 : 0
        layer?.shadowRadius = 8
    }

    override func hitTest(_ point: NSPoint) -> NSView? { frame.contains(point) ? self : nil }
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }
    override func mouseEntered(with event: NSEvent) { hovered = true }
    override func mouseExited(with event: NSEvent) { hovered = false }

    override func mouseDown(with event: NSEvent) {
        downAt = event.locationInWindow
        isDragging = false
    }

    override func mouseDragged(with event: NSEvent) {
        guard let list, let downAt else { return }
        let y = list.convert(event.locationInWindow, from: nil).y
        if !isDragging {
            guard abs(event.locationInWindow.y - downAt.y) > 3 else { return }
            isDragging = true
            list.began(self, at: list.convert(downAt, from: nil).y)
        }
        list.dragged(to: y)
    }

    override func mouseUp(with event: NSEvent) {
        defer { downAt = nil; isDragging = false }
        if isDragging { list?.ended(); return }
        if bounds.contains(convert(event.locationInWindow, from: nil)) { list?.onOpen?(index) }
    }
}
