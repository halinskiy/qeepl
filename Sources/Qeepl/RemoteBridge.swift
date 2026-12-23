import AppKit
import Network

/// Host side of Remote canvases. When "Allow Remote Connections" is on, this
/// Mac advertises its Qeepl over Bonjour (`_qeepl._tcp`) on the local
/// network. An approved client (Qeepl on another Mac) attaches and gets a
/// live mirror of every terminal window: snapshot first (frames + recent
/// output), then streamed output and window events; its keystrokes come back
/// as `input` and land in the real pty here.
///
/// Security: off by default; the first connection from a new client pops an
/// explicit Allow/Deny alert on this Mac, an allowed client gets a token that
/// is remembered in remote-clients.json (so reconnects are silent).
final class RemoteBridge {
    /// A window the other Mac looked at, as this Mac names it.
    static func seenHere(_ id: String) -> String {
        id.hasPrefix("mirror-") ? String(id.dropFirst("mirror-".count)) : "mirror-" + id
    }

    /// Seen there is seen here (0.4.371): the red frame and the Done chip go
    /// on both Macs, so nobody clicks every window twice.
    static func seenThere(_ id: String, on controller: CanvasViewController) {
        let here = seenHere(id)
        controller.canvasWindows.first(where: { $0.id == here })?.seenOnOtherMac()
    }

    static let shared = RemoteBridge()
    /// The provider of the last picture set by the other Mac, kept while it is on the pasteboard.
    static var lazyTIFF: LazyTIFF?
    weak var controller: CanvasViewController?

    static let serviceType = "_qeepl._tcp"

    /// Advertised to clients in the hello reply: lets them explain a host
    /// that is too old for a command.
    static var appVersion: String {
        (Bundle.main.infoDictionary?["CFBundleShortVersionString"] as? String) ?? "0"
    }

    /// The name this host goes by, both in Bonjour and in the hello reply
    /// (they must match: clients reconnect by looking the name up in
    /// discovery). Test copies override it: a client filters its own
    /// hostname out of discovery, so two instances on one Mac would never
    /// see each other otherwise.
    static var advertisedName: String {
        ProcessInfo.processInfo.environment["QEEPL_SERVICE_NAME"]
            ?? Host.current().localizedName ?? "Qeepl"
    }

    static let port: NWEndpoint.Port = 47823

    /// Sent in the hello reply: where a client can reach this Mac when it is
    /// not on the same network (Tailscale addresses, 100.64.0.0/10).
    private var directRoutes: [String] {
        guard let port = listener?.port?.rawValue else { return [] }
        return Self.tailnetAddresses().map { "\($0):\(port)" }
    }

    static func tailnetAddresses() -> [String] {
        var head: UnsafeMutablePointer<ifaddrs>?
        guard getifaddrs(&head) == 0, let first = head else { return [] }
        defer { freeifaddrs(head) }
        var result: [String] = []
        for ifa in sequence(first: first, next: { $0.pointee.ifa_next }) {
            guard let sa = ifa.pointee.ifa_addr, sa.pointee.sa_family == UInt8(AF_INET) else { continue }
            let addr = sa.withMemoryRebound(to: sockaddr_in.self, capacity: 1) { UInt32(bigEndian: $0.pointee.sin_addr.s_addr) }
            guard addr >> 22 == (100 << 2 | 1) else { continue }  // 100.64.0.0/10
            result.append("\(addr >> 24).\(addr >> 16 & 255).\(addr >> 8 & 255).\(addr & 255)")
        }
        return result
    }

    private var listener: NWListener?
    private var connections: [JSONLineConnection] = []
    private var subscribers: [JSONLineConnection] = []
    private var knownClients: [String: String] = [:]  // clientId -> token
    /// Client ids whose Allow/Deny sheet is on screen right now.
    private var pendingApprovals: Set<String> = []
    private let fileTransferQueue = DispatchQueue(label: "qeepl.remote-files", qos: .utility)
    private var fileTransfers: [ObjectIdentifier: RemoteFileTransferHostSession] = [:]
    /// Notes travel both ways on a client's connection (0.4.125).
    private var noteChannels: [ObjectIdentifier: NoteSync.Channel] = [:]
    private var cleanedAbandonedTransfers = false

    private var transfersURL: URL {
        SessionStore.directory.appendingPathComponent("Transfers", isDirectory: true)
    }

    private var clientsURL: URL {
        SessionStore.directory.appendingPathComponent("remote-clients.json")
    }

    /// Other Macs are Qeepl Pro (05.12): the choice stays when Pro ends.
    var enabled: Bool {
        get { storedEnabled && Licensing.pro }
        set {
            if Self.isTestCopy { testCopyAllowed = newValue } else { UserDefaults.standard.set(newValue, forKey: "RemoteAllowed") }
            enabled ? start() : stop()
        }
    }
    var storedEnabled: Bool { Self.isTestCopy ? testCopyAllowed : UserDefaults.standard.bool(forKey: "RemoteAllowed") }

    /// Pro began or ended.
    func accessChanged() { enabled ? start() : stop() }

    /// A test copy (its own support folder) shares this Mac's settings, so it
    /// came up with Allow Other Macs on and stood in the person's list of
    /// Macs as a second one, "MacBook Air (2)" (03.12). It is offered to other
    /// Macs only when told so (`remote-allow`, for tests of two Macs), and
    /// that answer stays in the copy.
    static let isTestCopy = ProcessInfo.processInfo.environment["QEEPL_SUPPORT_DIR"] != nil
    private var testCopyAllowed = false

    var hasSubscribers: Bool { !subscribers.isEmpty }

    /// Macs that mirror this canvas right now, by their stable peer id: the
    /// overlap rule asks whether the other Mac sees a window here (0.4.140).
    var subscriberPeers: Set<String> { Set(subscribers.compactMap(\.peerID)) }

    /// This Mac's stable id, sent in the hello reply.
    private var selfPeerID: String { (controller?.noteSync ?? NoteSync.shared).selfID }

    func startIfEnabled() {
        if enabled { start() }
    }

    private func start(fixedPort: Bool = true) {
        guard listener == nil else { return }
        loadClients()
        if !cleanedAbandonedTransfers {
            cleanedAbandonedTransfers = true
            let root = transfersURL
            fileTransferQueue.async { RemoteFileTransfer.removeAbandonedTransfers(in: root) }
        }
        do {
            // A fixed port lets a client dial this Mac directly over Tailscale
            // when Bonjour cannot reach it (0.4.59); taken, fall back to any.
            let l = fixedPort
                ? try NWListener(using: JSONLineConnection.tcpParameters(), on: Self.port)
                : try NWListener(using: JSONLineConnection.tcpParameters())
            l.stateUpdateHandler = { [weak self, weak l] state in
                guard fixedPort, case .failed(let error) = state, let self, let l, self.listener === l else { return }
                Log.warn("remote", "port \(Self.port) unavailable (\(error)); using any port")
                l.cancel()
                self.listener = nil
                self.start(fixedPort: false)
            }
            let name = Self.advertisedName
            l.service = NWListener.Service(name: name, type: Self.serviceType)
            l.newConnectionHandler = { [weak self] conn in
                // Listener runs on the main queue; so do we.
                self?.accept(conn)
            }
            l.start(queue: .main)
            listener = l
            Log.info("remote", "host listener started as \"\(name)\"")
        } catch {
            Log.error("remote", "listener failed to start: \(error)")
        }
    }

    func stop() {
        guard listener != nil else { return }
        listener?.cancel()
        listener = nil
        for transfer in fileTransfers.values { transfer.cancel() }
        fileTransfers = [:]
        for c in connections { c.cancel() }
        connections = []
        subscribers = []
        for ch in noteChannels.values { NoteSync.shared.close(ch) }
        noteChannels = [:]
        typingHold.discard()
        outputBatcher.discardAll()
        frameBatcher.discardAll()
        Log.info("remote", "host listener stopped")
    }

    private func accept(_ nwConn: NWConnection) {
        let conn = JSONLineConnection(nwConn)
        conn.onMessage = { [weak self, weak conn] obj in
            guard let self, let conn else { return }
            self.handle(obj, from: conn)
        }
        conn.onClosed = { [weak self, weak conn] in
            guard let self, let conn else { return }
            self.fileTransfers.removeValue(forKey: ObjectIdentifier(conn))?.cancel()
            if let ch = self.noteChannels.removeValue(forKey: ObjectIdentifier(conn)) { NoteSync.shared.close(ch) }
            // Its docks to terminals here go with it (0.4.130).
            if let c = self.controller {
                let gone = c.crossPartners.filter { $0.value.connection == ObjectIdentifier(conn) }.map(\.key)
                let notes = c.crossNotes.filter { $0.value.values.contains(ObjectIdentifier(conn)) }.map(\.key)
                notes.forEach { t in
                    c.crossNotes[t] = c.crossNotes[t]?.filter { $0.value != ObjectIdentifier(conn) }
                    if c.crossNotes[t]?.isEmpty == true { c.crossNotes[t] = nil }
                }
                if !gone.isEmpty || !notes.isEmpty { gone.forEach { c.crossPartners[$0] = nil }; c.crossPartnersChanged() }
            }
            self.connections.removeAll { $0 === conn }
            let wasSubscriber = self.subscribers.contains { $0 === conn }
            self.subscribers.removeAll { $0 === conn }
            if wasSubscriber {
                Log.info("remote", "client \(conn.displayName) detached")
                self.controller?.scheduleMirrorOverlapCheck()
            }
        }
        connections.append(conn)
        conn.start()
    }

    // MARK: - Protocol

    private func handle(_ obj: [String: Any], from conn: JSONLineConnection) {
        if let hello = obj["hello"] as? [String: Any] {
            handleHello(hello, from: conn)
            return
        }
        guard conn.authorized else {
            conn.send(["ok": false, "error": "unauthorized"])
            return
        }
        if let note = obj["note"] as? [String: Any] {
            if let ch = noteChannels[ObjectIdentifier(conn)] { NoteSync.shared.receive(note, from: ch) }
            return
        }
        switch obj["cmd"] as? String {
        case "file-begin", "file-chunk", "file-end", "file-commit", "file-cancel":
            handleFileTransfer(obj, from: conn)
        case "file-read":
            // A path a window here wrote, clicked on the other Mac (17.12).
            let rid = obj["rid"] as? String ?? ""
            RemoteFiles.shared.serve(obj, controller: controller) { [weak self, weak conn] fields in
                guard let self, let conn, self.connections.contains(where: { $0 === conn }) else { return }
                conn.send(fields.merging(["event": "file-part", "rid": rid]) { a, _ in a })
            }
        case "file-read-stop":
            // The person cancelled that copy on the other Mac (18.12).
            RemoteFiles.shared.stopServing(obj)
        case "dock-mode":
            // The client's docking mode, ours back: the later one wins (0.4.484).
            controller?.receiveDockMode(obj)
            conn.send(["event": "dock-mode"].merging(DockMode.wire) { a, _ in a })
        case "account-names":
            // The client's names of the Claude subscriptions, ours back (17.12).
            AccountNames.shared.receive(obj["names"], from: conn.peerID ?? "client")
            conn.send(["event": "account-names", "names": AccountNames.shared.wire])
        case "account-limits":
            // What the client knows of the subscriptions' limits, ours back (19.12).
            AccountLimits.shared.receive(obj["limits"])
            conn.send(["event": "account-limits", "limits": AccountLimits.shared.wire()])
        case "remote-attach":
            attachSubscriber(conn)
        case "input":
            guard let id = obj["id"] as? String,
                  let b64 = obj["data"] as? String,
                  let data = Data(base64Encoded: b64) else { return }
            if let w = controller?.canvasWindows.first(where: { $0.id == id }),
               let pane = w.contentPane as? TerminalPane {
                pane.sendRaw(data)
            } else {
                // The window is gone here (profile switch, restart): tell the
                // sender so its stale mirror cleans itself up.
                conn.send(["event": "close", "id": id])
            }

        case "font-size":
            guard let id = obj["id"] as? String else { return }
            guard let w = controller?.canvasWindows.first(where: { $0.id == id }),
                  w.contentPane is TerminalPane else {
                conn.send(["event": "close", "id": id])
                return
            }
            guard let change = TerminalFontChange(request: obj) else {
                conn.send(["ok": false, "error": "invalid terminal font size"])
                return
            }
            change.applyLocally()

        case "ping":
            // Round trip for the client's connection quality (0.4.126).
            conn.send(["event": "pong", "t": obj["t"] ?? 0])

        case "link", "unlink":
            // Docking from another Mac (0.4.126): the
            // same rules as the knob here, two Claude terminals (or one and
            // a note) side by side.
            guard let controller, let a = obj["a"] as? String, let b = obj["b"] as? String else { return }
            if obj["cmd"] as? String == "unlink" {
                controller.unlink(TerminalLink(a: a, b: b), toast: false)
                Log.info("remote", "client \(conn.displayName) undocked \(a.prefix(8)) x \(b.prefix(8))")
                return
            }
            // The pair lands here where the other Mac shows it: side by side.
            for (id, key) in [(a, "fa"), (b, "fb")] {
                guard let f = obj[key] as? [Double], f.count == 4,
                      let w = controller.canvasWindows.first(where: { $0.id == id }), !w.isMirror else { continue }
                frameEchoSuppressed = conn
                w.frame = CanvasWindowView.sanitizedFrame(NSRect(x: f[0], y: f[1], width: f[2], height: f[3]))
                frameEchoSuppressed = nil
            }
            guard controller.linkCandidateSeam(a, b) != nil else {
                conn.send(["ok": false, "error": "Dock needs two Claude terminals (or a terminal and a note) side by side"])
                Log.warn("remote", "client \(conn.displayName) could not dock \(a.prefix(8)) and \(b.prefix(8))")
                return
            }
            controller.link(a, b, toast: false)
            Log.info("remote", "client \(conn.displayName) docked \(a.prefix(8)) <-> \(b.prefix(8))")

        case "lock":
            // A mirror was locked on the other Mac: this window locks too (0.4.126).
            guard let controller, let id = obj["id"] as? String,
                  let w = controller.canvasWindows.first(where: { $0.id == id }), !w.isMirror else { return }
            let locked = obj["locked"] as? Bool ?? false
            controller.setLocked(w, locked)
            Log.info("remote", "client \(conn.displayName) \(locked ? "locked" : "unlocked") \(w.kind.rawValue) \(id.prefix(8))")

        case "cross-link":
            // A terminal of the client docked to one here, or undocked (0.4.130).
            guard let controller, let id = obj["id"] as? String, let peer = obj["peer"] as? String else { return }
            if obj["on"] as? Bool == true {
                guard let w = controller.canvasWindows.first(where: { $0.id == id }), w.kind == .terminal else {
                    conn.send(["ok": false, "error": "that terminal is gone on this Mac"])
                    return
                }
                let previous = controller.crossPartners[id]
                controller.crossPartners[id] = CrossPartner(
                    peer: peer, title: (obj["title"] as? String) ?? "terminal", mac: conn.displayName,
                    connection: ObjectIdentifier(conn), state: previous?.state ?? "idle", turns: previous?.turns ?? 0,
                    hooked: (obj["claude"] as? Bool) ?? true, conversation: previous?.conversation ?? "",
                    say: { [weak conn] text, from in conn?.send(["event": "partner-say", "peer": peer, "text": text, "from": from]) })
                Log.info("remote", "\(conn.displayName) docked its terminal \(peer.prefix(8)) to \(id.prefix(8))")
            } else if controller.crossPartners[id]?.peer == peer {
                controller.crossPartners[id] = nil
                Log.info("remote", "\(conn.displayName) undocked \(peer.prefix(8)) from \(id.prefix(8))")
            }
            controller.crossPartnersChanged()

        case "cross-note":
            // A note of the client docked to a terminal here (0.4.132): the
            // Claude here follows it through this Mac's mirror of it.
            guard let controller, let id = obj["id"] as? String, let note = obj["note"] as? String else { return }
            if obj["on"] as? Bool == true {
                guard controller.canvasWindows.contains(where: { $0.id == id && $0.kind == .terminal }) else {
                    conn.send(["ok": false, "error": "that terminal is gone on this Mac"])
                    return
                }
                controller.crossNotes[id, default: [:]][note] = ObjectIdentifier(conn)
                controller.noteSync.ensureMirror(noteID: note)
                Log.info("remote", "\(conn.displayName) docked its note \(note.prefix(8)) to \(id.prefix(8))")
            } else if controller.crossNotes[id]?[note] != nil {
                controller.crossNotes[id]?[note] = nil
                if controller.crossNotes[id]?.isEmpty == true { controller.crossNotes[id] = nil }
                Log.info("remote", "\(conn.displayName) undocked its note \(note.prefix(8)) from \(id.prefix(8))")
            }
            controller.crossPartnersChanged()

        case "cross-state":
            guard let id = obj["id"] as? String, var cross = controller?.crossPartners[id],
                  cross.peer == obj["peer"] as? String else { return }
            cross.state = (obj["state"] as? String) ?? cross.state
            cross.turns = (obj["turns"] as? Int) ?? cross.turns
            cross.hooked = (obj["hooked"] as? Bool) ?? cross.hooked
            cross.conversation = String(((obj["conversation"] as? String) ?? cross.conversation).suffix(20000))
            if let t = obj["title"] as? String { cross.title = t }
            controller?.crossPartners[id] = cross

        case "remote-run":
            // An agent of the other Mac runs heavy work here (0.4.164).
            guard conn.platform == nil else { conn.send(["ok": false, "error": "unknown remote command"]); return }
            RemoteRunHost.shared.start(obj, from: conn)

        case "run-status":
            guard conn.platform == nil else { return }
            RemoteRunHost.shared.status(obj, from: conn)

        case "remote-term":
            // The client asks for a fresh terminal on this Mac; the mirror
            // reaches it through the regular `open` broadcast.
            guard let controller else { return }
            var frame: NSRect?
            if let x = obj["x"] as? Double, let y = obj["y"] as? Double {
                let size = PaneKind.terminal.defaultSize
                frame = NSRect(x: (x - size.width / 2).rounded(), y: (y - size.height / 2).rounded(),
                               width: size.width, height: size.height)
            }
            let w = controller.addTerminal(frame: frame, focus: false)
            // Show the person at this Mac what just appeared: the window may
            // be far outside the current viewport.
            controller.flyToWindow(w)
            Log.info("remote", "client \(conn.displayName) opened terminal \(w.id.prefix(8))")

        case "reopen":
            // The client's ⌘Z for a window of this Mac it closed.
            guard let id = obj["id"] as? String else { return }
            let back = controller?.reopenClosed(id: id) ?? false
            Log.info("remote", "client \(conn.displayName) asked to reopen \(id.prefix(8)): \(back ? "reopened" : "not in history")")

        case "redraw":
            // The client changed its color theme: the program here draws again, and its new output reaches the
            // mirror in the client's colors. A host before 0.4.381 skips the command.
            guard let id = obj["id"] as? String,
                  let pane = controller?.canvasWindows.first(where: { $0.id == id && !$0.isMirror })?.contentPane as? TerminalPane
            else { return }
            pane.redrawProgram()

        case "close":
            // The client closed a mirror: close the real terminal here. The
            // regular close broadcast reaches every subscriber, the sender
            // included: that is what removes its mirror (confirmed close).
            guard let id = obj["id"] as? String else { return }
            if let t = controller?.textItems.first(where: { $0.id == id && !$0.isMirror }) {
                Log.info("remote", "client \(conn.displayName) removed text \(id.prefix(8))")
                t.onFinished?(t)
                return
            }
            guard let w = controller?.canvasWindows.first(where: { $0.id == id }),
                  !w.isMirror, Self.mirroredKinds.contains(w.kind) else {
                conn.send(["event": "close", "id": id])
                return
            }
            Log.info("remote", "client \(conn.displayName) closed \(w.kind.rawValue) \(id.prefix(8))")
            controller?.closeWindow(w)

        case "text-set":
            // Canvas text edited or moved on the other Mac (0.4.140).
            guard let controller, let id = obj["id"] as? String,
                  let t = controller.textItems.first(where: { $0.id == id && !$0.isMirror }) else { return }
            if let text = obj["text"] as? String, text != t.text { t.setText(text) }
            if let x = obj["x"] as? Double, let y = obj["y"] as? Double { t.setFrameOrigin(NSPoint(x: x, y: y)) }
            controller.scheduleSessionSave()
            textChanged(t, skip: conn)

        case "reply-quote":
            // Reply on the mirror there (0.4.419): the words go with the next
            // prompt of this Claude, through its hook here.
            guard let id = obj["id"] as? String, let words = obj["text"] as? String,
                  let pane = controller?.canvasWindows.first(where: { $0.id == id })?.contentPane as? TerminalPane else { return }
            pane.quoteArrived(words)

        case "image":
            // A picture of a Claude conversation here, for the simple view of
            // its mirror there (0.4.265): asked by key, sent once.
            guard let key = obj["key"] as? String, let data = SimpleImages.shared.data(key),
                  data.count <= RemoteClient.maxClipboardBytes else { return }
            conn.send(["event": "image", "key": key, "data": data.base64EncodedString()])

        case "seen":
            // The person looked at a window on the client Mac (0.4.187): the
            // bot here may say "finished" about it again. Its own terminal is a
            // mirror here; a mirror there is a window of this Mac.
            guard let id = obj["id"] as? String, !id.isEmpty else { return }
            let here = Self.seenHere(id)
            Task { @MainActor in TelegramBot.shared.seen(here) }
            if let controller { Self.seenThere(id, on: controller) }

        case "clipboard":
            // The client is about to paste into a mirror: make this Mac's
            // pasteboard match the client's first, so the paste keystroke that
            // follows (Claude Code reads images from the pasteboard of the
            // machine it runs on) finds the same content here.
            guard let kind = obj["kind"] as? String,
                  let b64 = obj["data"] as? String,
                  let data = Data(base64Encoded: b64) else { return }
            let pb = NSPasteboard.general
            if kind == "png" {
                let item = NSPasteboardItem()
                item.setData(data, forType: .png)
                // Some consumers only look for TIFF (the type a local
                // screenshot would also carry): promised, made only when one
                // asks (22.12: made at once it took the main thread a long
                // moment for a big picture, the terminals stood still).
                let tiff = LazyTIFF(png: data)
                Self.lazyTIFF = tiff
                item.setDataProvider(tiff, forTypes: [.tiff])
                pb.clearContents()
                pb.writeObjects([item])
            } else if kind == "text", let s = String(data: data, encoding: .utf8) {
                pb.clearContents()
                pb.setString(s, forType: .string)
            } else {
                return
            }
            Log.info("remote", "pasteboard set by \(conn.displayName): \(kind), \(data.count) bytes")

        case "frame":
            // The client moved a mirror; the host window follows. The echo
            // broadcast is suppressed for the sender, or the round trip would
            // drag the mirror back mid-move.
            guard let id = obj["id"] as? String,
                  let x = obj["x"] as? Double, let y = obj["y"] as? Double,
                  let wd = obj["w"] as? Double, let h = obj["h"] as? Double else { return }
            if let t = controller?.textItems.first(where: { $0.id == id && !$0.isMirror }) {
                t.setFrameOrigin(NSPoint(x: x, y: y))
                controller?.scheduleSessionSave()
                return
            }
            guard let w = controller?.canvasWindows.first(where: { $0.id == id }),
                  !w.isMirror, Self.mirroredKinds.contains(w.kind) else {
                conn.send(["event": "close", "id": id])
                return
            }
            w.remoteMovedAt = Date()
            w.noteRemoteDrag(obj)
            frameEchoSuppressed = conn
            w.frame = CanvasWindowView.sanitizedFrame(NSRect(x: x, y: y, width: wd, height: h))
            frameEchoSuppressed = nil
        default:
            conn.send(["ok": false, "error": "unknown remote command"])
        }
    }

    /// A transferred path is addressed directly to its terminal. It never
    /// changes the global pasteboard, keyboard focus, camera or active tab.
    private func handleFileTransfer(_ obj: [String: Any], from conn: JSONLineConnection) {
        let owner = ObjectIdentifier(conn)
        if fileTransfers[owner] == nil {
            guard obj["cmd"] as? String == "file-begin" else {
                if let id = obj["transfer"] as? String {
                    conn.send(["event": "file-transfer", "transfer": id, "ok": false,
                               "error": "File transfer is no longer active; drop the files again"])
                }
                return
            }
            fileTransfers[owner] = RemoteFileTransferHostSession(
                root: transfersURL, queue: fileTransferQueue,
                resolveTarget: { [weak self] id in self?.fileTransferTarget(id) },
                paste: { [weak self] id, text in
                    guard let pane = self?.fileTransferTarget(id) else { return false }
                    pane.send(text: text)
                    return true
                }, respond: { [weak self, weak conn] reply in
                    guard let self, let conn, self.connections.contains(where: { $0 === conn }) else { return }
                    if reply["ok"] as? Bool == false {
                        Log.error("remote", "file transfer from \(conn.displayName) failed: \(reply["error"] as? String ?? "unknown error")")
                    }
                    conn.send(reply)
                })
        }
        fileTransfers[owner]?.receive(obj)
    }

    private func fileTransferTarget(_ id: String) -> TerminalPane? {
        guard let window = controller?.canvasWindows.first(where: { $0.id == id }),
              window.kind == .terminal, !window.isLocked,
              let pane = window.contentPane as? TerminalPane, !pane.isFrozen else { return nil }
        return pane
    }

    private func handleHello(_ hello: [String: Any], from conn: JSONLineConnection) {
        let clientId = (hello["client"] as? String) ?? ""
        let name = (hello["name"] as? String) ?? "unknown Mac"
        let token = (hello["token"] as? String) ?? ""
        conn.clientId = clientId
        conn.displayName = name
        conn.peerID = hello["peer"] as? String
        // Qeepl for Windows says `app` in its hello; a Mac client does not.
        conn.platform = hello["app"] != nil ? ((hello["platform"] as? String) ?? "client") : nil

        guard !clientId.isEmpty else {
            conn.send(["hello": ["ok": false, "error": "client id required"]])
            conn.cancel()
            return
        }

        if !token.isEmpty, knownClients[clientId] == token {
            conn.authorized = true
            conn.send(["hello": ["ok": true, "token": token,
                                 "name": Self.advertisedName,
                                 "ver": Self.appVersion,
                                 "fileTransfer": RemoteFileTransfer.version,
                                 "notes": NoteSync.version,
                                 "peer": self.selfPeerID,
                                 "routes": self.directRoutes]])
            Log.info("remote", "client \(name) reconnected")
            openNotes(conn, hello: hello)
            catchUpIfBehind(clientVer: hello["ver"] as? String, name: name)
            return
        }

        // New client: a human on THIS Mac decides. One pending alert per
        // clientId: an unattended Mac with a retrying client used to stack a
        // new modal alert every ~20 s all weekend; repeat hellos now wait
        // silently (the client's own attempt timeout handles the rest). The
        // alert runs as a sheet, not runModal: a modal loop in a network
        // callback also froze every IPC request (ControlServer blocks on
        // main.sync) until someone clicked.
        guard !pendingApprovals.contains(clientId) else { return }
        pendingApprovals.insert(clientId)
        let alert = NSAlert()
        alert.messageText = L("Allow \"%@\" to control this canvas?", "\(name)")
        alert.informativeText = L("Qeepl on %@ wants to mirror your terminals and notes: see them and type into them. Allow only your own Mac.", name)
        alert.addButton(withTitle: L("Allow"))
        alert.addButton(withTitle: L("Deny"))
        NSApp.activate(ignoringOtherApps: true)
        let clientVer = hello["ver"] as? String
        let finish: (NSApplication.ModalResponse) -> Void = { [weak self, weak conn] response in
            guard let self else { return }
            self.pendingApprovals.remove(clientId)
            guard let conn else { return }
            if response == .alertFirstButtonReturn {
                let newToken = UUID().uuidString
                self.knownClients[clientId] = newToken
                self.saveClients()
                conn.authorized = true
                conn.send(["hello": ["ok": true, "token": newToken,
                                     "name": Self.advertisedName,
                                     "ver": Self.appVersion,
                                     "fileTransfer": RemoteFileTransfer.version,
                                     "notes": NoteSync.version,
                                     "peer": self.selfPeerID,
                                     "routes": self.directRoutes]])
                Log.info("remote", "client \(name) approved")
                self.openNotes(conn, hello: hello)
                Telemetry.shared.track("remote_client_approved")
                self.catchUpIfBehind(clientVer: clientVer, name: name)
            } else {
                conn.send(["hello": ["ok": false, "error": "denied"]])
                Log.info("remote", "client \(name) denied")
                // Give the reply a moment to flush before closing.
                DispatchQueue.main.asyncAfter(deadline: .now() + 0.3) { conn.cancel() }
            }
        }
        if let window = NSApp.mainWindow ?? controller?.view.window {
            alert.beginSheetModal(for: window, completionHandler: finish)
        } else {
            finish(alert.runModal())
        }
    }

    /// A client that speaks notes gets this Mac's notes and sends its own.
    private func openNotes(_ conn: JSONLineConnection, hello: [String: Any]) {
        guard hello["notes"] as? Int == NoteSync.version,
              noteChannels[ObjectIdentifier(conn)] == nil else { return }
        let ch = NoteSync.Channel(name: conn.displayName) { [weak conn] obj in conn?.send(obj) }
        noteChannels[ObjectIdentifier(conn)] = ch
        NoteSync.shared.open(ch)
    }

    /// Two linked Macs should run the same Qeepl. When the connecting
    /// client is ahead, this host checks for the update immediately instead
    /// of waiting for the hourly cycle; on an unattended Mac the idle
    /// auto-install then finishes the job without anyone clicking.
    private func catchUpIfBehind(clientVer: String?, name: String) {
        guard let clientVer, !clientVer.isEmpty,
              UpdateController.version(clientVer, isNewerThan: Self.appVersion) else { return }
        Log.info("remote", "\(name) runs \(clientVer), this Mac \(Self.appVersion): updating")
        Telemetry.shared.track("remote_version_catchup")
        if UpdateController.shared.checkNow() {
            Toast.shared.show(L("Updating to Qeepl %2$@", "\(name)", "\(clientVer)"), kind: .info, duration: 6)
        }
    }

    private func attachSubscriber(_ conn: JSONLineConnection) {
        // Existing subscribers get their pending bytes first; the newcomer's
        // snapshot (the rings) already contains them.
        typingHold.releaseAll()
        outputBatcher.flushAll()
        if !subscribers.contains(where: { $0 === conn }) {
            subscribers.append(conn)
        }
        conn.onDrained = { [weak self, weak conn] in
            guard let self, let conn, conn.outputStalled else { return }
            conn.outputStalled = false
            Log.warn("remote", "client \(conn.displayName) caught up; resyncing with a snapshot")
            conn.send(self.snapshotEvent(for: conn))
            conn.stallAllowance = conn.queuedBytes
        }
        conn.send(snapshotEvent(for: conn))
        conn.stallAllowance = conn.queuedBytes
        conn.send(linksEvent())
        if conn.platform == nil, let controller {
            conn.send(Self.loadEvent(MacLoad.measure(agentsWorking: controller.agentsWorkingHere)))
        }
        controller?.scheduleMirrorOverlapCheck()
        Log.info("remote", "client \(conn.displayName) attached (\(terminalCount()) terminals)")
        Telemetry.shared.track("remote_attach")
    }

    private func terminalCount() -> Int {
        controller?.canvasWindows.filter { $0.kind == .terminal }.count ?? 0
    }

    /// Terminals in `windows` (every client), canvas text in `items`
    /// (0.4.140; browsers and VS Code went in 0.4.198).
    private func snapshotEvent(for conn: JSONLineConnection) -> [String: Any] {
        ["event": "snapshot", "windows": terminalSnapshots(), "items": itemSnapshots()]
    }

    private func broadcastItem(_ info: [String: Any], skip: JSONLineConnection? = nil) {
        guard let line = JSONLineConnection.line(["event": "item", "item": info]) else { return }
        for s in subscribers where s !== skip { s.sendLine(line) }
    }

    /// Window kinds whose mirrors live on the other Mac.
    static let mirroredKinds: Set<PaneKind> = [.terminal]

    private func itemSnapshots() -> [[String: Any]] {
        guard let controller else { return [] }
        return controller.textItems.compactMap(Self.textInfo)
    }

    static func textInfo(_ t: CanvasTextItem) -> [String: Any]? {
        guard !t.isMirror, !t.text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return nil }
        return ["id": t.id, "kind": "text", "text": t.text,
                "x": t.frame.minX, "y": t.frame.minY, "w": t.frame.width, "h": t.frame.height]
    }

    func terminalSnapshots() -> [[String: Any]] {
        guard let controller else { return [] }
        return controller.canvasWindows.compactMap { w in
            guard w.kind == .terminal, let pane = w.contentPane as? TerminalPane else { return nil }
            return pane.remoteGeometry.merging([
                "id": w.id,
                "title": w.title,
                "jobs": w.jobsText ?? "",
                // Every command behind the chip (0.4.193; older Macs ignore it).
                "jobsList": w.jobs.map(\.dict),
                // Claude hooks speak for this terminal: the mirror must not
                // guess "Done" from a redraw after a reconnect (0.4.89).
                "hooked": w.hookDriven,
                // What its agent is doing now (0.4.384): a mirror made after a restart missed the event, and a Claude
                // that was thinking showed as idle there until its next hook. Never the guess by output (19.12).
                "agent": w.toldAgentState.rawValue,
                // Claude runs here even when its hooks are quiet (0.4.131),
                // or sleeps here and comes back with its terminal (0.4.176).
                "claude": pane.isClaudeTerminal,
                // Codex runs here: a note of the other Mac may dock to it (0.4.284).
                "codex": pane.isCodexTerminal,
                "status": w.claudeStatus?.dict ?? [:],
                "talk": SimpleTranscript.encode(pane.recentTalk() ?? []),
                // The mirror paints the host's look: programs here chose
                // their colors for it (0.4.94; older clients stay dark).
                "light": pane.isLight,
                "locked": w.isLocked,
                "loading": w.loading?.dict ?? [:],
                "x": w.frame.minX, "y": w.frame.minY,
                "w": w.frame.width, "h": w.frame.height,
                "buffer": pane.outputRing.base64EncodedString(),
            ]) { _, new in new }
        }
    }

    /// Serialized once for every subscriber (a multi-megabyte snapshot used
    /// to be re-encoded per client).
    private func broadcast(_ obj: [String: Any]) {
        guard !subscribers.isEmpty, let line = JSONLineConnection.line(obj) else { return }
        for s in subscribers { s.sendLine(line) }
    }

    /// Above this many unsent bytes a subscriber stops getting output and is
    /// resynced with a snapshot once its queue drains.
    private static let stallBytes = 8 * 1_048_576

    /// Terminal output, batched per window: at most one line per terminal per
    /// display frame, the first one after a quiet spell immediately (echo of
    /// a mirror keystroke), a full 64 KB batch right away. The wire format is
    /// unchanged (`output` events), so older clients just see fewer, larger
    /// lines. Before: one JSON line and one TCP segment per pty chunk.
    private lazy var outputBatcher = Coalescer<String, Data>(
        interval: 1.0 / 60.0, leadingEdge: true,
        merge: { $0.append($1) },
        flushWhen: { $0.count >= 65_536 },
        emit: { [unowned self] id, data in self.emitOutput(id: id, data) })

    /// Frame events, coalesced to ~30 Hz per window: a drag fires the didSet
    /// at display rate, and a flood of tiny lines makes mirrors lag.
    private lazy var frameBatcher = Coalescer<String, (rect: NSRect, skip: JSONLineConnection?)>(
        interval: 1.0 / 30.0,
        emit: { [unowned self] id, p in
            var event: [String: Any] = ["event": "frame", "id": id,
                                        "x": p.rect.minX, "y": p.rect.minY,
                                        "w": p.rect.width, "h": p.rect.height]
            // Still in the hand: the other Mac waits for the drop (0.4.160).
            if self.controller?.isPersonDragging == true { event["drag"] = true; self.draggedFrameIDs.insert(id) }
            guard let line = JSONLineConnection.line(event) else { return }
            for s in self.subscribers where s !== p.skip { s.sendLine(line) }
        })

    /// Windows whose frames went out marked `drag` since the last drop.
    private var draggedFrameIDs: Set<String> = []

    func resendDraggedFrames() {
        let ids = draggedFrameIDs
        draggedFrameIDs = []
        for id in ids {
            guard let w = controller?.canvasWindows.first(where: { $0.id == id && !$0.isClosing }) else { continue }
            frameBatcher.submit(id, (w.frame, nil))
        }
    }

    private func emitOutput(id: String, _ data: Data) {
        guard !subscribers.isEmpty,
              let line = JSONLineConnection.outputLine(id: id, data) else { return }
        for s in subscribers {
            if s.outputStalled || s.queuedBytes > Self.stallBytes + s.stallAllowance {
                if !s.outputStalled {
                    Log.warn("remote", "client \(s.displayName) is \(s.queuedBytes / 1024) KB behind; pausing its output")
                }
                s.outputStalled = true
                continue
            }
            s.sendLine(line)
        }
    }

    // MARK: - Hooks from the canvas (all main thread)

    func terminalOutput(id: String, _ data: Data, typedAt: Date? = nil, now: Date = Date()) {
        guard !subscribers.isEmpty else { return }
        // The person types here: the other Mac gets it once they pause (0.4.167).
        if typingHold.take(id, data, typedAt: typedAt, now: now) { return }
        outputBatcher.submit(id, data)
    }

    private lazy var typingHold = TypingHold { [unowned self] id, data in
        self.outputBatcher.submit(id, data)
        self.outputBatcher.flush(id)
    }

    func terminalGeometryChanged(_ w: CanvasWindowView) {
        guard w.kind == .terminal, !subscribers.isEmpty,
              let pane = w.contentPane as? TerminalPane else { return }
        if typingHold.isHolding(w.id) { typingHold.release(w.id) }
        outputBatcher.flush(w.id)
        broadcast(pane.remoteGeometry.merging(["event": "geometry", "id": w.id]) { _, new in new })
    }

    /// What a connected Mac would get as the window's history, for tests.
    var openedForTests: ((String, Data) -> Void)?

    func windowOpened(_ w: CanvasWindowView) {
        guard w.kind == .terminal, let pane = w.contentPane as? TerminalPane else { return }
        openedForTests?(w.id, pane.outputRing)
        guard !subscribers.isEmpty else { return }
        typingHold.discard(w.id)
        outputBatcher.discard(w.id)  // the ring sent below already holds it
        broadcast(["event": "open",
                   "window": pane.remoteGeometry.merging(["id": w.id, "title": w.title, "light": pane.isLight, "locked": w.isLocked,
                              "claude": pane.isClaudeTerminal, "codex": pane.isCodexTerminal,
                              "status": w.claudeStatus?.dict ?? [:],
                              "talk": SimpleTranscript.encode(pane.recentTalk() ?? []),
                              "x": w.frame.minX, "y": w.frame.minY,
                              "w": w.frame.width, "h": w.frame.height,
                              "buffer": pane.outputRing.base64EncodedString()]) { _, new in new }])
    }

    func windowClosed(_ w: CanvasWindowView) {
        RemoteRunHost.shared.windowClosed(w.id)
        guard !w.isMirror, Self.mirroredKinds.contains(w.kind) else { return }
        typingHold.discard(w.id)
        outputBatcher.discard(w.id)
        frameBatcher.discard(w.id)
        broadcast(["event": "close", "id": w.id])
    }

    /// While a client's `frame` command is being applied, the frame event is
    /// not echoed back to that client (main thread, so a plain flag works).
    private var frameEchoSuppressed: JSONLineConnection?

    func windowFrameChanged(_ w: CanvasWindowView) {
        guard !w.isMirror, Self.mirroredKinds.contains(w.kind), !subscribers.isEmpty else { return }
        frameBatcher.submit(w.id, (w.frame, frameEchoSuppressed))
    }

    /// The canvas was rebuilt wholesale (profile switch): old windows are gone
    /// without individual close events, so give every subscriber a fresh
    /// snapshot; their stale mirrors are replaced in one go.
    func canvasRebuilt() {
        guard !subscribers.isEmpty else { return }
        typingHold.discard()
        outputBatcher.discardAll()
        frameBatcher.discardAll()
        for s in subscribers {
            s.send(snapshotEvent(for: s))
            s.stallAllowance = s.queuedBytes
        }
        Log.info("remote", "canvas rebuilt, re-sent snapshot to \(subscribers.count) client(s)")
    }

    /// Mirrors show the host terminal's Claude Code state too (0.4.9; older
    /// clients ignore unknown events).
    func agentStateChanged(_ w: CanvasWindowView, state: AgentState, message: String?) {
        var event: [String: Any] = ["event": "agent", "id": w.id, "state": state.rawValue]
        if let message { event["message"] = message }
        broadcast(event)
    }

    /// The "X running" chip of a host terminal (0.4.56; older clients ignore it).
    func jobsChanged(_ w: CanvasWindowView) {
        guard !subscribers.isEmpty else { return }
        var event: [String: Any] = ["event": "jobs", "id": w.id, "text": w.jobsText ?? "", "list": w.jobs.map(\.dict)]
        if (w.contentPane as? TerminalPane)?.isClaudeTerminal == true { event["claude"] = true }
        if (w.contentPane as? TerminalPane)?.isCodexTerminal == true { event["codex"] = true }
        broadcast(event)
    }

    /// A terminal here is waking up, or is up: its mirrors cover themselves too (0.4.477; older Macs ignore it).
    func loadingChanged(_ w: CanvasWindowView) {
        guard !subscribers.isEmpty else { return }
        broadcast(["event": "loading", "id": w.id].merging(w.loading.map { ["loading": $0.dict] } ?? [:]) { _, new in new })
    }

    /// Claude came up in a terminal here (a sleeping one woke and resumed it,
    /// or someone started it in a shell): the mirrors learn it, or the other
    /// Mac would not dock a note to it until its hooks spoke (0.4.176,
    /// 24.11: SPV slept through that Mac's restart).
    func claudeAppeared(_ w: CanvasWindowView) {
        guard !subscribers.isEmpty, w.kind == .terminal else { return }
        broadcast(["event": "jobs", "id": w.id, "text": w.jobsText ?? "", "list": w.jobs.map(\.dict), "claude": true])
    }

    /// A terminal here was locked or unlocked: its mirrors follow (0.4.126).
    func lockChanged(_ w: CanvasWindowView) {
        guard !w.isMirror, Self.mirroredKinds.contains(w.kind), !subscribers.isEmpty else { return }
        var event: [String: Any] = ["event": "lock", "id": w.id, "locked": w.isLocked]
        if (w.contentPane as? TerminalPane)?.isClaudeTerminal == true { event["claude"] = true }
        if (w.contentPane as? TerminalPane)?.isCodexTerminal == true { event["codex"] = true }
        broadcast(event)
    }

    /// Docked pairs (0.4.126): clients draw the knobs and can undock.
    private func linksEvent() -> [String: Any] {
        let pairs = (controller?.links ?? []).map { [$0.a, $0.b] }
        return ["event": "links", "pairs": pairs]
    }

    func linksChanged() {
        guard !subscribers.isEmpty else { return }
        broadcast(linksEvent())
    }

    /// Light Terminals switched on this host: mirrors follow (0.4.94; older
    /// clients ignore the event).
    func terminalAppearanceChanged() {
        broadcast(["event": "appearance", "light": TerminalAppearance.light])
    }

    /// What each window here takes in memory, every 15 s (`MemoryWatch`,
    /// 0.4.150): the other Mac shows it in the mirror's titlebar beside the
    /// host chip, as it shows its own windows'. A client app (Windows) gets
    /// terminals only: the Mac's browsers are not its business.
    /// How busy this Mac is, to the other Mac (0.4.164): its agents pick
    /// the lighter one for builds. Macs only, every 15 s with `memory`.
    func loadMeasured(_ load: MacLoad) {
        let macs = subscribers.filter { $0.platform == nil }
        guard !macs.isEmpty, let line = JSONLineConnection.line(Self.loadEvent(load)) else { return }
        for s in macs { s.sendLine(line) }
    }

    static func loadEvent(_ load: MacLoad) -> [String: Any] {
        var e = load.dict
        e["event"] = "load"
        return e
    }

    func memoryMeasured(_ bytes: [String: UInt64]) {
        guard !subscribers.isEmpty, let controller else { return }
        _ = controller
        guard let line = JSONLineConnection.line(Self.memoryEvent(bytes)) else { return }
        for s in subscribers { s.sendLine(line) }
    }

    static func memoryEvent(_ bytes: [String: UInt64]) -> [String: Any] {
        ["event": "memory", "windows": bytes.mapValues { Int(clamping: $0) }]
    }

    /// The last turns of a Claude terminal here, for the simple view of its
    /// mirror (0.4.245; older clients skip the event).
    func talkChanged(_ w: CanvasWindowView, _ talk: [ClaudeTranscript.Message]) {
        guard w.kind == .terminal, !w.isMirror else { return }
        broadcast(["event": "talk", "id": w.id, "talk": SimpleTranscript.encode(talk)])
    }

    /// Claude's model, context and limits under the mirror too (0.4.200;
    /// older clients skip the event).
    /// Our names of the Claude subscriptions changed: the clients hear them.
    func dockModeChanged() {
        guard !subscribers.isEmpty else { return }
        broadcast(["event": "dock-mode"].merging(DockMode.wire) { a, _ in a })
    }

    func accountNamesChanged() {
        broadcast(["event": "account-names", "names": AccountNames.shared.wire])
    }

    /// A subscription's limits are newer here: the clients hear them.
    func accountLimitsChanged() {
        broadcast(["event": "account-limits", "limits": AccountLimits.shared.wire()])
    }

    func claudeStatusChanged(_ w: CanvasWindowView) {
        guard w.kind == .terminal, !w.isMirror else { return }
        broadcast(["event": "claude-status", "id": w.id, "status": w.claudeStatus?.dict ?? [:]])
    }

    func windowTitleChanged(_ w: CanvasWindowView) {
        guard w.kind == .terminal else { return }
        broadcast(["event": "title", "id": w.id, "title": w.title])
    }

    // MARK: - Canvas text on the other Mac (0.4.140)

    /// Canvas text typed, moved, or emptied here (`skip`: the client that
    /// sent the change, its mirror already shows it).
    func textChanged(_ t: CanvasTextItem, skip: JSONLineConnection? = nil) {
        guard !t.isMirror, !subscribers.isEmpty else { return }
        guard let info = Self.textInfo(t), t.superview != nil else { textClosed(t); return }
        broadcastItem(info, skip: skip)
    }

    func textClosed(_ t: CanvasTextItem) {
        guard !t.isMirror else { return }
        broadcast(["event": "item-close", "id": t.id])
    }

    // MARK: - Known clients

    private func loadClients() {
        guard let data = try? Data(contentsOf: clientsURL),
              let dict = (try? JSONSerialization.jsonObject(with: data)) as? [String: String] else { return }
        knownClients = dict
    }

    private func saveClients() {
        guard let data = try? JSONSerialization.data(withJSONObject: knownClients,
                                                     options: [.prettyPrinted, .sortedKeys]) else { return }
        try? data.write(to: clientsURL, options: .atomic)
    }
}

/// The TIFF of a picture set on the pasteboard by the other Mac, made when
/// something asks for it.
final class LazyTIFF: NSObject, NSPasteboardItemDataProvider {
    let png: Data
    init(png: Data) { self.png = png }
    func pasteboard(_ pasteboard: NSPasteboard?, item: NSPasteboardItem, provideDataForType type: NSPasteboard.PasteboardType) {
        guard type == .tiff, let tiff = NSBitmapImageRep(data: png)?.tiffRepresentation else { return }
        item.setData(tiff, forType: .tiff)
    }
}
