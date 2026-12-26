import AppKit

/// Notes shared by two linked Macs (0.4.125).
///
/// Every Remote connection, whichever Mac dialed, carries the notes of both:
/// each side sends its own notes, the other shows them as mirrors (a note
/// window with `isNoteMirror`, an amber line and the Mac's name). A note
/// belongs to the Mac it lives on: agents there write it, its journal,
/// history and archive are there. The other Mac
///  - edits the mirror like any note: the text goes to the owner, which
///    merges it with what agents wrote meanwhile (NoteMerge, nothing typed
///    is lost) and answers with the result;
///  - confirms answers there (the tick comes back) and shows its task dates;
///  - keeps a copy of everything in `Peers/<mac id>/`: the notes, their
///    history and the archive of closed notes. With the other Mac away
///    (asleep, off the network) its notes stay on the canvas, gray but
///    editable; edits, answers and closes go over when it is back.
///
/// Wire format: one `{"note": {"op": …}}` line per message on the Remote
/// connection (`docs/07-remote-protocol.md`). Both sides speak only when
/// the other announced `"notes": 1` in its hello.
final class NoteSync {
    /// Share Note requests from the other Mac's copies (tests read it).
    private(set) var shareRequests = 0
    static let shared = NoteSync()
    static let version = 1

    weak var controller: CanvasViewController?
    let root: URL
    /// The name this Mac goes by on the other one.
    var selfName: () -> String = { RemoteBridge.advertisedName }

    init(root: URL = SessionStore.directory.appendingPathComponent("Peers", isDirectory: true)) {
        self.root = root
        try? FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        loadPeers()
    }

    // MARK: - Identity

    /// Stable id of this Mac's Qeepl, in the support dir (UserDefaults are
    /// shared with test copies, the support dir is not).
    lazy var selfID: String = {
        let url = root.appendingPathComponent("self-id")
        if let s = try? String(contentsOf: url, encoding: .utf8).trimmingCharacters(in: .whitespacesAndNewlines),
           !s.isEmpty { return s }
        let id = UUID().uuidString
        try? id.write(to: url, atomically: true, encoding: .utf8)
        return id
    }()

    // MARK: - Channels

    /// One Remote connection, seen from here.
    final class Channel {
        /// The other Mac as this connection names it (Bonjour or hello name).
        let name: String
        let send: ([String: Any]) -> Void
        /// Learned from its `attach`.
        var peerID: String?
        /// It attached: it gets this Mac's notes.
        var subscribed = false
        var isOpen = true
        // Texts travel as line patches against the previous one on this
        // connection: a working note is a few hundred KB, a keystroke one line.
        /// Note -> the text last sent in a state (the next patch's base).
        var sentText: [String: String] = [:]
        /// The frame of each own note this channel was last told (0.4.163).
        var sentFrame: [String: NSRect] = [:]
        /// Note -> recent texts sent, by hash: the bases the other side edits from.
        var sentRing: [String: [(hash: String, text: String)]] = [:]
        /// Note -> the task dates and ticks last sent (changes go as deltas).
        var sentMeta: [String: (times: [String: [Double]], confirmed: [String: [String]])] = [:]
        /// Estimates this connection got last (0.4.164).
        var sentEst: [String: [String: [Double]]] = [:]
        /// Note -> the text last received in a state.
        var receivedText: [String: String] = [:]
        /// Note -> the last history version sent.
        var sentHistory: [String: String] = [:]
        /// When a note message last came in on it: a channel that went quiet
        /// while another to the same Mac talks is not trusted with edits.
        var lastReceived: Date?
        init(name: String, send: @escaping ([String: Any]) -> Void) {
            self.name = name
            self.send = send
        }
        func op(_ op: String, _ fields: [String: Any] = [:]) {
            guard isOpen else { return }
            var body = fields
            body["op"] = op
            send(["note": body])
        }
    }

    private(set) var channels: [Channel] = []

    /// Own note -> when the other Mac's person last edited it: the order
    /// pass waits until they paused (22.11).
    var personEditAt: [String: Date] = [:]

    /// A Remote connection is up and both sides speak notes.
    func open(_ ch: Channel) {
        startWatchdog()
        channels.append(ch)
        ch.op("attach", ["peer": selfID, "name": selfName()])
    }

    /// The connection is gone: the other Mac's notes go gray and wait.
    func close(_ ch: Channel) {
        ch.isOpen = false
        channels.removeAll { $0 === ch }
        for m in mirrors.values where m.channel === ch {
            // Another live connection to the same Mac takes over.
            if let other = channels.first(where: { $0.peerID == m.peerID && $0.subscribed }) {
                m.attach(to: other)
            } else {
                m.detach()
            }
        }
    }

    /// Disconnect chosen by the person: that Mac's notes leave the canvas
    /// (their copy stays for history and the archive) until it connects again.
    func forget(_ ch: Channel) {
        guard let pid = ch.peerID, let peer = peers[pid] else { return }
        peer.hidden = true
        peer.save()
        for m in mirrors.values where m.peerID == pid { removeMirror(m, animate: false) }
    }

    func liveChannel(for peerID: String) -> Channel? {
        let live = channels.filter { $0.peerID == peerID && $0.isOpen && $0.subscribed }
        // The one that spoke last: a connection can stay "open" here after
        // the other side has long gone (sleep, a network change).
        return live.max { ($0.lastReceived ?? .distantPast) < ($1.lastReceived ?? .distantPast) } ?? live.first
    }

    func isLive(_ ch: Channel) -> Bool { ch.isOpen && channels.contains { $0 === ch } }

    // MARK: - Watchdog (22.11)
    //
    // Agents' lines written into a copy here once never reached the note's
    // Mac (Air 0.4.137 -> Pro, 22.11) while the owner's edits kept coming in,
    // with nothing in the log. Every few seconds each copy with unsent edits
    // is checked: a dead or silent channel is swapped for a live one, a lost
    // answer resends, nothing waits without a timer.
    private var watchdog: Timer?

    func startWatchdog() {
        guard watchdog == nil else { return }
        let t = Timer(timeInterval: 5, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated {
                self?.mirrors.values.forEach { $0.heal() }
                self?.resendLostFrames()
            }
        }
        t.tolerance = 1
        RunLoop.main.add(t, forMode: .common)
        watchdog = t
    }

    private func subscribers() -> [Channel] { channels.filter { $0.isOpen && $0.subscribed } }

    /// 24.11: a note on Pro grew to two cells, its copy on the Air stayed in
    /// one, a cell lower, with nothing to bring it back. Every few seconds
    /// the owner sends the frame of each own note that a channel was not
    /// told, whatever path moved it (0.4.163).
    func resendLostFrames() {
        guard controller?.isPersonDragging != true else { return }
        for ch in subscribers() {
            for (w, _) in ownNotes() where !w.isClosing && ch.sentFrame[w.id] != w.frame {
                ch.sentFrame[w.id] = w.frame
                ch.op("frame", ["id": w.id, "x": w.frame.minX, "y": w.frame.minY, "w": w.frame.width, "h": w.frame.height,
                                "gap": Double(CanvasGrid.gap)])
                Log.info("notesync", "note \(w.id.prefix(8)): frame sent again to \(ch.name)")
            }
        }
    }

    // MARK: - Peers (the copy of the other Mac's notes)

    struct PeerNote: Codable, Equatable {
        var id: String
        /// The owner's text as last seen.
        var text: String
        /// Typed here and not yet taken by the owner.
        var local: String?
        var title: String
        var x: Double, y: Double, w: Double, h: Double
        var color: String?
        var created: Date
        var confirmed: [String: [String]] = [:]
        var times: [String: [Double]] = [:]
        /// Task estimates as `TaskEstimate.wire` (0.4.164); optional so copies
        /// kept on disk by older versions still read.
        var estimates: [String: [Double]]?
        var est: [String: [Double]] { estimates ?? [:] }
        var share: String?
        /// Closed here while the owner was away: it closes there on reconnect.
        var closePending: Bool?
        /// Answers confirmed here while the owner was away: [key, body].
        var pendingConfirms: [[String]]?
        /// Locked on the owner (0.4.126).
        var locked: Bool?
        /// An agent's note on the owner (0.4.425); nil from an older Qeepl.
        var agent: Bool?
        /// The gap `x`…`h` stand at (26.12): the owner's in a state, this
        /// Mac's once the copy here moved; nil from an older Qeepl.
        var gap: Double?

        var frame: NSRect { NSRect(x: x, y: y, width: w, height: h) }
        /// The frame on the same cells at the gap here: the owner may have
        /// changed its gap while this Mac was away (26.12).
        var frameHere: NSRect { gap.map { CanvasGrid.regapped(frame, from: CGFloat($0)) } ?? frame }
    }

    final class Peer {
        let id: String
        let dir: URL
        var name: String
        var notes: [String: PeerNote] = [:]
        var archive: [ArchivedNote] = []
        var pendingUnarchive: [String] = []
        var hidden = false
        private var saveTimer: Timer?

        struct File: Codable {
            var name: String
            var notes: [String: PeerNote]
            var archive: [ArchivedNote]
            var pendingUnarchive: [String]
            var hidden: Bool?
        }

        init(id: String, dir: URL, name: String) {
            self.id = id
            self.dir = dir
            self.name = name
        }

        var fileURL: URL { dir.appendingPathComponent("peer.json") }
        func historyURL(_ note: String) -> URL {
            dir.appendingPathComponent("history", isDirectory: true).appendingPathComponent("\(note).jsonl")
        }

        func load() {
            guard let data = try? Data(contentsOf: fileURL),
                  let f = try? JSONDecoder().decode(File.self, from: data) else { return }
            name = f.name
            notes = f.notes
            archive = f.archive
            pendingUnarchive = f.pendingUnarchive
            hidden = f.hidden ?? false
        }

        /// Debounced: a mirror typed into saves its text a second later.
        func save(now: Bool = false) {
            saveTimer?.invalidate()
            saveTimer = nil
            guard now else {
                saveTimer = Timer.scheduledTimer(withTimeInterval: 1, repeats: false) { [weak self] _ in self?.save(now: true) }
                return
            }
            try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
            let f = File(name: name, notes: notes, archive: archive, pendingUnarchive: pendingUnarchive, hidden: hidden)
            if let data = try? JSONEncoder().encode(f) { try? data.write(to: fileURL, options: .atomic) }
        }

        func history(_ note: String) -> [NoteJournal.Entry] {
            guard NoteSync.isWireID(note), let data = try? Data(contentsOf: historyURL(note)) else { return [] }
            let decoder = JSONDecoder()
            return data.split(separator: 0x0A).compactMap { line in
                do { return try decoder.decode(NoteJournal.Entry.self, from: Data(line)) } catch {
                    NoteSync.logUnreadable("history line of \(note.prefix(8))", bytes: line.count, error)
                    return nil
                }
            }
        }

        /// The newest version kept, read from the file's tail (a history
        /// file of a working note is tens of MB: never parsed whole for this).
        private var tails: [String: NoteJournal.Entry?] = [:]
        private var appendsSinceTrim: [String: Int] = [:]

        func lastEntry(_ note: String) -> NoteJournal.Entry? {
            guard NoteSync.isWireID(note) else { return nil }
            if let cached = tails[note] { return cached }
            let e = NoteSync.tailEntry(historyURL(note))
            tails[note] = .some(e)
            return e
        }

        /// Appends the owner's new versions (older or known ones are skipped);
        /// the file is cut to the last versions every 30 appends.
        func appendHistory(_ note: String, _ entries: [NoteJournal.Entry]) {
            guard NoteSync.isWireID(note) else { return }
            let last = lastEntry(note)?.t ?? .distantPast
            let fresh = entries.filter { $0.t.timeIntervalSince(last) > 0.001 }.sorted { $0.t < $1.t }
            guard let newest = fresh.last else { return }
            let url = historyURL(note)
            try? FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
            let encoder = JSONEncoder()
            var data = Data()
            for e in fresh { if let l = try? encoder.encode(e) { data.append(l); data.append(0x0A) } }
            NoteJournal.append(data, to: url)
            tails[note] = .some(newest)
            appendsSinceTrim[note, default: 0] += fresh.count
            guard appendsSinceTrim[note, default: 0] >= 30 else { return }
            appendsSinceTrim[note] = 0
            let all = history(note)
            guard all.count > NoteJournal.historyLimit else { return }
            var out = Data()
            for e in all.suffix(NoteJournal.historyLimit) { if let l = try? encoder.encode(e) { out.append(l); out.append(0x0A) } }
            try? out.write(to: url, options: .atomic)
        }
    }

    private(set) var peers: [String: Peer] = [:]

    private func loadPeers() {
        let dirs = (try? FileManager.default.contentsOfDirectory(at: root, includingPropertiesForKeys: [.isDirectoryKey])) ?? []
        for d in dirs where (try? d.resourceValues(forKeys: [.isDirectoryKey]).isDirectory) == true {
            let p = Peer(id: d.lastPathComponent, dir: d, name: d.lastPathComponent)
            p.load()
            peers[p.id] = p
        }
    }

    private func peer(_ id: String, name: String?) -> Peer {
        if let p = peers[id] {
            if let name, p.name != name { p.name = name; p.save() }
            return p
        }
        let p = Peer(id: id, dir: root.appendingPathComponent(id, isDirectory: true), name: name ?? "Other Mac")
        peers[id] = p
        p.save()
        return p
    }

    /// On quit: the copies are on disk now, not a second later.
    func flush() {
        for m in mirrors.values { mirrorChanged(m) }
        for p in peers.values { p.save(now: true) }
    }

    /// The other Macs' closed notes, for the picker and `note-archive`.
    var peerArchive: [ArchivedNote] {
        peers.values.flatMap { p in
            p.archive.filter { !p.pendingUnarchive.contains($0.id) }.map { n -> ArchivedNote in
                var n = n
                n.host = p.name
                n.peer = p.id
                return n
            }
        }
    }

    // MARK: - Mirrors

    private(set) var mirrors: [String: RemoteNoteMirror] = [:]   // owner's note id -> mirror

    func mirror(for w: CanvasWindowView) -> RemoteNoteMirror? {
        guard w.isNoteMirror else { return nil }
        return mirrors.values.first { $0.window === w }
    }

    /// At launch: the other Mac's notes from the copy, gray until it connects.
    func restoreMirrors() {
        for p in peers.values where !p.hidden {
            for n in p.notes.values where n.closePending != true && mirrors[n.id] == nil {
                guard !(n.local ?? n.text).trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { continue }
                makeMirror(n, peer: p, channel: nil)
            }
        }
    }

    @discardableResult
    private func makeMirror(_ n: PeerNote, peer p: Peer, channel: Channel?) -> RemoteNoteMirror? {
        guard let controller else { return nil }
        let pane = NotePane(text: n.local ?? n.text, agent: n.agent)
        pane.createdAt = n.created
        let w = CanvasWindowView(id: "mirror-" + n.id, kind: .note, contentPane: pane,
                                 frame: CanvasWindowView.sanitizedFrame(n.frameHere))
        w.isNoteMirror = true
        w.title = NotePane.titleFrom(text: pane.text)
        w.hostBadge = p.name
        pane.applyColor(n.color)
        let c = Theme.noteColor(pane.colorId)
        w.applyNoteTint(background: c.background, text: c.text)
        let m = RemoteNoteMirror(id: n.id, peerID: p.id, window: w, pane: pane, hostText: n.text, sync: self)
        m.applyMeta(n)
        m.pendingConfirms = (n.pendingConfirms ?? []).compactMap { $0.count == 2 ? ($0[0], $0[1]) : nil }
        mirrors[n.id] = m
        controller.attachMirror(w)
        if n.locked ?? RemoteClient.shared.isLockedMirror(w.id) { setMirrorLock(w, true) }
        if let channel { m.attach(to: channel) } else { m.detach() }
        // A docked pair the host sent before this mirror existed.
        RemoteClient.shared.applyHostLinks()
        Log.info("notesync", "mirror of \(n.id.prefix(8)) \"\(w.title)\" from \(p.name)\(channel == nil ? " (offline)" : "")")
        return m
    }

    private func removeMirror(_ m: RemoteNoteMirror, animate: Bool = true) {
        mirrors[m.id] = nil
        m.stop()
        let w = m.window
        controller?.mirrorWindowRemoved(w)
        w.isClosing = true
        if animate { w.animateOut { w.removeFromSuperview() } } else { w.removeFromSuperview() }
    }

    /// The mirror's text, kept for the next launch and for the owner.
    func mirrorChanged(_ m: RemoteNoteMirror, gap: CGFloat = CanvasGrid.gap) {
        guard let p = peers[m.peerID], var n = p.notes[m.id] else { return }
        n.text = m.hostText
        n.local = m.pane.text == m.hostText ? nil : m.pane.text
        n.color = m.pane.colorId
        n.pendingConfirms = m.pendingConfirms.isEmpty ? nil : m.pendingConfirms.map { [$0.key, $0.body] }
        let f = m.window.frame
        (n.x, n.y, n.w, n.h) = (f.minX, f.minY, f.width, f.height)
        n.gap = Double(gap)
        guard p.notes[m.id] != n else { return }
        p.notes[m.id] = n
        p.save()
    }

    /// A mirror's text that the owner will never take (the note is gone
    /// there) becomes a note of this Mac: nothing typed is lost.
    private func keepAsLocalNote(_ m: RemoteNoteMirror) {
        guard m.pane.text != m.hostText,
              !m.pane.text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
              let controller else { return }
        let w = controller.addNote(text: m.pane.text, frame: m.window.frame, focus: false,
                                   color: m.pane.colorId, preserveFrame: true, created: m.pane.createdAt)
        Log.warn("notesync", "note \(m.id.prefix(8)) is gone on its Mac; the unsent edits stay here as \(w.id.prefix(8))")
        Toast.shared.show(L("Your edits kept as a new note", "\(w.title)"), kind: .info, duration: 6)
    }

    // MARK: - Mirror actions (from the canvas)

    /// A regap moved this copy here (0.4.486): remember where, send nothing.
    func mirrorSettled(_ w: CanvasWindowView, gap: CGFloat = CanvasGrid.gap) {
        if let m = mirror(for: w) { mirrorChanged(m, gap: gap) }
    }

    func mirrorFrameChanged(_ w: CanvasWindowView) {
        guard !applyingOwnerFrame, let m = mirror(for: w) else { return }
        mirrorChanged(m)
        guard let ch = m.channel else { return }
        mirrorFrameBatcher.submit(m.id, (w.frame, ch, CanvasGrid.gap))
    }

    private lazy var mirrorFrameBatcher = Coalescer<String, (rect: NSRect, ch: Channel, gap: CGFloat)>(
        interval: 1.0 / 30.0,
        emit: { [unowned self] id, p in
            var op: [String: Any] = ["id": id, "x": p.rect.minX, "y": p.rect.minY, "w": p.rect.width, "h": p.rect.height,
                                     "gap": Double(p.gap)]
            if self.controller?.isPersonDragging == true { op["drag"] = true; self.draggedMirrorIDs.insert(id) }
            p.ch.op("frame", op)
        })

    /// Notes whose frames went out marked `drag` since the last drop (0.4.160).
    private var draggedMirrorIDs: Set<String> = []
    private var draggedOwnIDs: Set<String> = []

    func resendDraggedFrames() {
        let mirrorIDs = draggedMirrorIDs, ownIDs = draggedOwnIDs
        draggedMirrorIDs = []
        draggedOwnIDs = []
        for id in mirrorIDs {
            guard let m = mirrors[id], let ch = m.channel, !m.window.isClosing else { continue }
            mirrorFrameBatcher.submit(id, (m.window.frame, ch, CanvasGrid.gap))
        }
        for id in ownIDs {
            guard let (own, _) = ownNote(id), !own.isClosing else { continue }
            ownFrameBatcher.submit(id, (own.frame, nil, CanvasGrid.gap))
        }
    }

    /// Red dot on the other Mac's note: it is closed (archived) there.
    /// ⌘Z of a note of the other Mac closed from here: its owner reopens it.
    func askToReopen(id: String, peer: String?) -> Bool {
        guard let peer, let ch = liveChannel(for: peer) else { return false }
        ch.op("reopen", ["id": id])
        return true
    }

    func closeMirror(_ w: CanvasWindowView) {
        guard let m = mirror(for: w), let p = peers[m.peerID] else { return }
        m.flush()
        if let ch = m.channel {
            ch.op("close", ["id": m.id])
            // An empty note has nothing for the archive there.
            let empty = m.pane.text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
            Toast.shared.show(empty ? L("Note closed on %@", p.name) : L("Note archived on %@", p.name), kind: .success, duration: 3)
        } else {
            p.notes[m.id]?.closePending = true
            p.save(now: true)
            Toast.shared.show(L("%@ is away: closes later", "\(p.name)"), kind: .info, duration: 4)
        }
        removeMirror(m)
    }

    /// True while the owner's lock is applied to a mirror (not sent back).
    private(set) var applyingLock = false

    private func setMirrorLock(_ w: CanvasWindowView, _ locked: Bool) {
        guard w.isLocked != locked, let controller else { return }
        applyingLock = true
        controller.setLocked(w, locked)
        applyingLock = false
    }

    /// The person locked the other Mac's note here: it locks there too.
    func mirrorLockChanged(_ w: CanvasWindowView) {
        guard !applyingLock, let m = mirror(for: w), let ch = m.channel else { return }
        ch.op("lock", ["id": m.id, "locked": w.isLocked])
    }

    /// Close All: the mirror only stops showing; the next sync brings it back.
    func dropMirror(_ w: CanvasWindowView) {
        guard let m = mirror(for: w) else { return }
        m.flush()
        removeMirror(m, animate: false)
    }

    // MARK: - Own notes (to the other Mac)

    private func ownNotes() -> [(CanvasWindowView, NotePane)] {
        (controller?.canvasWindows ?? []).compactMap { w in
            guard w.kind == .note, !w.isNoteMirror, let pane = w.contentPane as? NotePane else { return nil }
            return (w, pane)
        }
    }

    /// The canvas here is still being restored: its notes are not all back.
    var restoring: Bool { controller?.isRestoring ?? false }

    /// How long a copy waits for a note its Mac did not know (a restart).
    var goneGrace: TimeInterval = 15

    /// Edits and answers for notes not back yet, replayed once the canvas is.
    private var heldWhileRestoring: [(msg: [String: Any], ch: Channel)] = []

    /// An edit or answer for a note that is not on this canvas. Mid-restore
    /// it waits; otherwise the other Mac hears the note is not here.
    private func unknownNote(_ id: String, _ msg: [String: Any], from ch: Channel) {
        if restoring {
            if heldWhileRestoring.count < 500 { heldWhileRestoring.append((msg, ch)) }
            return
        }
        ch.op("gone", ["id": id])
    }

    /// The canvas is whole again (launch, profile switch): every
    /// subscriber gets the complete list, then what waited is applied.
    func canvasRestored() {
        for ch in subscribers() { sendAll(ch) }
        let held = heldWhileRestoring
        heldWhileRestoring = []
        for (msg, ch) in held where ch.isOpen { receive(msg, from: ch) }
        if !held.isEmpty { Log.info("notesync", "\(held.count) note message(s) applied after the restore") }
    }

    private func ownNote(_ id: String) -> (CanvasWindowView, NotePane)? {
        guard let w = controller?.canvasWindows.first(where: { $0.id == id }),
              w.kind == .note, !w.isNoteMirror, let pane = w.contentPane as? NotePane else { return nil }
        return (w, pane)
    }

    /// The note's state for one connection: its text as a patch against
    /// what this connection got last, task dates and ticks only when they
    /// changed.
    func state(of w: CanvasWindowView, _ pane: NotePane, for ch: Channel) -> [String: Any] {
        let id = w.id, text = pane.text
        var s: [String: Any] = [
            "id": id, "title": w.title,
            "x": w.frame.minX, "y": w.frame.minY, "w": w.frame.width, "h": w.frame.height,
            // The gap the frame stands at (26.12): the copy lands on the same cells.
            "gap": Double(CanvasGrid.gap),
            "color": pane.colorId, "created": pane.createdAt.timeIntervalSince1970,
            "locked": w.isLocked, "agent": pane.agentNote,
        ]
        s.merge(Self.encode(text, after: ch.sentText[id])) { _, new in new }
        ch.sentText[id] = text
        let hash = Self.hash(text)
        var ring = ch.sentRing[id] ?? []
        if ring.last?.hash != hash { ring.append((hash, text)) }
        if ring.count > 8 { ring.removeFirst(ring.count - 8) }
        ch.sentRing[id] = ring
        NoteJournal.shared.trackTasks(id, text)
        var times: [String: [Double]] = [:]
        for (k, t) in NoteJournal.shared.allTaskTimes(note: id) {
            times[k] = [t.created.timeIntervalSince1970, t.updated.timeIntervalSince1970]
        }
        let confirmed = NoteJournal.shared.confirmedAnswers(note: id)
        if let last = ch.sentMeta[id] {
            // Only what changed: a note with two thousand tasks has a big map.
            let t = Self.delta(last.times, times), c = Self.delta(last.confirmed, confirmed)
            if !t.changed.isEmpty { s["timesChanged"] = t.changed }
            if !t.removed.isEmpty { s["timesRemoved"] = t.removed }
            if !c.changed.isEmpty { s["confirmedChanged"] = c.changed }
            if !c.removed.isEmpty { s["confirmedRemoved"] = c.removed }
        } else {
            s["times"] = times
            s["confirmed"] = confirmed
        }
        ch.sentMeta[id] = (times, confirmed)
        let est = NoteJournal.shared.allEstimates(note: id).mapValues(\.wire)
        if let last = ch.sentEst[id] {
            let e = Self.delta(last, est)
            if !e.changed.isEmpty { s["estChanged"] = e.changed }
            if !e.removed.isEmpty { s["estRemoved"] = e.removed }
        } else if !est.isEmpty {
            s["est"] = est
        }
        ch.sentEst[id] = est
        if let url = MainActor.assumeIsolated({ NoteShare.shared.url(for: id) }) { s["share"] = url.absoluteString }
        return s
    }

    /// A state as received; nil text means the patch did not fit (a
    /// full resend is asked for). Missing task dates or ticks: unchanged.
    static func parseNote(_ d: [String: Any], text: String, old: PeerNote?) -> PeerNote? {
        guard let id = d["id"] as? String else { return nil }
        // Not a number (-1e999 reads as infinity) counts as missing: the copy
        // on disk could not be written with one (26.12 re-review).
        func num(_ k: String) -> Double {
            let v = (d[k] as? Double) ?? (d[k] as? Int).map(Double.init) ?? 0
            return v.isFinite ? v : 0
        }
        var n = PeerNote(id: id, text: text, local: nil, title: (d["title"] as? String) ?? NotePane.titleFrom(text: text),
                         x: num("x"), y: num("y"), w: num("w"), h: num("h"),
                         color: d["color"] as? String, created: Date(timeIntervalSince1970: num("created")))
        n.confirmed = (d["confirmed"] as? [String: [String]])
            ?? apply(old?.confirmed ?? [:], d["confirmedChanged"] as? [String: [String]], d["confirmedRemoved"] as? [String])
        n.times = (d["times"] as? [String: [Double]])
            ?? apply(old?.times ?? [:], d["timesChanged"] as? [String: [Double]], d["timesRemoved"] as? [String])
        n.estimates = (d["est"] as? [String: [Double]])
            ?? apply(old?.est ?? [:], d["estChanged"] as? [String: [Double]], d["estRemoved"] as? [String])
        n.share = d["share"] as? String
        n.locked = d["locked"] as? Bool
        n.agent = d["agent"] as? Bool
        if let g = (d["gap"] as? NSNumber)?.doubleValue, g.isFinite, g >= 0 { n.gap = g }
        if n.w < 1 || n.h < 1 { (n.w, n.h) = (Double(PaneKind.note.defaultSize.width), Double(PaneKind.note.defaultSize.height)) }
        return n
    }

    static func delta<V: Equatable>(_ old: [String: V], _ new: [String: V]) -> (changed: [String: V], removed: [String]) {
        (new.filter { old[$0.key] != $0.value }, old.keys.filter { new[$0] == nil })
    }

    static func apply<V>(_ base: [String: V], _ changed: [String: V]?, _ removed: [String]?) -> [String: V] {
        var out = base
        for k in removed ?? [] { out[k] = nil }
        for (k, v) in changed ?? [:] { out[k] = v }
        return out
    }

    /// The last complete line of a history file, read from its end.
    static func tailEntry(_ url: URL) -> NoteJournal.Entry? {
        // Throwing calls: the old ones end the app on an I/O error (0.4.171).
        guard let handle = try? FileHandle(forReadingFrom: url) else { return nil }
        defer { try? handle.close() }
        guard let size = try? handle.seekToEnd(), size > 0 else { return nil }
        var window: UInt64 = 1 << 20
        while true {
            let start = size > window ? size - window : 0
            guard (try? handle.seek(toOffset: start)) != nil,
                  let data = try? handle.readToEnd() else { return nil }
            let lines = data.split(separator: 0x0A)
            // A line cut by the window start is not whole: only trust the
            // last line when an earlier newline (or the file start) bounds it.
            if let last = lines.last, start == 0 || lines.count > 1 {
                do { return try JSONDecoder().decode(NoteJournal.Entry.self, from: Data(last)) } catch {
                    logUnreadable("last history line of \(url.deletingPathExtension().lastPathComponent.prefix(8))", bytes: last.count, error)
                    return nil
                }
            }
            if start == 0 { return nil }
            window *= 4
        }
    }

    // MARK: - What the other Mac sends

    /// An id of the other Mac (a Mac, a note) that may name a file or a
    /// folder here: letters, digits and dashes, 1…64 (a UUID is 36).
    static func isWireID(_ id: String) -> Bool {
        let u = id.utf8
        return (1...64).contains(u.count) && u.allSatisfy { b in
            (b >= 0x30 && b <= 0x39) || (b >= 0x41 && b <= 0x5A) || (b >= 0x61 && b <= 0x7A) || b == 0x2D
        }
    }

    private static var unreadableLogged: [String: (at: Date, skipped: Int)] = [:]

    /// A line or message from the other Mac that could not be read: one
    /// log line per kind every 30 s, with its size and the reason, never
    /// its content (it can be any text of a note).
    static func logUnreadable(_ what: String, bytes: @autoclosure () -> Int, _ error: Error? = nil, now: Date = Date()) {
        let reason = error.map { e -> String in
            if case DecodingError.dataCorrupted = e { return "not JSON" }
            if case DecodingError.keyNotFound(let k, _) = e { return "no \(k.stringValue)" }
            if case DecodingError.typeMismatch = e { return "wrong type" }
            return "unreadable"
        }
        if let last = unreadableLogged[what], now.timeIntervalSince(last.at) < 30 {
            unreadableLogged[what]?.skipped += 1
            return
        }
        let skipped = unreadableLogged[what]?.skipped ?? 0
        unreadableLogged[what] = (now, 0)
        Log.warn("notesync", "skipped \(what), \(bytes()) bytes\(reason.map { ", \($0)" } ?? "")"
                 + (skipped > 0 ? " (and \(skipped) more since the last line)" : ""))
    }

    // MARK: - Line patches

    /// FNV-1a over UTF-8: the same text gives the same hash on both Macs.
    static func hash(_ text: String) -> String {
        var h: UInt64 = 0xcbf29ce484222325
        for b in text.utf8 { h = (h ^ UInt64(b)) &* 0x100000001b3 }
        return String(h, radix: 16)
    }

    /// One block of changed lines between the common head and tail: cheap
    /// (linear) and small for every edit that touches one place.
    static func linePatch(from a: String, to b: String) -> [Any] {
        let x = NoteMerge.lines(a), y = NoteMerge.lines(b)
        var head = 0
        while head < x.count, head < y.count, x[head] == y[head] { head += 1 }
        var tail = 0
        while tail < x.count - head, tail < y.count - head, x[x.count - 1 - tail] == y[y.count - 1 - tail] { tail += 1 }
        return [head, x.count - tail, Array(y[head..<(y.count - tail)])]
    }

    static func applyPatch(_ p: [Any], to a: String) -> String? {
        guard p.count == 3, let start = p[0] as? Int, let end = p[1] as? Int, let lines = p[2] as? [String] else { return nil }
        var x = NoteMerge.lines(a)
        guard start >= 0, start <= end, end <= x.count else { return nil }
        x.replaceSubrange(start..<end, with: lines)
        return x.joined(separator: "\n")
    }

    /// `text`, or `patch` + `base`/`hash` when there is a previous text and
    /// the patch is the smaller.
    static func encode(_ text: String, after previous: String?) -> [String: Any] {
        guard let previous else { return ["text": text] }
        let p = linePatch(from: previous, to: text)
        let size = ((p[2] as? [String]) ?? []).reduce(0) { $0 + $1.utf8.count + 1 }
        guard size < text.utf8.count / 2 else { return ["text": text] }
        return ["patch": p, "base": hash(previous), "hash": hash(text)]
    }

    /// The text a message carries, given the text it may be a patch of.
    static func decode(_ d: [String: Any], previous: String?) -> String? {
        if let t = d["text"] as? String { return t }
        guard let p = d["patch"] as? [Any], let previous, d["base"] as? String == hash(previous),
              let t = applyPatch(p, to: previous), d["hash"] as? String == hash(t) else { return nil }
        return t
    }

    /// Any change of an own note (text, color, a confirmed answer). The
    /// state is read when it goes out, never queued stale.
    func ownChanged(_ w: CanvasWindowView) {
        guard w.kind == .note, !w.isNoteMirror, !subscribers().isEmpty else { return }
        stateBatcher.submit(w.id, true)
    }

    private lazy var stateBatcher = Coalescer<String, Bool>(
        interval: 0.12, leadingEdge: true,
        emit: { [unowned self] id, _ in
            guard let (w, pane) = self.ownNote(id) else { return }
            for ch in self.subscribers() { ch.op("state", ["note": self.state(of: w, pane, for: ch)]) }
        })

    private var applyingPeerFrame: Channel?
    private var applyingOwnerFrame = false

    /// `gap`: the gap the frame stands at (a regap cut short settles after
    /// the gap changed again).
    func ownFrameChanged(_ w: CanvasWindowView, gap: CGFloat = CanvasGrid.gap) {
        guard w.kind == .note, !w.isNoteMirror, !subscribers().isEmpty else { return }
        ownFrameBatcher.submit(w.id, (w.frame, applyingPeerFrame, gap))
    }

    private lazy var ownFrameBatcher = Coalescer<String, (rect: NSRect, skip: Channel?, gap: CGFloat)>(
        interval: 1.0 / 30.0,
        emit: { [unowned self] id, p in
            var op: [String: Any] = ["id": id, "x": p.rect.minX, "y": p.rect.minY, "w": p.rect.width, "h": p.rect.height,
                                     "gap": Double(p.gap)]
            if self.controller?.isPersonDragging == true { op["drag"] = true; self.draggedOwnIDs.insert(id) }
            for ch in self.subscribers() {
                // The sender of a move has it already.
                ch.sentFrame[id] = p.rect
                if ch !== p.skip { ch.op("frame", op) }
            }
        })

    func ownClosed(_ w: CanvasWindowView) {
        guard w.kind == .note, !w.isNoteMirror else { return }
        stateBatcher.discard(w.id)
        ownFrameBatcher.discard(w.id)
        for ch in subscribers() {
            // `closed`: the person closed it here, the other Mac may keep its
            // unsent edits as its own note (0.4.143).
            ch.op("gone", ["id": w.id, "closed": true])
            ch.sentText[w.id] = nil
            ch.sentRing[w.id] = nil
            ch.sentMeta[w.id] = nil
            ch.sentEst[w.id] = nil
        }
    }

    /// The canvas was rebuilt (profile switch): the other Mac gets the
    /// notes of this profile.
    func canvasRebuilt() {
        guard !restoring else { return } // canvasRestored sends it, complete
        for ch in subscribers() { sendAll(ch) }
    }

    func ownHistory(_ id: String, _ entry: NoteJournal.Entry) {
        guard ownNote(id) != nil, !subscribers().isEmpty else { return }
        for ch in subscribers() {
            var e: [String: Any] = ["t": entry.t.timeIntervalSince1970, "source": entry.source]
            e.merge(Self.encode(entry.text, after: ch.sentHistory[id])) { _, new in new }
            ch.sentHistory[id] = entry.text
            ch.op("history", ["id": id, "entries": [e]])
        }
    }

    /// Versions after `after`, in messages of up to 40: each opens with a
    /// full text, the rest are patches of the one before.
    private func sendHistory(_ id: String, after: Double, on ch: Channel) {
        // Nothing newer (the usual reconnect): only the file's tail is read.
        guard let newest = Self.tailEntry(NoteJournal.shared.historyURL(id)),
              newest.t.timeIntervalSince1970 > after + 0.001 else { return }
        let entries = NoteJournal.shared.history(id).filter { $0.t.timeIntervalSince1970 > after + 0.001 }
        guard !entries.isEmpty else { return }
        var start = 0
        while start < entries.count {
            let chunk = entries[start..<min(start + 40, entries.count)]
            var previous: String?
            let wire: [[String: Any]] = chunk.map { e in
                var d: [String: Any] = ["t": e.t.timeIntervalSince1970, "source": e.source]
                d.merge(Self.encode(e.text, after: previous)) { _, new in new }
                previous = e.text
                return d
            }
            ch.op("history", ["id": id, "entries": wire])
            start += 40
        }
        ch.sentHistory[id] = entries.last?.text
    }

    func ownArchiveChanged() {
        guard !subscribers().isEmpty else { return }
        archiveBatcher.submit("archive", true)
    }

    private lazy var archiveBatcher = Coalescer<String, Bool>(
        interval: 0.5,
        emit: { [unowned self] _, _ in
            let list = NoteArchive.shared.notes.map(Self.wire)
            for ch in self.subscribers() { ch.op("archive", ["notes": list]) }
        })

    private func sendAll(_ ch: Channel) {
        ch.sentText = [:]
        ch.sentRing = [:]
        ch.sentMeta = [:]
        ch.sentEst = [:]
        let notes = ownNotes().map { state(of: $0.0, $0.1, for: ch) }
        ch.sentFrame = Dictionary(ownNotes().map { ($0.0.id, $0.0.frame) }, uniquingKeysWith: { a, _ in a })
        ch.op("all", ["notes": notes, "archive": NoteArchive.shared.notes.map(Self.wire)])
    }

    // MARK: - Wire forms

    /// A history version; a patch is applied to `previous` (the version
    /// before it). Nil when it cannot be read.
    static func entry(_ d: [String: Any], previous: String?) -> NoteJournal.Entry? {
        guard let t = (d["t"] as? Double) ?? (d["t"] as? Int).map(Double.init),
              let text = decode(d, previous: previous) else { return nil }
        return NoteJournal.Entry(t: Date(timeIntervalSince1970: t), source: (d["source"] as? String) ?? "", text: text)
    }

    static func wire(_ n: ArchivedNote) -> [String: Any] {
        var d: [String: Any] = ["id": n.id, "title": n.title, "text": n.text,
                                "created": n.created.timeIntervalSince1970, "closed": n.closed.timeIntervalSince1970,
                                "done": n.done, "total": n.total]
        if let c = n.color { d["color"] = c }
        return d
    }

    static func archived(_ d: [String: Any]) -> ArchivedNote? {
        guard let id = d["id"] as? String, let text = d["text"] as? String else { return nil }
        func num(_ k: String) -> Double { (d[k] as? Double) ?? (d[k] as? Int).map(Double.init) ?? 0 }
        return ArchivedNote(id: id, title: (d["title"] as? String) ?? NotePane.titleFrom(text: text), text: text,
                            color: d["color"] as? String, created: Date(timeIntervalSince1970: num("created")),
                            closed: Date(timeIntervalSince1970: num("closed")),
                            done: (d["done"] as? Int) ?? 0, total: (d["total"] as? Int) ?? 0)
    }

    // MARK: - Receiving

    func receive(_ msg: [String: Any], from ch: Channel) {
        ch.lastReceived = Date()
        let op = (msg["op"] as? String) ?? ""
        // Ids of the other Mac name folders and files here (`Peers/<mac>/`,
        // `history/<note>.jsonl`): only plain ones are taken (26.12; `../`
        // left the folder).
        if let id = msg["id"] as? String, !Self.isWireID(id) {
            Self.logUnreadable("\(Self.isWireID(op) ? op.prefix(16) : "?") with a bad note id", bytes: id.utf8.count)
            return
        }
        if op == "attach" {
            guard let pid = msg["peer"] as? String, pid != selfID else { return }
            guard Self.isWireID(pid) else {
                Self.logUnreadable("attach with a bad Mac id", bytes: pid.utf8.count)
                return
            }
            ch.peerID = pid
            ch.subscribed = true
            let p = peer(pid, name: (msg["name"] as? String) ?? ch.name)
            if p.hidden { p.hidden = false; p.save() }
            // A list sent mid-restore lacks the notes not back yet, and the
            // other Mac takes a missing note for a closed one (0.4.143).
            if !restoring { sendAll(ch) }
            // History the copy here lacks: the newest version kept per note.
            var have: [String: Double] = [:]
            for id in p.notes.keys { have[id] = p.lastEntry(id)?.t.timeIntervalSince1970 ?? 0 }
            for n in p.archive where have[n.id] == nil { have[n.id] = p.lastEntry(n.id)?.t.timeIntervalSince1970 ?? 0 }
            ch.op("want", ["have": have])
            // What the agents here learnt about their estimates (0.4.174).
            sendEstimateRecords(Array(EstimateHistory.shared.records.suffix(200)), on: ch)
            Log.info("notesync", "\(p.name) attached (\(ownNotes().count) own notes sent)")
            return
        }
        guard let pid = ch.peerID, let p = peers[pid] else { return }
        switch op {
        case "all":
            receiveAll(msg, peer: p, from: ch)
        case "state":
            guard let d = msg["note"] as? [String: Any],
                  let n = readState(d, peer: p, from: ch, ack: msg["ack"] as? Int) else { return }
            receiveState(n, ack: msg["ack"] as? Int, peer: p, from: ch)
        case "resend":
            // A patch did not fit there: the whole text goes once more.
            guard let id = msg["id"] as? String, let (w, pane) = ownNote(id) else { return }
            ch.sentText[id] = nil
            ch.sentMeta[id] = nil
            ch.sentEst[id] = nil
            var reply: [String: Any] = ["note": state(of: w, pane, for: ch)]
            if let ack = msg["ack"] as? Int { reply["ack"] = ack }
            ch.op("state", reply)
        case "edit-full":
            guard let id = msg["id"] as? String, let seq = msg["seq"] as? Int else { return }
            mirrors[id]?.resendFull(seq: seq)
        case "gone":
            guard let id = msg["id"] as? String else { return }
            guard msg["closed"] as? Bool == true || p.archive.contains(where: { $0.id == id }) else {
                // Not known there right now (a restart restoring its canvas):
                // the copy waits for the note to come back before it turns
                // into a note of this Mac (the duplicate of 22.11, 0.4.143).
                if let m = mirrors[id] {
                    let asked = Date()
                    Log.warn("notesync", "note \(id.prefix(8)) unknown on \(p.name) for now; the copy waits")
                    DispatchQueue.main.asyncAfter(deadline: .now() + goneGrace) { [weak self, weak m] in
                        guard let self, let m, self.mirrors[id] === m,
                              (m.lastStateAt ?? .distantPast) < asked else { return }
                        p.notes[id] = nil
                        p.save()
                        self.keepAsLocalNote(m)
                        self.controller?.forgetLinks(of: m.window.id)
                        self.removeMirror(m)
                        Log.info("notesync", "note \(id.prefix(8)) did not come back on \(p.name)")
                    }
                }
                return
            }
            p.notes[id] = nil
            p.save()
            if let m = mirrors[id] {
                keepAsLocalNote(m)
                controller?.forgetLinks(of: m.window.id)
                removeMirror(m)
                Log.info("notesync", "note \(id.prefix(8)) closed on \(p.name)")
            }
        case "frame":
            guard let id = msg["id"] as? String else { return }
            func num(_ k: String) -> CGFloat? {
                (msg[k] as? Double).map { CGFloat($0) } ?? (msg[k] as? Int).map { CGFloat($0) }
            }
            guard let x = num("x"), let y = num("y"), let w = num("w"), let h = num("h") else { return }
            // At the gap here (0.4.523): the other Mac may be a step of Window Gap off.
            let rect = CanvasGrid.peerFrame(CanvasWindowView.sanitizedFrame(NSRect(x: x, y: y, width: w, height: h)), msg)
            if let (own, _) = ownNote(id) {
                applyingPeerFrame = ch
                own.remoteMovedAt = Date()
                own.noteRemoteDrag(msg)
                own.frame = rect
                applyingPeerFrame = nil
            } else if let m = mirrors[id] {
                if controller?.holdRegapFrame(m.window, rect) == true { return }
                applyingOwnerFrame = true
                m.window.noteRemoteDrag(msg)
                // Exactly where the owner has it (0.4.140): one canvas on both Macs.
                m.window.frame = rect
                applyingOwnerFrame = false
                mirrorChanged(m)
                controller?.scheduleMirrorOverlapCheck()
            }
        case "edit":
            receiveEdit(msg, peer: p, from: ch)
        case "confirm":
            guard let id = msg["id"] as? String, let key = msg["key"] as? String,
                  let body = msg["body"] as? String else { return }
            guard let (_, pane) = ownNote(id) else { unknownNote(id, msg, from: ch); return }
            pane.confirmFromPeer(key: key, body: body)
            Log.info("notesync", "note \(id.prefix(8)): answer confirmed on \(p.name)")
        case "share":
            // Share Note pressed in this note's copy on the other Mac (0.4.191).
            guard let id = msg["id"] as? String, let (_, pane) = ownNote(id) else { return }
            Log.info("notesync", "note \(id.prefix(8)): sharing asked from \(p.name)")
            shareRequests += 1
            pane.shareForPeer()
        case "close":
            guard let id = msg["id"] as? String, let (w, _) = ownNote(id) else { return }
            Log.info("notesync", "note \(id.prefix(8)) closed from \(p.name)")
            controller?.closeWindow(w)
        case "lock":
            guard let id = msg["id"] as? String, let (w, _) = ownNote(id) else { return }
            controller?.setLocked(w, msg["locked"] as? Bool ?? false)
            Log.info("notesync", "note \(id.prefix(8)) \((msg["locked"] as? Bool ?? false) ? "locked" : "unlocked") from \(p.name)")
        case "reopen":
            // ⌘Z on the other Mac for a note of this Mac it closed.
            guard let id = msg["id"] as? String else { return }
            let back = controller?.reopenClosed(id: id) ?? false
            Log.info("notesync", "note \(id.prefix(8)) reopen asked from \(p.name): \(back ? "reopened" : "not in history")")
        case "unarchive":
            guard let id = msg["id"] as? String else { return }
            if NoteArchive.shared.remove(id: id) != nil {
                Log.info("notesync", "archived note \(id.prefix(8)) went back to the canvas on \(p.name)")
            }
        case "archive":
            p.archive = ((msg["notes"] as? [[String: Any]]) ?? []).compactMap(Self.archived)
            p.pendingUnarchive.removeAll { id in !p.archive.contains { $0.id == id } }
            p.save()
        case "want":
            let have = (msg["have"] as? [String: Double]) ?? [:]
            var ids = Set(ownNotes().map(\.0.id))
            ids.formUnion(NoteArchive.shared.notes.map(\.id))
            if let only = msg["only"] as? [String] { ids.formIntersection(only) }
            for id in ids { sendHistory(id, after: have[id] ?? 0, on: ch) }
        case "history":
            guard let id = msg["id"] as? String else { return }
            var previous = p.lastEntry(id)?.text
            var read: [NoteJournal.Entry] = []
            for d in (msg["entries"] as? [[String: Any]]) ?? [] {
                guard let e = Self.entry(d, previous: previous) else {
                    // A gap: ask for everything after the last version kept.
                    p.appendHistory(id, read)
                    let last = p.lastEntry(id)?.t.timeIntervalSince1970 ?? 0
                    ch.op("want", ["have": [id: last], "only": [id]])
                    return
                }
                read.append(e)
                previous = e.text
            }
            p.appendHistory(id, read)
        case "est-records":
            receiveEstimateRecords(msg)
        default:
            Self.logUnreadable("unknown op \"\(Self.isWireID(op) ? op.prefix(16) : "?")\"",
                               bytes: (try? JSONSerialization.data(withJSONObject: msg))?.count ?? 0)
        }
    }

    /// A state's text from its patch; a patch that does not fit asks for
    /// the whole text and the state is skipped.
    private func readState(_ d: [String: Any], peer p: Peer, from ch: Channel, ack: Int? = nil) -> PeerNote? {
        guard let id = d["id"] as? String, Self.isWireID(id) else {
            Self.logUnreadable("note state without a good id", bytes: (d["id"] as? String)?.utf8.count ?? 0)
            return nil
        }
        guard let text = Self.decode(d, previous: ch.receivedText[id]) else {
            var ask: [String: Any] = ["id": id]
            if let ack { ask["ack"] = ack }   // the answer to an edit must still arrive
            ch.op("resend", ask)
            return nil
        }
        ch.receivedText[id] = text
        return Self.parseNote(d, text: text, old: p.notes[id])
    }

    private func receiveAll(_ msg: [String: Any], peer p: Peer, from ch: Channel) {
        ch.receivedText = [:]
        let list = ((msg["notes"] as? [[String: Any]]) ?? []).compactMap { readState($0, peer: p, from: ch) }
        let ids = Set(list.map(\.id))
        // Notes closed there while this Mac was away.
        for (id, m) in mirrors where m.peerID == p.id && !ids.contains(id) {
            keepAsLocalNote(m)
            controller?.forgetLinks(of: m.window.id)
            removeMirror(m)
        }
        for id in p.notes.keys where !ids.contains(id) { p.notes[id] = nil }
        for n in list {
            receiveState(n, ack: nil, peer: p, from: ch)
            mirrors[n.id]?.window.mirrorResyncedAt = Date()
            // Where the owner has it: a move lost while apart is not lost for
            // good (0.4.163). Not under the person's hand.
            if let m = mirrors[n.id], !m.window.isBeingDragged {
                // On its cells at the gap here (26.12).
                let rect = CanvasWindowView.sanitizedFrame(n.frameHere)
                if m.window.frame != rect {
                    applyingOwnerFrame = true
                    m.window.frame = rect
                    applyingOwnerFrame = false
                    mirrorChanged(m)
                    controller?.scheduleMirrorOverlapCheck()
                }
            }
        }
        if let a = msg["archive"] as? [[String: Any]] { p.archive = a.compactMap(Self.archived) }
        // What waited for this Mac: closes and notes taken out of its archive.
        for (id, n) in p.notes where n.closePending == true {
            ch.op("close", ["id": id])
            p.notes[id] = nil
        }
        for id in p.pendingUnarchive { ch.op("unarchive", ["id": id]) }
        p.pendingUnarchive = []
        p.save()
        Log.info("notesync", "\(p.name): \(list.count) note(s), \(p.archive.count) archived")
    }

    private func receiveState(_ incoming: PeerNote, ack: Int?, peer p: Peer, from ch: Channel) {
        var n = incoming
        if let old = p.notes[n.id] {
            n.local = old.local
            n.closePending = old.closePending
            n.pendingConfirms = old.pendingConfirms
        }
        p.notes[n.id] = n
        p.save()
        guard n.closePending != true, !p.hidden else { return }
        if let m = mirrors[n.id] {
            // Moves travel as `frame` messages only: a state that went out
            // while the mirror was being dragged must not pull it back.
            if !m.isOnline { m.attach(to: ch) }
            if m.channel === ch { m.receive(n, ack: ack) }
            if let locked = n.locked { setMirrorLock(m.window, locked) }
        } else if !n.text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty || isDockedHere(n.id) {
            makeMirror(n, peer: p, channel: ch)
        }
    }

    /// A note of the other Mac docked there to a terminal of this Mac.
    private func isDockedHere(_ noteID: String) -> Bool {
        controller?.crossNotes.values.contains { $0[noteID] != nil } ?? false
    }

    /// The other Mac docked its note to a terminal here (0.4.133): the Claude
    /// here follows and writes it through a mirror, so the mirror is made even
    /// for an empty note. Empty notes got none, and a Claude docked to a fresh
    /// note never learned of it and started a note of its own.
    @discardableResult
    func ensureMirror(noteID: String) -> RemoteNoteMirror? {
        if let m = mirrors[noteID] { return m }
        for p in peers.values where !p.hidden {
            guard let n = p.notes[noteID], n.closePending != true else { continue }
            return makeMirror(n, peer: p, channel: liveChannel(for: p.id))
        }
        return nil
    }

    private func receiveEdit(_ msg: [String: Any], peer p: Peer, from ch: Channel) {
        guard let id = msg["id"] as? String else { return }
        guard let (w, pane) = ownNote(id) else { unknownNote(id, msg, from: ch); return }
        let current = pane.text
        // The text the other Mac edited from: one this Mac sent it lately.
        var base: String?
        if let full = msg["baseText"] as? String {
            base = full
        } else if let h = msg["base"] as? String {
            base = Self.hash(current) == h ? current : ch.sentRing[id]?.last(where: { $0.hash == h })?.text
        }
        var incoming: String?
        if let t = msg["text"] as? String {
            incoming = t
        } else if let patch = msg["patch"] as? [Any], let base {
            incoming = Self.applyPatch(patch, to: base).flatMap { Self.hash($0) == msg["hash"] as? String ? $0 : nil }
        }
        if msg["text"] != nil || msg["patch"] != nil {
            guard let incoming, let base else {
                // Its base is gone from here: it sends the whole text again.
                ch.op("edit-full", ["id": id, "seq": msg["seq"] ?? 0])
                return
            }
            let agent = msg["agent"] as? Bool == true
            // An agent over there wrote in an empty note: it is the agent's now.
            if agent, !pane.agentNote, CanvasViewController.isEmptyNote(current) { pane.agentNote = true }
            var final = Self.mergeEdit(base: base, current: current, incoming: incoming, agent: agent) { t in
                NoteText.enforceLayout(t, doneAt: { NoteJournal.shared.doneAt(note: w.id, key: $0) }, previous: base)
            }
            // An agent's write over there takes Qeepl's order here, where the
            // note lives (22.11); the person's typing gets it from the
            // periodic pass once they paused.
            // Every task keeps its answer field: tasks an agent added over
            // there came without it, and hovering them showed no reply row (29.11).
            if agent, let controller { final = controller.laidOut(NoteText.ensureFields(final), w) }
            else { personEditAt[id] = Date() }
            if final != current {
                pane.applyExternalText(final, byPerson: agent ? nil : p.name)
                w.title = NotePane.titleFrom(text: final)
            }
        }
        if let color = msg["color"] as? String, color != pane.colorId {
            pane.applyColor(color)
            pane.onColorChange?()
        }
        if let est = msg["estimates"] as? [String: [Double]] {
            let boxes = Dictionary(NoteText.tasks(in: pane.text).map { ($0.text, $0.box) }, uniquingKeysWith: { a, _ in a })
            for (key, v) in est {
                guard let e = TaskEstimate(wire: v), boxes[key] != nil else { continue }
                NoteJournal.shared.setEstimate(note: id, key: key, from: e.from, to: e.to, spinning: boxes[key] == ">")
            }
            pane.estimatesChanged()
            Log.info("notesync", "note \(id.prefix(8)): \(est.count) estimate(s) from \(p.name)")
        }
        var reply: [String: Any] = ["note": state(of: w, pane, for: ch)]
        if let seq = msg["seq"] as? Int { reply["ack"] = seq }
        ch.op("state", reply)
    }

    /// The note after the other Mac's edit. When Qeepl here re-ordered it
    /// since the text that Mac edited from (polls lifted after an update, a
    /// spinner moved up), a line merge sees moved blocks on one side and an
    /// edit on the other and keeps both: a task's field turned up twice
    /// (23.11). So both sides take the order first and the merge sees no move.
    /// The person's typing is laid out only in that case: otherwise the
    /// periodic pass orders it once they paused, as before.
    static func mergeEdit(base: String, current: String, incoming: String, agent: Bool,
                          layout: (String) -> String) -> String {
        if base == current { return incoming }
        let plain = { NoteMerge.mergeKeepingTasksWhole(base: base, ours: current, theirs: incoming) }
        let ordered = layout(base)
        guard ordered != base || agent else { return plain() }
        // The order here is not settled either (the person is typing here).
        guard layout(current) == current else { return plain() }
        return NoteMerge.mergeKeepingTasksWhole(base: ordered, ours: current, theirs: layout(incoming))
    }

    // MARK: - For agents and the archive

    /// The other Mac's note behind a mirror window id (`mirror-<id>`).
    func peerNote(forWindow windowID: String) -> (PeerNote, Peer)? {
        guard windowID.hasPrefix("mirror-") else { return nil }
        let id = String(windowID.dropFirst(7))
        for p in peers.values { if let n = p.notes[id] { return (n, p) } }
        return nil
    }

    func history(forWindow windowID: String) -> [NoteJournal.Entry]? {
        guard let (n, p) = peerNote(forWindow: windowID) else { return nil }
        return p.history(n.id)
    }

    /// A note from the other Mac's archive comes back on THIS canvas: a new
    /// note here with its text and history; the other Mac drops it from its
    /// archive (now or when it is back).
    @discardableResult
    func restorePeerArchived(_ note: ArchivedNote, frame: NSRect?, focus: Bool,
                             preserveFrame: Bool = false) -> CanvasWindowView? {
        guard let pid = note.peer, let p = peers[pid], let controller else { return nil }
        let id = UUID().uuidString
        NoteJournal.shared.importHistory(id, p.history(note.id))
        let w = controller.addNote(text: note.text, frame: frame, focus: focus, id: id, color: note.color,
                                   preserveFrame: preserveFrame, created: note.created)
        p.archive.removeAll { $0.id == note.id }
        if let ch = liveChannel(for: pid) {
            ch.op("unarchive", ["id": note.id])
        } else {
            p.pendingUnarchive.append(note.id)
        }
        p.save(now: true)
        Log.info("notesync", "archived note \(note.id.prefix(8)) of \(p.name) restored here as \(id.prefix(8))")
        return w
    }
}
