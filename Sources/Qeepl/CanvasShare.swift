import AppKit

/// A canvas by link (0.4.469): the person shares windows from the right-click card
/// gives a link, and anyone who has it sees those windows live in a browser,
/// on any system, with everybody's pointers. Only to look: the room
/// (`share-worker/src/index.js`, class `Presence`) passes a guest's name,
/// pointer, which shared window they read further back (0.4.470), what they
/// change in a note (0.4.473) and type in a terminal (0.4.478) to this Mac and
/// nothing else; the last two count only where the owner allowed them.
///
/// Nothing of the canvas is kept on the server: the pictures go through it to
/// the guests who are there, and without guests none are made. The link shows
/// the windows picked for it; a new window joins only when the whole canvas
/// was shared. It belongs to one profile: another canvas never shows there.
@MainActor
final class CanvasShare {
    static let shared = CanvasShare()

    struct State: Codable, Equatable {
        var id: String
        var profile: String
        /// The whole canvas, windows made later too.
        var all: Bool
        var windows: [String]
        /// Notes the guests may edit (0.4.473).
        var edit: [String]?
        /// The link ends by itself then (26.12); nil in a link from before.
        var expires: Date?
    }

    /// A link ends by itself this long after it opened (26.12): one left on
    /// showed the canvas to whoever had it for as long as the Mac ran.
    static let lifetime: TimeInterval = 24 * 3600

    struct Guest: Equatable {
        let id: String
        var name: String
        /// Where their pointer is on the canvas.
        var at: CGPoint?
        var shownName: String { name.isEmpty ? L("Guest") : name }
    }

    static let stateKey = "canvas.share"
    private static let endKey = "canvas.shareEnded"
    nonisolated static let imageWidth = 1200
    static let frameEvery: TimeInterval = 0.25
    static let cursorEvery: TimeInterval = 1.0 / 15
    /// A window that says nothing of a change is pictured again after this.
    static let staleAfter: TimeInterval = 20

    weak var controller: CanvasViewController?
    /// Who is there or whether the link is on changed.
    var onChange: (() -> Void)?
    var makeSocket: (URLRequest) -> CanvasShareSocket = { WebCanvasShareSocket($0) }
    var session: URLSession = .shared
    /// Where the owner's pointer is on the canvas; nil = not over it.
    var ownPointer: () -> CGPoint? = { nil }

    var state: State? {
        didSet {
            guard state != oldValue else { return }
            if let state, let data = try? JSONEncoder().encode(state) {
                UserDefaults.standard.set(data, forKey: Self.stateKey)
            } else {
                UserDefaults.standard.removeObject(forKey: Self.stateKey)
            }
            scheduleEnd()
            onChange?()
        }
    }
    private var endTimer: Timer?
    private(set) var guests: [Guest] = []
    /// Who types where (`CanvasShare+Typing`); in memory only.
    var typing: Typing?
    var typingQueue: [Part] = []
    var typingTimer: Timer?
    var wordsAt = Date.distantPast
    private var lockWatch: NSObjectProtocol?
    private(set) var connected = false
    var isOn: Bool { state != nil }
    var url: URL? { state.flatMap { URL(string: "\(NoteShare.endpoint)/c/\($0.id)") } }

    // MARK: - On and off

    /// After launch: a link that was on comes back. Never from a test copy,
    /// which reads the same settings and would take the room over.
    func start(_ controller: CanvasViewController) {
        self.controller = controller
        if lockWatch == nil {
            // Nobody sees who types on a locked Mac.
            lockWatch = DistributedNotificationCenter.default().addObserver(forName: Notification.Name("com.apple.screenIsLocked"), object: nil, queue: .main) { [weak self] _ in
                MainActor.assumeIsolated { self?.stopTyping(L("Guest typing is off: the screen was locked")) }
            }
        }
        guard ProcessInfo.processInfo.environment["QEEPL_SUPPORT_DIR"] == nil,
              NSClassFromString("XCTestCase") == nil else { return }
        retryEnds()
        guard let data = UserDefaults.standard.data(forKey: Self.stateKey),
              let kept = try? JSONDecoder().decode(State.self, from: data) else { return }
        // Shared before Canvas Sharing had its switch (0.4.519): it was on.
        if UserDefaults.standard.object(forKey: Self.enabledKey) == nil { UserDefaults.standard.set(true, forKey: Self.enabledKey) }
        resume(kept)
    }

    /// A link kept from the last run: on again until its time is up (a link
    /// from before 26.12 gets its 24 hours from now), else ended.
    func resume(_ kept: State, now: Date = Date()) {
        var kept = kept
        if kept.expires == nil { kept.expires = now.addingTimeInterval(Self.lifetime) }
        state = kept
        if let ends = kept.expires, ends <= now { return expire(now: now) }
        if isAvailable { connect() }
    }

    private func scheduleEnd() {
        endTimer?.invalidate()
        endTimer = nil
        guard let ends = state?.expires else { return }
        let t = Timer(fire: ends, interval: 0, repeats: false) { [weak self] _ in MainActor.assumeIsolated { self?.expire() } }
        RunLoop.main.add(t, forMode: .common)
        endTimer = t
    }

    /// The link's time is up: it ends as Stop Sharing ends it.
    func expire(now: Date = Date()) {
        guard let ends = state?.expires, ends <= now.addingTimeInterval(1) else { return }
        Log.info("share", "canvas link ended by itself after \(Int(Self.lifetime / 3600)) h")
        stop()
        Toast.shared.show(L("The canvas link ended after 24 hours"), duration: 6)
    }

    /// Opens the link for `windows` (nil = the whole canvas); the link of a
    /// share that is on stays and shows these windows from now on.
    func share(_ windows: [CanvasWindowView]?, profile: String) async throws -> URL {
        let before = state
        state = State(id: before?.id ?? NoteShare.newShareID(), profile: profile, all: windows == nil,
                      windows: windows?.map(\.id) ?? [], edit: before?.profile == profile ? before?.edit : nil,
                      expires: before?.expires ?? Date().addingTimeInterval(Self.lifetime))
        lastLayout = nil
        if !connected {
            connect()
            let until = Date().addingTimeInterval(12)
            while !connected, Date() < until, state != nil { try await Task.sleep(nanoseconds: 50_000_000) }
        }
        guard connected, let url else {
            // A link that never opened is no link.
            if before == nil { drop() }
            throw NoteShare.Failure(message: L("no answer from the sharing server"))
        }
        Log.info("share", "canvas shared: \(windows.map { "\($0.count) window(s)" } ?? "all windows")")
        Telemetry.shared.track("canvas_share", ["windows": windows?.count ?? -1])
        return url
    }

    /// Only `windows` from now on, under the same link.
    func keep(_ windows: [CanvasWindowView]) {
        guard let before = state, !before.all else { return }
        noteRevisions = [:]
        state = State(id: before.id, profile: before.profile, all: false, windows: windows.map(\.id),
                      edit: before.edit?.filter { id in windows.contains { $0.id == id } }, expires: before.expires)
        lastLayout = nil
    }

    /// Guests lose the canvas at once: this Mac stops sending before it tells
    /// the server; a server that did not hear it is told again later.
    func stop() {
        guard let id = state?.id else { return }
        drop()
        Log.info("share", "canvas sharing stopped")
        Telemetry.shared.track("canvas_unshare")
        UserDefaults.standard.set((UserDefaults.standard.stringArray(forKey: Self.endKey) ?? []) + [id], forKey: Self.endKey)
        retryEnds()
    }

    /// Note sharing was turned off or on, or Pro ended or began.
    func accessChanged() {
        guard isOn else { return }
        if isAvailable { if socket == nil { connect() } } else { disconnect() }
    }

    // MARK: - Settings

    /// Canvas Sharing in Settings (26.12): until it is on, Share Window is grey.
    /// It shares the Cloudflare key of Note Sharing and nothing else: Note
    /// Sharing turned off leaves the canvas as it is. A canvas shared before
    /// the switch came counts as on.
    static let enabledKey = "canvas.shareEnabled"
    static var enabled: Bool { UserDefaults.standard.bool(forKey: enabledKey) }
    /// Share Window can open a link: set up and on. Pro is asked for when it is used.
    static var isReady: Bool { NoteShare.shared.isSetUp && enabled }
    var isAvailable: Bool { Self.isReady && Licensing.pro }

    /// Off ends the link that is on: guests lose the canvas at once.
    func setEnabled(_ on: Bool) {
        UserDefaults.standard.set(on, forKey: Self.enabledKey)
        Log.info("share", "canvas sharing turned \(on ? "on" : "off") in Settings")
        if !on, isOn { stop() } else { accessChanged() }
        onChange?()
    }

    /// What guests may do beyond looking, switched in Settings. Typing and
    /// editing still go window by window from the right-click card; these
    /// only say whether that card offers them.
    enum Allow: String, CaseIterable {
        case type, edit, scroll, pointer
        var key: String { "canvas.guests.\(rawValue)" }
        /// A terminal is the whole Mac and a note is read by agents: those
        /// two start off. Scroll Back too (0.4.524, Kostya 26.12): a guest
        /// would read the whole history of a window, not only what is on it.
        var byDefault: Bool { self == .pointer }
    }

    static func allows(_ a: Allow) -> Bool { UserDefaults.standard.object(forKey: a.key) as? Bool ?? a.byDefault }

    func set(_ a: Allow, _ on: Bool) {
        UserDefaults.standard.set(on, forKey: a.key)
        Log.info("share", "guests \(on ? "may" : "may not") \(a.rawValue)")
        switch a {
        case .type: if !on { stopTyping() }
        case .edit: noteRevisions = [:]
        case .scroll: if !on { looks = [] }
        case .pointer: lastPointer = nil
        }
        lastLayout = nil
        controller?.refreshGuestTyping()
        onChange?()
    }

    private func drop() {
        state = nil
        disconnect()
        pictures = [:]
        noteRevisions = [:]
        lastLayout = nil
    }

    private func retryEnds() {
        guard let key = NoteShare.shared.writeKey else { return }
        for id in UserDefaults.standard.stringArray(forKey: Self.endKey) ?? [] {
            guard let url = URL(string: "\(NoteShare.endpoint)/api/canvas/\(id)") else { continue }
            var req = URLRequest(url: url, timeoutInterval: 15)
            req.httpMethod = "DELETE"
            req.setValue("Bearer \(key)", forHTTPHeaderField: "Authorization")
            Task { @MainActor in
                guard let (_, response) = try? await session.data(for: req),
                      (response as? HTTPURLResponse)?.statusCode == 200 else {
                    return Log.warn("share", "the server did not hear that a canvas link ended; told again at the next launch")
                }
                let left = (UserDefaults.standard.stringArray(forKey: Self.endKey) ?? []).filter { $0 != id }
                UserDefaults.standard.set(left, forKey: Self.endKey)
            }
        }
    }

    // MARK: - The room

    private var socket: CanvasShareSocket?
    private var tries = 0
    private var upSince: Date?
    private var retry: Timer?
    private var pinger: Timer?

    private func connect() {
        retry?.invalidate()
        retry = nil
        socket?.close()
        socket = nil
        guard let id = state?.id, let key = NoteShare.shared.writeKey,
              var parts = URLComponents(string: "\(NoteShare.endpoint)/api/canvas/\(id)/host") else { return }
        parts.scheme = parts.scheme == "http" ? "ws" : "wss"
        guard let url = parts.url else { return }
        var req = URLRequest(url: url, timeoutInterval: 15)
        req.setValue("Bearer \(key)", forHTTPHeaderField: "Authorization")
        let s = makeSocket(req)
        socket = s
        s.onText = { [weak self, weak s] text in
            guard let self, let s, self.socket === s else { return }
            self.heard(text)
        }
        s.onClosed = { [weak self, weak s] why in
            guard let self, let s, self.socket === s else { return }
            self.lost(why)
        }
        s.open()
    }

    private func disconnect() {
        retry?.invalidate()
        retry = nil
        pinger?.invalidate()
        pinger = nil
        let s = socket
        socket = nil
        s?.close()
        guests = []
        connected = false
        checkTyping()
        runClock()
        onChange?()
    }

    private func lost(_ why: String) {
        if connected { Log.warn("share", "canvas link lost: \(why)") }
        let status = socket?.status
        // Quick tries start over only after a line that held (0.4.471).
        if let upSince, Date().timeIntervalSince(upSince) >= WorkerLink.heldFor { tries = 0 }
        upSince = nil
        disconnect()
        guard isOn, isAvailable else { return }
        let wait = WorkerBudget.spend() ? WorkerLink.wait(tries: tries, status: status) : WorkerBudget.untilTomorrow()
        tries += 1
        let t = Timer(timeInterval: wait, repeats: false) { [weak self] _ in MainActor.assumeIsolated { self?.connect() } }
        RunLoop.main.add(t, forMode: .common)
        retry = t
    }

    private func heard(_ text: String) {
        guard let m = try? JSONSerialization.jsonObject(with: Data(text.utf8)) as? [String: Any], let t = m["t"] as? String else { return }
        if t == "guests" {
            guests = (m["list"] as? [[String: Any]] ?? []).compactMap(Self.guest)
            connected = true
            upSince = Date()
            lastLayout = nil
            checkTyping()
            for g in guests { welcome(g.id) }
            let p = Timer(timeInterval: 25, repeats: true) { [weak self] _ in MainActor.assumeIsolated { self?.socket?.ping() } }
            pinger?.invalidate()
            RunLoop.main.add(p, forMode: .common)
            pinger = p
        } else if t == "join", let g = Self.guest(m) {
            guests.removeAll { $0.id == g.id }
            guests.append(g)
            welcome(g.id)
            Log.info("share", "a guest opened the canvas, \(guests.count) there")
        } else if let id = m["id"] as? String, let i = guests.firstIndex(where: { $0.id == id }) {
            switch t {
            case "name": guests[i].name = Self.cleanName(m["name"])
            case "leave":
                guests.remove(at: i)
                looks.removeAll { $0.guest == id }
                checkTyping()
            case "cursor":
                if let x = m["x"] as? Double, let y = m["y"] as? Double, abs(x) < 1e7, abs(y) < 1e7 {
                    guests[i].at = CGPoint(x: x, y: y)
                } else { guests[i].at = nil }
                pointersMoved?()
                return
            case "edit":
                let why = edit(m, by: guests[i])
                var said: [String: Any] = ["t": "edited", "n": m["n"] as? Int ?? 0]
                if let why { said["error"] = why }
                socket?.send(Self.line(Self.json(said), to: id))
                return
            case "type":
                typed(m, by: guests[i])
                return
            case "back":
                guard Self.allows(.scroll), let window = m["win"] as? String, let y = m["y"] as? Double, abs(y) < 1e7,
                      shownWindows().contains(where: { $0.id == window }) else { return }
                let look = Look(guest: id, window: window, y: y, total: m["of"] as? Double)
                // One question of a guest about a window: the latest.
                if let i = looks.firstIndex(where: { $0.guest == id && $0.window == window }) { looks[i] = look } else { looks.append(look) }
                return
            default: return
            }
        } else { return }
        runClock()
        pointersMoved?()
        controller?.refreshGuestTyping()
        onChange?()
    }

    /// The name of a guest among the others: two of one name are told apart.
    func name(of g: Guest) -> String {
        let same = guests.filter { $0.shownName == g.shownName }
        guard same.count > 1, let i = same.firstIndex(where: { $0.id == g.id }) else { return g.shownName }
        return "\(g.shownName) \(i + 1)"
    }

    /// Guests' pointers moved.
    var pointersMoved: (() -> Void)?

    static func guest(_ m: [String: Any]) -> Guest? {
        guard let id = m["id"] as? String, id.count == 12, id.allSatisfy({ $0.isASCII && ($0.isNumber || $0.isLowercase) }) else { return nil }
        return Guest(id: id, name: cleanName(m["name"]))
    }

    /// A guest's own name, short and plain (26.12): letters, digits, spaces
    /// and `.-_'`, 32 at most. It stands in the owner's menus and questions.
    static func cleanName(_ v: Any?) -> String {
        let allowed = CharacterSet.alphanumerics.union(CharacterSet(charactersIn: ".-_'"))
        let s = String(String.UnicodeScalarView((v as? String ?? "").unicodeScalars.map { allowed.contains($0) ? $0 : " " }))
        return String(s.split(separator: " ").joined(separator: " ").prefix(32)).trimmingCharacters(in: .whitespaces)
    }

    /// A guest as the owner's menus and questions name them (26.12): the
    /// name is theirs to choose, so it stands in quotes after "Guest".
    func label(of g: Guest) -> String {
        g.name.isEmpty ? name(of: g) : L("Guest “%@”", name(of: g))
    }

    // MARK: - What the guests see

    private struct Picture {
        var key = ""
        var at = Date.distantPast
        /// When the window last showed something new.
        var newAt = Date.distantPast
        var jpeg = Data()
    }
    private var pictures: [String: Picture] = [:]
    private var lastLayout: String?
    /// The text the guests have of each note they may edit.
    var noteRevisions: [String: Int] = [:]
    private var clock: Timer?
    private var framedAt = Date.distantPast
    private var pointedAt = Date.distantPast
    private var lastPointer: CGPoint?
    private var picturing = false
    /// A guest reading a window further back than the owner has it.
    private struct Look {
        let guest: String, window: String
        let y: Double
        let total: Double?
    }
    private var looks: [Look] = []
    private var lookedLast = false
    private var nextPicture = Date.distantPast
    var isRunning: Bool { clock != nil }

    /// Runs only while someone looks.
    private func runClock() {
        if connected, !guests.isEmpty {
            guard clock == nil else { return }
            let t = Timer(timeInterval: 1.0 / 30, repeats: true) { [weak self] _ in MainActor.assumeIsolated { self?.tick() } }
            RunLoop.main.add(t, forMode: .common)
            clock = t
        } else {
            clock?.invalidate()
            clock = nil
            lastPointer = nil
            looks = []
        }
    }

    /// The shared windows that are on the canvas now.
    func shownWindows() -> [CanvasWindowView] {
        guard let state, let controller, controller.session.activeProfileID == state.profile else { return [] }
        let picked = Set(state.windows)
        return controller.canvasWindows.filter { !$0.isClosing && (state.all || picked.contains($0.id)) }
    }

    static func describe(_ w: CanvasWindowView) -> [String: Any] {
        let state: String
        switch w.agentState {
        case .working: state = "working"
        case .asking: state = "asking"
        default: state = ""
        }
        let light = (w.contentPane as? TerminalPane)?.isLight ?? (w.contentPane as? RemoteTerminalPane)?.isLight ?? false
        return ["id": w.id, "title": w.title, "x": Int(w.frame.minX.rounded()), "y": Int(w.frame.minY.rounded()),
                "w": Int(w.frame.width.rounded()), "h": Int(w.frame.height.rounded()), "state": state,
                "asleep": w.isLocked, "light": light, "back": Self.allows(.scroll) && CanvasViewController.readsBack(w),
                // A terminal's picture is its panel, the rest are pictured with their header.
                "whole": w.liveTerminal == nil]
    }

    private func layout() -> String {
        Self.json(["t": "windows", "list": shownWindows().map { w -> [String: Any] in
            var d = Self.describe(w)
            if canEdit(w) { d["edit"] = true }
            if let g = typist(of: w) { d["types"] = g.id }
            return d
        }])
    }

    static func json(_ m: [String: Any]) -> String {
        (try? JSONSerialization.data(withJSONObject: m, options: [.sortedKeys])).map { String(decoding: $0, as: UTF8.self) } ?? "{}"
    }

    /// To one guest: `to` stands first, the room reads it without parsing.
    static func line(_ json: String, to guest: String) -> String { "{\"to\":\"\(guest)\"," + json.dropFirst() }

    /// Someone came: everything this Mac has already pictured.
    private func welcome(_ id: String) {
        socket?.send(Self.line(layout(), to: id))
        for w in shownWindows() {
            if let n = notes(w) { socket?.send(Self.line(n, to: id)) }
            guard let p = pictures[w.id], !p.jpeg.isEmpty else { continue }
            socket?.send(Self.line(Self.picture(w.id, p.jpeg), to: id))
        }
    }

    private static func picture(_ id: String, _ jpeg: Data) -> String {
        json(["t": "img", "id": id, "data": jpeg.base64EncodedString()])
    }

    func tick(now: Date = Date()) {
        guard connected, !guests.isEmpty else { return }
        if now.timeIntervalSince(pointedAt) >= Self.cursorEvery {
            pointedAt = now
            let p = Self.allows(.pointer) ? ownPointer().map { CGPoint(x: $0.x.rounded(), y: $0.y.rounded()) } : nil
            if p != lastPointer {
                lastPointer = p
                var m: [String: Any] = ["t": "hostcursor", "name": NSFullUserName()]
                if let p { m["x"] = Int(p.x); m["y"] = Int(p.y) }
                socket?.send(Self.json(m))
            }
        }
        // Between two guests' questions a picture for everyone has its turn.
        if !looks.isEmpty, !lookedLast { lookNext(now) }
        guard now.timeIntervalSince(framedAt) >= Self.frameEvery else {
            if !looks.isEmpty { lookNext(now) }
            return
        }
        framedAt = now
        checkTyping(now: now)
        let l = layout()
        if l != lastLayout {
            lastLayout = l
            socket?.send(l)
        }
        for w in shownWindows() where canEdit(w) {
            guard let pane = w.contentPane as? NotePane, noteRevisions[w.id] != pane.textRevision, let n = notes(w) else { continue }
            noteRevisions[w.id] = pane.textRevision
            socket?.send(n)
        }
        pictureNext(now)
    }

    /// What a window shows, as far as it is known without drawing it.
    static func pictureKey(_ w: CanvasWindowView) -> String {
        var k = "\(Int(w.frame.width))x\(Int(w.frame.height)) \(w.agentState.rawValue) \(w.isLocked)"
        if let t = w.contentPane as? TerminalPane { k += " \(t.lastOutputAt.timeIntervalSince1970) \(t.isLight)" }
        if let t = w.contentPane as? RemoteTerminalPane { k += " \(t.lastOutputAt.timeIntervalSince1970) \(t.isLight)" }
        if let n = w.contentPane as? NotePane { k += " \(n.textRevision) \(n.colorId)" }
        return k
    }

    /// The next question of a guest who scrolls: the picture goes to them alone,
    /// within the same share of the main thread as the rest.
    private func lookNext(_ now: Date) {
        guard !picturing, now >= nextPicture, let controller, !SimpleClock.cameraMoving, !controller.isPersonDragging, !looks.isEmpty else { return }
        let look = looks.removeFirst()
        guard let w = shownWindows().first(where: { $0.id == look.window }) else { return }
        lookedLast = true
        let started = Date()
        let shot = controller.windowPicture(w, y: look.y, total: look.total.map { CGFloat($0) })
        // A quarter of the main thread at most, and only while a guest
        // scrolls: at an eighth the page got two pictures a second.
        nextPicture = Date().addingTimeInterval(Date().timeIntervalSince(started) * 3)
        guard let shot, let image = shot.rep.cgImage else {
            // Nothing to read there: back to what everyone sees.
            guard let jpeg = pictures[look.window]?.jpeg, !jpeg.isEmpty else { return }
            return answer(look, jpeg, y: 0, total: 0)
        }
        picturing = true
        Task.detached(priority: .utility) {
            let jpeg = Self.jpeg(image)
            await MainActor.run { [weak self] in
                guard let self else { return }
                self.picturing = false
                // Unshared while it was being made: it goes nowhere.
                guard let jpeg, self.connected, self.guests.contains(where: { $0.id == look.guest }),
                      self.shownWindows().contains(where: { $0.id == look.window }) else { return }
                self.answer(look, jpeg, y: shot.y, total: shot.total)
            }
        }
    }

    private func answer(_ look: Look, _ jpeg: Data, y: CGFloat, total: CGFloat) {
        socket?.send(Self.line(Self.json(["t": "back", "id": look.window, "from": Int(look.y.rounded()), "y": Int(y.rounded()),
                                          "of": Int(total.rounded()), "data": jpeg.base64EncodedString()]), to: look.guest))
    }

    /// One window at a time, the one that waits longest; drawing takes the
    /// main thread an eighth of the time at most, and none while the camera
    /// or a window moves.
    private func pictureNext(_ now: Date) {
        guard !picturing, now >= nextPicture, let controller, !SimpleClock.cameraMoving, !controller.isPersonDragging else { return }
        let windows = shownWindows()
        let ids = Set(windows.map(\.id))
        pictures = pictures.filter { ids.contains($0.key) }
        let due = windows.filter { w in
            guard let p = pictures[w.id] else { return true }
            let age = now.timeIntervalSince(p.at)
            // Whoever types sees their keys soon, and what the simple view
            // draws a moment after the terminal.
            if typing?.window == w.id, age >= 0.2, p.key != Self.pictureKey(w) || now.timeIntervalSince(p.newAt) < 1.5 { return true }
            return age >= Self.staleAfter || (age >= 1 && p.key != Self.pictureKey(w))
        }.min { (pictures[$0.id]?.at ?? .distantPast) < (pictures[$1.id]?.at ?? .distantPast) }
        lookedLast = false
        guard let w = due else { return }
        let id = w.id, key = Self.pictureKey(w)
        let started = Date()
        let image = controller.windowPicture(w, back: 0, panel: true)?.rep.cgImage
        nextPicture = Date().addingTimeInterval(Date().timeIntervalSince(started) * (typing?.window == id ? 3 : 7))
        if pictures[id]?.key != key { pictures[id, default: Picture()].newAt = now }
        pictures[id, default: Picture()].key = key
        pictures[id]?.at = now
        guard let image else { return }
        picturing = true
        Task.detached(priority: .utility) {
            let jpeg = Self.jpeg(image)
            await MainActor.run { [weak self] in
                guard let self else { return }
                self.picturing = false
                // Unshared or closed while it was being made: it goes nowhere.
                guard let jpeg, self.connected, self.pictures[id] != nil, self.shownWindows().contains(where: { $0.id == id }),
                      self.pictures[id]?.jpeg != jpeg else { return }
                self.pictures[id]?.jpeg = jpeg
                self.socket?.send(Self.picture(id, jpeg))
            }
        }
    }

    /// At most `imageWidth` wide and light enough for one message of the room.
    nonisolated static func jpeg(_ image: CGImage) -> Data? {
        for (width, quality) in [(imageWidth, 0.72), (900, 0.6), (600, 0.5)] {
            let k = min(1, CGFloat(width) / CGFloat(max(1, image.width)))
            let w = max(1, Int(CGFloat(image.width) * k)), h = max(1, Int(CGFloat(image.height) * k))
            guard let ctx = CGContext(data: nil, width: w, height: h, bitsPerComponent: 8, bytesPerRow: 0,
                                      space: CGColorSpace(name: CGColorSpace.sRGB)!, bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue) else { return nil }
            ctx.interpolationQuality = .high
            ctx.setFillColor(gray: 0.12, alpha: 1)
            ctx.fill(CGRect(x: 0, y: 0, width: w, height: h))
            ctx.draw(image, in: CGRect(x: 0, y: 0, width: w, height: h))
            guard let out = ctx.makeImage(),
                  let data = NSBitmapImageRep(cgImage: out).representation(using: .jpeg, properties: [.compressionFactor: quality]) else { return nil }
            if data.count <= 600_000 { return data }
        }
        return nil
    }
}

/// The wire to the room; tests put their own in its place.
@MainActor
protocol CanvasShareSocket: AnyObject {
    var onText: ((String) -> Void)? { get set }
    var onClosed: ((String) -> Void)? { get set }
    /// What the server answered instead of a line, if it did.
    var status: Int? { get }
    func open()
    func send(_ text: String)
    func ping()
    func close()
}

extension CanvasShareSocket {
    var status: Int? { nil }
}

@MainActor
final class WebCanvasShareSocket: CanvasShareSocket {
    var onText: ((String) -> Void)?
    var onClosed: ((String) -> Void)?
    private let task: URLSessionWebSocketTask
    private var unanswered = false
    var status: Int? {
        guard let code = (task.response as? HTTPURLResponse)?.statusCode, code != 101 else { return nil }
        return code
    }

    init(_ request: URLRequest) { task = URLSession.shared.webSocketTask(with: request) }

    func open() {
        task.resume()
        read()
    }

    private func read() {
        task.receive { [weak self] result in
            DispatchQueue.main.async {
                MainActor.assumeIsolated {
                    guard let self else { return }
                    switch result {
                    case .success(.string(let text)): self.onText?(text); self.read()
                    case .success: self.read()
                    case .failure(let error): self.end(error.localizedDescription)
                    }
                }
            }
        }
    }

    private func end(_ why: String) {
        let f = onClosed
        onClosed = nil
        onText = nil
        task.cancel(with: .goingAway, reason: nil)
        f?(why)
    }

    func send(_ text: String) {
        task.send(.string(text)) { [weak self] error in
            guard let error else { return }
            DispatchQueue.main.async { MainActor.assumeIsolated { self?.end(error.localizedDescription) } }
        }
    }

    func ping() {
        // The last one was never answered: the line is dead and does not know it.
        guard !unanswered else { return end("no answer") }
        unanswered = true
        task.sendPing { [weak self] error in
            DispatchQueue.main.async {
                MainActor.assumeIsolated {
                    self?.unanswered = false
                    if let error { self?.end(error.localizedDescription) }
                }
            }
        }
    }

    func close() {
        onClosed = nil
        onText = nil
        task.cancel(with: .normalClosure, reason: nil)
    }
}
