import AppKit

/// One note of the other Mac on this canvas: keeps its text in step with
/// the owner's. Edits go out one at a time (`seq`); the owner answers with
/// its text after merging (`ack`). Until that answer, the owner's other
/// updates are skipped for the text (the answer carries them anyway);
/// typing that went on meanwhile is merged over the answer.
final class RemoteNoteMirror {
    let id: String
    let peerID: String
    let window: CanvasWindowView
    let pane: NotePane
    weak var sync: NoteSync?
    private(set) weak var channel: NoteSync.Channel?
    /// The owner's text as last seen: the base of every merge here.
    private(set) var hostText: String
    private var inflight: (seq: Int, text: String)?
    private var seq = 0
    private var dirty = false
    private var colorDirty = false
    /// The owner's estimates of this note's tasks (0.4.164) and the ones an
    /// agent here gave that wait to go to the owner with the next edit.
    private var estimates: [String: TaskEstimate] = [:]
    private var pendingEstimates: [String: [Double]] = [:]

    func estimate(_ key: String) -> TaskEstimate? {
        estimates[key] ?? pendingEstimates[key].flatMap { TaskEstimate(wire: $0) }
    }

    /// An agent here estimated a task: the owner keeps the clock.
    func queueEstimate(key: String, from: Double, to: Double) {
        pendingEstimates[key] = [from, to]
        DispatchQueue.main.async { [weak self] in self?.flush() }
    }
    private var sendTimer: Timer?
    private var applyingHost = false

    private(set) var confirmed: [String: [String]] = [:]
    private var times: [String: (Date, Date)] = [:]
    private(set) var shareURL: String?
    /// Share Note pressed here, the link not back yet.
    private var shareAskedAt: Date?

    /// Asks the owner Mac to share the note; false without a live channel.
    func requestShare() -> Bool {
        guard let ch = channel, ch.isOpen else { return false }
        ch.op("share", ["id": id])
        let asked = Date()
        shareAskedAt = asked
        DispatchQueue.main.asyncAfter(deadline: .now() + 20) { [weak self] in
            guard let self, self.shareAskedAt == asked else { return }
            self.shareAskedAt = nil
            Toast.shared.show(L("The other Mac did not share the note"), kind: .error, duration: 4)
        }
        return true
    }
    /// Answers confirmed here while the owner was away.
    var pendingConfirms: [(key: String, body: String)] = []

    static let sendDelay: TimeInterval = 0.12
    /// The person's typing goes out on Return, on leaving the field or the
    /// note, and else after this pause (22.11): letter by letter it lagged,
    /// every key went to the owner and came back merged.
    static var personPause: TimeInterval = 4
    /// An edit with no answer this long goes again (a lost message).
    static let answerTimeout: TimeInterval = 20

    private var inflightAt: Date?
    private var lastSentAt: Date?
    private var lastAnswerAt: Date?
    private(set) var lastStateAt: Date?
    private var waitLogged = false
    init(id: String, peerID: String, window: CanvasWindowView, pane: NotePane, hostText: String, sync: NoteSync) {
        self.id = id
        self.peerID = peerID
        self.window = window
        self.pane = pane
        self.hostText = hostText
        self.sync = sync
        dirty = pane.text != hostText
        pane.remote = self
        pane.onTextChange = { [weak self] t in self?.localChanged(t) }
        pane.onColorChange = { [weak self] in
            guard let self else { return }
            let c = Theme.noteColor(self.pane.colorId)
            self.window.applyNoteTint(background: c.background, text: c.text)
            guard !self.applyingHost else { return }
            self.colorDirty = true
            self.sync?.mirrorChanged(self)
            self.scheduleSend()
        }
    }

    var isOnline: Bool { channel?.isOpen == true }

    func attach(to ch: NoteSync.Channel) {
        channel = ch
        waitLogged = false
        inflightAt = nil
        // An edit in flight when the link dropped may or may not have
        // landed: everything differing from the owner's text goes again,
        // merged over what the owner has now.
        inflight = nil
        dirty = pane.text != hostText
        window.isOfflineMirror = false
    }

    func detach() {
        channel = nil
        inflight = nil
        dirty = pane.text != hostText
        sendTimer?.invalidate()
        sendTimer = nil
        window.isOfflineMirror = true
    }

    func stop() {
        sendTimer?.invalidate()
        sendTimer = nil
        channel = nil
        pane.remote = nil
    }

    /// The next edit is an agent's write here, not the person's typing (0.4.132).
    private var agentEdit = false

    private func localChanged(_ t: String) {
        window.title = NotePane.titleFrom(text: t)
        guard !applyingHost else { return }
        if pane.applyingExternal { agentEdit = true }
        dirty = true
        sync?.mirrorChanged(self)
        // An agent's write goes at once; the person's typing waits for
        // Return, leaving the field, or a pause.
        if agentEdit { flush() } else { scheduleSend(after: Self.personPause) }
    }

    private func scheduleSend(after delay: TimeInterval = RemoteNoteMirror.sendDelay) {
        guard isOnline else {
            if !waitLogged {
                waitLogged = true
                Log.info("notesync", "note \(id.prefix(8)): edit waits, no open connection to its Mac")
            }
            return
        }
        sendTimer?.invalidate()
        // Common modes: a timer in the default mode alone waits out any
        // tracking loop (a drag, a menu).
        let t = Timer(timeInterval: delay, repeats: false) { [weak self] _ in
            MainActor.assumeIsolated {
                self?.sendTimer = nil
                self?.sendNow()
            }
        }
        RunLoop.main.add(t, forMode: .common)
        sendTimer = t
    }

    /// Sends what is typed now (an answer about to be confirmed, a close).
    func flush() {
        sendTimer?.invalidate()
        sendTimer = nil
        sendNow()
    }

    private func sendNow() {
        guard dirty || colorDirty || !pendingEstimates.isEmpty, inflight == nil else { return }
        guard let ch = channel, ch.isOpen else {
            if !waitLogged {
                waitLogged = true
                Log.info("notesync", "note \(id.prefix(8)): edit waits, no open connection to its Mac")
            }
            return
        }
        waitLogged = false
        var body: [String: Any] = ["id": id]
        let byAgent = agentEdit
        if dirty {
            seq += 1
            let text = pane.text
            inflight = (seq, text)
            body["seq"] = seq
            body["base"] = NoteSync.hash(hostText)
            let p = NoteSync.linePatch(from: hostText, to: text)
            body["patch"] = p
            body["hash"] = NoteSync.hash(text)
            if agentEdit { body["agent"] = true }
            agentEdit = false
            dirty = false
        }
        if colorDirty {
            body["color"] = pane.colorId
            colorDirty = false
        }
        if !pendingEstimates.isEmpty {
            body["estimates"] = pendingEstimates
            pendingEstimates = [:]
        }
        ch.op("edit", body)
        lastSentAt = Date()
        if let seq = body["seq"] as? Int {
            inflightAt = lastSentAt
            Log.info("notesync", "note \(id.prefix(8)): \(byAgent ? "agent" : "person") edit \(seq) sent to \(ch.name)")
        }
        if let f = inflight {
            // No answer in 10 s (a lost message): the edit goes again; the
            // owner's merge takes an edit it already has without doubling it.
            DispatchQueue.main.asyncAfter(deadline: .now() + 10) { [weak self] in
                guard let self, let now = self.inflight, now.seq == f.seq else { return }
                Log.warn("notesync", "note \(self.id.prefix(8)): no answer to edit \(f.seq), sending again")
                self.inflight = nil
                self.dirty = self.pane.text != self.hostText
                self.sendNow()
            }
        }
    }

    /// The owner no longer has the text this edit was made from: the
    /// whole text and its base go (rare: a long gap between two edits).
    func resendFull(seq: Int) {
        guard let f = inflight, f.seq == seq, let ch = channel, ch.isOpen else { return }
        ch.op("edit", ["id": id, "seq": seq, "text": f.text, "baseText": hostText])
    }

    func applyMeta(_ n: NoteSync.PeerNote) {
        confirmed = n.confirmed
        times = n.times.compactMapValues { v in
            v.count == 2 ? (Date(timeIntervalSince1970: v[0]), Date(timeIntervalSince1970: v[1])) : nil
        }
        let est = n.est.compactMapValues(TaskEstimate.init(wire:))
        if est != estimates {
            estimates = est
            pane.estimatesChanged()
        }
        shareURL = n.share
        // Shared on our request: the link goes to this Mac's clipboard.
        if shareAskedAt != nil, let link = n.share {
            shareAskedAt = nil
            NSPasteboard.general.clearContents()
            NSPasteboard.general.setString(link, forType: .string)
            Toast.shared.show(L("Link copied: %@", "\(link)"), kind: .success, duration: 4)
        }
        if let agent = n.agent, agent != pane.agentNote { pane.agentNote = agent }
        if !colorDirty, let c = n.color, c != pane.colorId {
            applyingHost = true
            pane.applyColor(c)
            pane.onColorChange?()
            applyingHost = false
        }
    }

    /// The owner's state of the note.
    func receive(_ n: NoteSync.PeerNote, ack: Int?) {
        applyMeta(n)
        let host = n.text
        let local = pane.text
        var merged: String?
        lastStateAt = Date()
        if let f = inflight {
            // Until the owner took our edit its text lacks it: wait for the
            // answer, which carries this update too.
            if let ack, ack >= f.seq {
                inflight = nil
                inflightAt = nil
                lastAnswerAt = Date()
                merged = local == f.text ? host : NoteMerge.mergeKeepingTasksWhole(base: f.text, ours: local, theirs: host)
            }
        } else {
            merged = local == hostText ? host : NoteMerge.mergeKeepingTasksWhole(base: hostText, ours: local, theirs: host)
        }
        if let merged {
            hostText = host
            if merged != local {
                applyingHost = true
                pane.applyExternalText(merged)
                applyingHost = false
                window.title = NotePane.titleFrom(text: merged)
            }
            dirty = pane.text != hostText
        }
        pane.remoteMarksChanged()
        if inflight == nil, dirty || colorDirty || !pendingEstimates.isEmpty {
            if agentEdit || colorDirty { scheduleSend() } else { scheduleSend(after: Self.personPause) }
        }
        if !pendingConfirms.isEmpty, inflight == nil, !dirty, let ch = channel, ch.isOpen {
            for c in pendingConfirms { ch.op("confirm", ["id": id, "key": c.key, "body": c.body]) }
            pendingConfirms = []
        }
        sync?.mirrorChanged(self)
    }

    /// The watchdog's check (every 5 s): nothing typed or written here may
    /// sit unsent while a connection to its Mac is up.
    func heal(now: Date = Date()) {
        if inflight != nil, let at = inflightAt, now.timeIntervalSince(at) > Self.answerTimeout {
            Log.warn("notesync", "note \(id.prefix(8)): no answer to edit \(inflight?.seq ?? 0) for \(Int(Self.answerTimeout)) s, sending again")
            inflight = nil
            inflightAt = nil
            dirty = pane.text != hostText
        }
        guard dirty || colorDirty || !pendingConfirms.isEmpty, inflight == nil, let sync else { return }
        // A channel that is gone, closed, or silent while another to the same
        // Mac talks: the edits go over the live one.
        let current = channel
        let live = sync.liveChannel(for: peerID)
        let quiet = { (c: NoteSync.Channel) -> Bool in
            guard let live, live !== c, let theirs = live.lastReceived else { return false }
            return now.timeIntervalSince(c.lastReceived ?? .distantPast) > 60 && now.timeIntervalSince(theirs) < 60
        }
        if current == nil || !sync.isLive(current!) || quiet(current!) {
            guard let live else { return }
            Log.warn("notesync", "note \(id.prefix(8)): its connection \(current == nil ? "was gone" : sync.isLive(current!) ? "went quiet" : "was closed"), edits go over \(live.name) now")
            attach(to: live)
        }
        // Typed edits wait for their pause; anything else unsent goes now.
        if sendTimer == nil {
            if dirty || colorDirty {
                Log.info("notesync", "note \(id.prefix(8)): unsent edit found by the watchdog, sending")
                sendNow()
            } else if let ch = channel, ch.isOpen {
                for c in pendingConfirms { ch.op("confirm", ["id": id, "key": c.key, "body": c.body]) }
                pendingConfirms = []
                sync.mirrorChanged(self)
            }
        }
    }

    /// The copy's link state, for agents (`note-get` of a copy, 22.11).
    var diagnostics: [String: Any] {
        let f = ISO8601DateFormatter.shared
        var d: [String: Any] = ["online": isOnline, "dirty": dirty, "agentEdit": agentEdit,
                                "pendingConfirms": pendingConfirms.count, "sendScheduled": sendTimer != nil]
        if let ch = channel {
            d["channel"] = ch.name
            d["channelLive"] = sync?.isLive(ch) ?? false
            if let t = ch.lastReceived { d["channelLastReceived"] = f.string(from: t) }
        }
        d["channels"] = sync?.channels.filter { $0.peerID == peerID }.count ?? 0
        if let i = inflight { d["inflight"] = i.seq }
        if let t = inflightAt { d["inflightSince"] = f.string(from: t) }
        if let t = lastSentAt { d["lastSent"] = f.string(from: t) }
        if let t = lastAnswerAt { d["lastAnswer"] = f.string(from: t) }
        if let t = lastStateAt { d["lastState"] = f.string(from: t) }
        return d
    }

    func isConfirmed(key: String, answer: String) -> Bool {
        !answer.isEmpty && (confirmed[key]?.contains(answer) ?? false)
    }

    func taskTimes(_ key: String) -> (Date, Date)? { times[key] }

    /// Return in the mirror: the owner confirms. Away, the answer waits.
    func confirm(key: String, body: String) -> Bool {
        flush()
        if let ch = channel, ch.isOpen, inflight == nil, !dirty {
            ch.op("confirm", ["id": id, "key": key, "body": body])
        } else {
            pendingConfirms.removeAll { $0.key == key }
            pendingConfirms.append((key, body))
            sync?.mirrorChanged(self)
            if !isOnline {
                let name = sync?.peers[peerID]?.name ?? "The other Mac"
                Toast.shared.show(L("%@ is away: the answer is kept and confirms there when it is back", "\(name)"), kind: .info, duration: 4)
                return true
            }
        }
        // No answer in time: the mark says so (Return tries again).
        DispatchQueue.main.asyncAfter(deadline: .now() + 15) { [weak self] in
            guard let self, self.isOnline, !self.isConfirmed(key: key, answer: body) else { return }
            self.pane.markFieldFailed(key: key, body: body)
        }
        return true
    }
}
