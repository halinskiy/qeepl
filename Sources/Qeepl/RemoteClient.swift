import AppKit
import Network

/// Client side of Remote canvases. Discovers Qeepl hosts on the local
/// network over Bonjour, connects to one, and mirrors its terminal windows
/// onto this canvas: each mirror renders the host's output stream at the same
/// world coordinates and forwards keystrokes back. Everything executes on the
/// host Mac; closing a mirror here only stops showing it.
final class RemoteClient {
    static let shared = RemoteClient()
    private let snapshotTimeout: TimeInterval

    init(snapshotTimeout: TimeInterval = 30) {
        self.snapshotTimeout = snapshotTimeout
        // Light Terminals switched here: the other Mac's terminals follow it too, and their programs draw again.
        NotificationCenter.default.addObserver(forName: .qeeplTerminalAppearanceChanged, object: nil, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated {
                guard let self else { return }
                for w in self.mirrors.values { (w.contentPane as? RemoteTerminalPane)?.applyLook(light: TerminalAppearance.light) }
                self.requestRedrawOfMirrors()
            }
        }
        NotificationCenter.default.addObserver(forName: AccountNames.didChange, object: nil, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated {
                RemoteBridge.shared.accountNamesChanged()
                guard let self, self.connectedHost != nil else { return }
                self.conn?.send(["cmd": "account-names", "names": AccountNames.shared.wire])
            }
        }
        NotificationCenter.default.addObserver(forName: AccountLimits.didChange, object: nil, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated {
                RemoteBridge.shared.accountLimitsChanged()
                self?.sendAccountLimits()
            }
        }
    }
    weak var controller: CanvasViewController?

    private var browser: NWBrowser?
    private(set) var discovered: [(name: String, endpoint: NWEndpoint)] = []

    private var conn: JSONLineConnection?
    private(set) var connectedHost: String?
    /// The host's Qeepl version, from its hello.
    private(set) var hostVersion: String?
    /// The first version whose host takes Reply's quote (`reply-quote`).
    static let quotesSince = "0.4.419"
    /// The first host that takes `file-read-stop`; an older one would answer
    /// "unknown command" to a Cancel.
    static let readStopsSince = "0.4.464"
    /// The first host that takes `account-limits`; an older one would answer
    /// "unknown command", and a toast would ask to update it.
    static let limitsSince = "0.4.466"
    private var pendingHost: String?
    private var mirrors: [String: CanvasWindowView] = [:]  // host window id -> mirror
    /// Browsers and VS Code of the host (0.4.140), by host window id.
    /// Canvas text of the host (0.4.140), by host text id.
    private var textMirrors: [String: CanvasTextItem] = [:]
    /// The host's stable id (`NoteSync.selfID` there), from its hello: the
    /// overlap rule compares it with this Mac's (0.4.140).
    private(set) var hostPeerID: String?
    private var approveTimer: Timer?
    private var flyToNextOpened = false
    /// The first snapshot of a connection toasts and flies; later ones are
    /// silent refreshes (the host re-sends after rebuilding its canvas).
    private var sawFirstSnapshot = false
    private var hostSupportsFileTransfer = false
    private var fileSender: RemoteFileTransferSender?
    private var fileTransferToken: UUID?
    /// The notes of both Macs on this connection (0.4.125).
    private var noteChannel: NoteSync.Channel?
    // Fly to the mirrors only on a connect the user asked for by hand. The
    // quiet auto-reconnect at launch used to yank the camera away from the
    // just-restored canvas into the other Mac's corner of the world: the
    // canvas looked lost and "unpannable" (an active full-screen mirror eats
    // plain scrolling too).
    private var flyOnFirstSnapshot = false

    /// The host's load (`load` event, 0.4.164), as of `at`.
    private var lastHostLoad: MacLoad?
    /// Fresh load of the connected host; nil offline or older than 90 s.
    var hostLoad: MacLoad? {
        guard connectedHost != nil, let l = lastHostLoad, Date().timeIntervalSince(l.at) < 90 else { return nil }
        return l
    }
    /// Work this Mac's agents run on the host (0.4.164), by run id.
    /// Settable for tests.
    var runs: [String: RemoteRunRecord] = [:]

    struct RunError: Error { let message: String }

    func startRun(command: String, cwd: String?, title: String?, near: String?) -> Result<RemoteRunRecord, RunError> {
        guard let conn, let host = connectedHost else {
            return .failure(RunError(message: "not connected to the other Mac (Remote > Connect to Mac)"))
        }
        let rid = UUID().uuidString
        var req: [String: Any] = ["cmd": "remote-run", "rid": rid, "command": command]
        if let cwd, !cwd.isEmpty { req["cwd"] = cwd }
        if let title, !title.isEmpty { req["title"] = title }
        if let near { req["near"] = near }
        var record = RemoteRunRecord(rid: rid, command: command, host: host, state: "starting")
        record.caller = near
        runs[rid] = record
        conn.send(req)
        Log.info("run", "asked \(host) to run \(rid.prefix(8)): \(command.prefix(160))")
        return .success(record)
    }

    private func receiveRun(_ obj: [String: Any]) {
        guard let rid = obj["rid"] as? String, var r = runs[rid] else { return }
        r.apply(obj)
        runs[rid] = r
        if r.state == "done" || r.state == "failed" {
            Log.info("run", "\(rid.prefix(8)) on \(r.host): \(r.state) code=\(r.code.map(String.init) ?? "-")")
        }
    }

    private var hostsURL: URL {
        SessionStore.directory.appendingPathComponent("remote-hosts.json")
    }
    private var hostTokens: [String: String] = [:]

    /// Stable identity of this Mac's Qeepl towards hosts.
    private var clientId: String {
        if let id = UserDefaults.standard.string(forKey: "RemoteClientId") { return id }
        let id = UUID().uuidString
        UserDefaults.standard.set(id, forKey: "RemoteClientId")
        return id
    }

    // MARK: - Discovery

    func startDiscovery() {
        guard browser == nil else { return }
        // The host connected in the previous run comes back with the app (0.4.31): its
        // mirrors were open at quit, so a restart reconnects them. Only an explicit
        // Disconnect forgets it.
        if let data = try? Data(contentsOf: autoURL),
           let obj = try? JSONSerialization.jsonObject(with: data) as? [String: String] {
            autoConnectHost = obj["host"]
        }
        let b = NWBrowser(for: .bonjour(type: RemoteBridge.serviceType, domain: nil),
                          using: .tcp)
        b.browseResultsChangedHandler = { [weak self] results, _ in
            guard let self else { return }
            let own = Host.current().localizedName ?? ""
            self.discovered = results.compactMap { r in
                if case let .service(name, _, _, _) = r.endpoint, name != own {
                    return (name, r.endpoint)
                }
                return nil
            }.sorted { $0.name < $1.name }
            self.tryAutoConnect()
            self.armAutoRetry(reset: true)
            self.considerLAN()
        }
        b.start(queue: .main)
        browser = b
        // Bonjour alone misses one case: the host process restarts fast
        // enough that its service record never leaves the browse results, so
        // nothing "changes". A retry tick covers it (see armAutoRetry).
        armAutoRetry(reset: true)
        // Sleep leaves the TCP link half-open: after wake both sides still
        // believe it is alive, so `conn != nil` blocks auto-reconnect forever
        // and the mirrors stay frozen. Drop the connection before sleeping
        // (keeping the auto-connect target) and reconnect on wake.
        let ws = NSWorkspace.shared.notificationCenter
        ws.addObserver(forName: NSWorkspace.willSleepNotification, object: nil,
                       queue: .main) { [weak self] _ in
            guard let self, self.conn != nil else { return }
            Log.info("remote", "sleep: dropping the connection")
            self.disconnect()
        }
        ws.addObserver(forName: NSWorkspace.didWakeNotification, object: nil,
                       queue: .main) { [weak self] _ in
            DispatchQueue.main.asyncAfter(deadline: .now() + 2) { [weak self] in
                self?.tryAutoConnect()
                self?.armAutoRetry(reset: true)
            }
        }
    }

    /// Current wait before the next automatic attempt; doubles per miss.
    private var retryDelay: TimeInterval = 5

    /// One-shot retry tick, armed only while there is a target and no
    /// connection, backing off 5 s → 2 min. The old fixed 5 s repeating timer
    /// ticked forever: on Macs that never used Remote, and against a dead
    /// target all night (each attempt logging, and possibly waking a sleeping
    /// host through a Bonjour Sleep Proxy).
    private func armAutoRetry(reset: Bool) {
        if reset { retryDelay = 5 }
        autoRetryTimer?.invalidate()
        autoRetryTimer = nil
        guard autoConnectHost != nil, conn == nil else { return }
        let t = Timer(timeInterval: retryDelay, repeats: false) { [weak self] _ in
            guard let self else { return }
            self.autoRetryTimer = nil
            self.tryAutoConnect()
            self.retryDelay = min(self.retryDelay * 2, 120)
            self.armAutoRetry(reset: false)
        }
        t.tolerance = retryDelay * 0.2
        RunLoop.main.add(t, forMode: .common)
        autoRetryTimer = t
    }

    // MARK: - Auto-reconnect

    /// The host this Mac connected to in this run. While set, the client
    /// reconnects by itself whenever that host is visible and we are not
    /// connected (network drop, the other Mac asleep). Cleared by an explicit
    /// Disconnect; kept across launches (0.4.31).
    /// Lives in the support dir (not UserDefaults) so test copies with
    /// QEEPL_SUPPORT_DIR do not steer the real one.
    private(set) var autoConnectHost: String?
    private var autoRetryTimer: Timer?
    /// True while the in-flight connection attempt is automatic: those stay
    /// quiet on failure and must not re-trigger approval alerts forever.
    private var autoAttempt = false

    private var autoURL: URL {
        SessionStore.directory.appendingPathComponent("remote-autoconnect.json")
    }

    private func setAutoConnect(_ host: String?) {
        autoConnectHost = host
        if let host,
           let data = try? JSONSerialization.data(withJSONObject: ["host": host]) {
            try? data.write(to: autoURL, options: .atomic)
        } else {
            try? FileManager.default.removeItem(at: autoURL)
        }
    }

    private func tryAutoConnect() {
        guard Licensing.pro, conn == nil, pendingHost == nil,
              let target = autoConnectHost,
              let endpoint = RemoteReconnect.endpoint(
                bonjour: discovered.first(where: { $0.name == target })?.endpoint,
                routes: routes[target] ?? [], attempt: autoRouteTurn) else { return }
        autoRouteTurn += 1
        Log.info("remote", "auto-reconnecting to \(target)")
        connect(to: endpoint, name: target, auto: true)
    }

    // MARK: - Direct routes (0.4.59)

    /// Hosts send their Tailscale address in the hello reply. Away from home
    /// Bonjour finds nothing, so the same host is dialed there directly and
    /// the canvas comes back exactly as on the home network.
    private(set) var routes: [String: [String]] = {
        guard let data = try? Data(contentsOf: RemoteClient.routesURL),
              let dict = (try? JSONSerialization.jsonObject(with: data)) as? [String: [String]] else { return [:] }
        return dict
    }()
    private var routeTurn = 0
    private var autoRouteTurn = 0

    private static var routesURL: URL {
        SessionStore.directory.appendingPathComponent("remote-routes.json")
    }

    /// Bonjour when the host is on this network, else its remembered direct
    /// route (several addresses take turns between attempts).
    func endpoint(for name: String) -> NWEndpoint? {
        if let hit = discovered.first(where: { $0.name == name }) { return hit.endpoint }
        guard let list = routes[name], !list.isEmpty else { return nil }
        routeTurn += 1
        let parts = list[routeTurn % list.count].split(separator: ":")
        guard parts.count == 2, let port = NWEndpoint.Port(String(parts[1])) else { return nil }
        return .hostPort(host: NWEndpoint.Host(String(parts[0])), port: port)
    }

    /// Remembered hosts that Bonjour does not see right now (Remote menu).
    var awayHosts: [String] {
        routes.keys.filter { name in !discovered.contains { $0.name == name } }.sorted()
    }

    private func saveRoutes(_ list: [String], for name: String) {
        guard !list.isEmpty, routes[name] != list else { return }
        routes[name] = list
        if let data = try? JSONSerialization.data(withJSONObject: routes, options: [.prettyPrinted, .sortedKeys]) {
            try? data.write(to: Self.routesURL, options: .atomic)
        }
    }

    /// Disconnect chosen by the user (menu, CLI): also stop reconnecting.
    func disconnectAndForget() {
        if let ch = noteChannel { NoteSync.shared.forget(ch) }
        setAutoConnect(nil)
        autoRetryTimer?.invalidate()
        autoRetryTimer = nil
        disconnect()
    }

    // MARK: - Connection

    func connect(to endpoint: NWEndpoint, name: String, auto: Bool = false) {
        // Other Macs are Qeepl Pro (05.12).
        guard Licensing.pro else {
            if !auto { MainActor.assumeIsolated { (NSApp.delegate as? AppDelegate)?.canvas?.showSettings(.pro) } }
            return
        }
        disconnect()
        installPasteMonitorIfNeeded()
        loadHosts()
        autoAttempt = auto
        flyOnFirstSnapshot = !auto
        pendingHost = name
        sawFirstSnapshot = false
        currentEndpoint = endpoint
        roundTrip = nil
        pingOutstanding = nil
        let c = JSONLineConnection(NWConnection(to: endpoint,
                                                using: JSONLineConnection.tcpParameters()))
        c.onReady = { [weak self, weak c] in
            guard let self, let c, self.conn === c else { return }
            c.send(["hello": ["client": self.clientId,
                              "name": Host.current().localizedName ?? "Qeepl",
                              "token": self.hostTokens[name] ?? "",
                              "ver": RemoteBridge.appVersion,
                              "notes": NoteSync.version,
                              "peer": (self.controller?.noteSync ?? NoteSync.shared).selfID]])
            // A first-time connection waits for a human on the host to click
            // Allow; say so instead of looking frozen. Counted from our hello:
            // a Mac that is slow to reach, or not there at all, asks nobody.
            // Quiet auto attempts never toast: their sticky "Waiting for
            // approval" used to outlive the actual reconnect.
            guard !auto else { return }
            self.approveTimer?.invalidate()
            self.approveTimer = Timer.scheduledTimer(withTimeInterval: 2.5, repeats: false) { [weak self] _ in
                guard let self, self.connectedHost == nil, self.conn != nil else { return }
                Toast.shared.show(L("Click Allow on %@", "\(name)"), kind: .action, duration: nil)
            }
        }
        c.onMessage = { [weak self, weak c] obj in
            guard let self, let c, self.conn === c else { return }
            self.handle(obj)
        }
        c.onClosed = { [weak self, weak c] in
            guard let self, let c, self.conn === c else { return }
            self.connectionClosed()
        }
        conn = c
        c.start()
        Log.info("remote", "connecting to \(name) via \(endpoint)\(auto ? " (auto)" : "")")
        // Automatic attempts stay quiet until they succeed; a failed retry
        // toasting every few seconds would be noise.
        if !auto {
            Toast.shared.show(L("Connecting to %@…", Self.shortName("\(name)")), kind: .progress, duration: nil)
        }
        // A SYN to a port that died with a host restart can sit in waiting
        // forever, and a pending attempt blocks every retry: the reconnect
        // then never happens. Auto attempts give up after 15 s and retry
        // fresh (manual ones wait for the human clicking Allow).
        if auto {
            attemptTimer?.invalidate()
            attemptTimer = Timer(timeInterval: 15, repeats: false) { [weak self] _ in
                guard let self, self.connectedHost == nil, self.conn != nil else { return }
                Log.warn("remote", "auto-connect attempt to \(name) timed out; retrying")
                self.conn?.cancel()
            }
            if let timer = attemptTimer { RunLoop.main.add(timer, forMode: .common) }
        }
    }

    private var attemptTimer: Timer?

    /// Pro ended: off the other Mac, keeping where it reconnects; Pro again:
    /// back to it.
    func accessChanged() {
        if Licensing.pro { armAutoRetry(reset: true); tryAutoConnect() } else { disconnect() }
    }

    func disconnect() {
        guard conn != nil else { return }
        stopPings()
        cancelFileTransfer()
        RemoteFiles.shared.hostGone()
        hostSupportsFileTransfer = false
        approveTimer?.invalidate()
        approveTimer = nil
        attemptTimer?.invalidate()
        attemptTimer = nil
        conn?.onClosed = nil
        conn?.cancel()
        conn = nil
        closeNotes()
        crossSent = []
        crossNoteSent = []
        crossStateSent = [:]
        crossTimer?.invalidate()
        crossTimer = nil
        hostLinks = []
        controller?.setRemoteLinks([])
        frameBatcher.discardAll()
        pendingFeeds = [:]
        removeAllMirrors()
        if let host = connectedHost {
            Log.info("remote", "disconnected from \(host)")
            Toast.shared.show(L("Disconnected from %@", Self.shortName(host)), kind: .info, duration: 2.5)
        }
        connectedHost = nil
        pendingHost = nil
        lastHostLoad = nil
        hostPeerID = nil
    }

    private func connectionClosed(quiet: Bool = false) {
        stopPings()
        if !quiet, movingToLAN {
            // The local network let us down before a canvas came: stay on the
            // saved route for a while.
            movingToLAN = false
            lanFailedAt = Date()
        }
        cancelFileTransfer()
        RemoteFiles.shared.hostGone()
        hostSupportsFileTransfer = false
        approveTimer?.invalidate()
        approveTimer = nil
        attemptTimer?.invalidate()
        attemptTimer = nil
        let host = connectedHost ?? pendingHost
        let wasConnected = connectedHost != nil
        conn = nil
        closeNotes()
        crossSent = []
        crossNoteSent = []
        crossStateSent = [:]
        crossTimer?.invalidate()
        crossTimer = nil
        hostLinks = []
        controller?.setRemoteLinks([])
        frameBatcher.discardAll()
        // Mirrors stay (gray) with their last screen: feed what arrived.
        flushFeeds()
        // The layout outlives the drop: mirrors go gray and wait instead of
        // vanishing (a host reboot used to blank the canvas). The next
        // snapshot replaces them wholesale.
        for (_, w) in mirrors {
            w.mirrorLoading = false
            w.isOfflineMirror = true
            w.refreshOpacity()
        }
        for (_, t) in textMirrors { t.alphaValue = 0.55 }
        connectedHost = nil
        pendingHost = nil
        // A live link that dropped retries fast again; a failed attempt keeps
        // backing off (resetting here made a dead target retry every 5 s).
        armAutoRetry(reset: wasConnected)
        if let host {
            Log.warn("remote", "connection to \(host) closed")
            if quiet {
                // Moving to a faster route: nothing to tell.
            } else if wasConnected {
                Toast.shared.show(L("Connection to %@ lost", Self.shortName(host)), kind: .error, duration: 5)
            } else if !autoAttempt {
                Toast.shared.show(L("Could not connect to %@", Self.shortName(host)), kind: .error, duration: 5)
            }
        }
        autoAttempt = false
    }

    // MARK: - The local network first (0.4.352)

    /// Where the live connection goes: Bonjour (this network) or a saved route.
    private var currentEndpoint: NWEndpoint?
    /// The live link's round trip from the host's pong (`ping`, 0.4.126 hosts).
    private(set) var roundTrip: TimeInterval?
    private var pingTimer: Timer?
    private var pingOutstanding: Date?
    private var lanProbe: NWConnection?
    private var lanFailedAt: Date?
    /// The link is moving to the local network: no toasts on the way.
    private var movingToLAN = false

    var onLocalNetwork: Bool {
        if case .service = currentEndpoint { return true }
        return false
    }

    private func startPings() {
        pingTimer?.invalidate()
        let t = Timer(timeInterval: 20, repeats: true) { [weak self] _ in self?.ping() }
        t.fireDate = Date().addingTimeInterval(5)
        RunLoop.main.add(t, forMode: .common)
        pingTimer = t
    }

    private func stopPings() {
        pingTimer?.invalidate()
        pingTimer = nil
        pingOutstanding = nil
        lanProbe?.cancel()
        lanProbe = nil
    }

    private func ping() {
        // The first canvas can be megabytes: a pong behind it measures the
        // canvas, not the link (3 s on the Wi-Fi right after a restart).
        guard let conn, connectedHost != nil, sawFirstSnapshot else { return }
        // No pong for a whole round: the link is at least that slow.
        if let sent = pingOutstanding {
            roundTrip = max(roundTrip ?? 0, Date().timeIntervalSince(sent))
            considerLAN()
        } else {
            pingOutstanding = Date()
        }
        conn.send(["cmd": "ping", "t": Date().timeIntervalSince1970])
    }

    /// A slow link over a saved route, and Bonjour sees the same Mac here:
    /// knock on the local address first, move only if it answers faster.
    private func considerLAN() {
        guard conn != nil, connectedHost != nil, lanProbe == nil, !movingToLAN,
              let name = autoConnectHost else { return }
        let lan = discovered.first(where: { $0.name == name })?.endpoint
        let typed = [CGEventType.keyDown, .keyUp, .flagsChanged].map {
            CGEventSource.secondsSinceLastEventType(.combinedSessionState, eventType: $0)
        }.min() ?? .infinity
        guard let lan, RemoteReconnect.shouldMoveToLAN(onLAN: onLocalNetwork, lanSeen: true, roundTrip: roundTrip,
                                                       typingPause: typed >= UpdateController.typingPause,
                                                       lanFailedAt: lanFailedAt) else { return }
        let probe = NWConnection(to: lan, using: JSONLineConnection.tcpParameters())
        lanProbe = probe
        let started = Date()
        let give = { [weak self, weak probe] (why: String?) in
            guard let self, let probe, self.lanProbe === probe else { return }
            probe.cancel()
            self.lanProbe = nil
            let took = Date().timeIntervalSince(started)
            let link = self.roundTrip ?? .infinity
            if why == nil, took < link / 2 {
                self.moveToLAN(lan, name: name, took: took)
            } else {
                self.lanFailedAt = Date()
                Log.info("remote", "\(name) stays on its route: local network \(why ?? String(format: "%.0f ms", took * 1000))")
            }
        }
        probe.stateUpdateHandler = { state in
            switch state {
            case .ready: give(nil)
            case .failed(let e): give("failed: \(e)")
            case .waiting(let e): give("waiting: \(e)")
            default: break
            }
        }
        probe.start(queue: .main)
        DispatchQueue.main.asyncAfter(deadline: .now() + 3) { give("no answer in 3 s") }
    }

    private func moveToLAN(_ lan: NWEndpoint, name: String, took: TimeInterval) {
        guard let conn, connectedHost != nil else { return }
        Log.info("remote", String(format: "moving %@ to the local network: link %.0f ms, local %.0f ms",
                                  name, (roundTrip ?? 0) * 1000, took * 1000))
        movingToLAN = true
        conn.onClosed = nil
        conn.cancel()
        connectionClosed(quiet: true)
        connect(to: lan, name: name, auto: true)
    }

    private func closeNotes() {
        guard let ch = noteChannel else { return }
        noteChannel = nil
        NoteSync.shared.close(ch)
    }

    // MARK: - Docking on the host (0.4.126)

    /// The host's id of a mirror on this canvas: its terminal or its note.
    /// A request of `RemoteFiles` to the host; false without a connection.
    func sendFileRequest(_ obj: [String: Any]) -> Bool {
        guard let conn else { return false }
        conn.send(obj)
        return true
    }

    /// What this Mac knows of the subscriptions' limits, to a host that takes it.
    private func sendAccountLimits() {
        guard connectedHost != nil, let ver = hostVersion,
              !UpdateController.version(Self.limitsSince, isNewerThan: ver) else { return }
        conn?.send(["cmd": "account-limits", "limits": AccountLimits.shared.wire()])
    }

    /// A cancelled `RemoteFiles` read, to a host that knows the word.
    func sendFileReadStop(_ obj: [String: Any]) {
        guard let ver = hostVersion, !UpdateController.version(Self.readStopsSince, isNewerThan: ver) else { return }
        _ = sendFileRequest(obj)
    }

    func hostID(of w: CanvasWindowView) -> String? {
        if w.kind == .remote { return mirrors.first(where: { $0.value === w })?.key }
        // Two Macs that mirror each other share notes over both connections:
        // a note of the host can come over the one the host opened here. Its
        // id is the same; asked only of this connection's channel, it was nil
        // after a restart, and its knob undocked nothing (17.12).
        if w.isNoteMirror, let m = NoteSync.shared.mirror(for: w), let ch = noteChannel,
           m.channel === ch || (ch.peerID != nil && m.peerID == ch.peerID) { return m.id }
        return nil
    }

    /// Docks two mirrors on the host: they land there where they are here,
    /// side by side, and the host checks the pair like its own knob.
    /// True when the request went out.
    @discardableResult
    func requestLink(_ a: CanvasWindowView, _ b: CanvasWindowView) -> Bool {
        guard let conn else {
            Toast.shared.show(L("Reconnect to dock"), kind: .action, duration: 5)
            return false
        }
        guard let ha = hostID(of: a), let hb = hostID(of: b) else {
            Toast.shared.show(L("Dock windows of one Mac", connectedHost ?? L("the other Mac")), kind: .action, duration: 5)
            return false
        }
        func f(_ r: NSRect) -> [Double] { [r.minX, r.minY, r.width, r.height].map(Double.init) }
        conn.send(["cmd": "link", "a": ha, "b": hb, "fa": f(a.frame), "fb": f(b.frame)])
        Log.info("remote", "asked \(connectedHost ?? "?") to dock \(ha.prefix(8)) <-> \(hb.prefix(8))")
        Telemetry.shared.track("remote_dock")
        return true
    }

    @discardableResult
    func requestUnlink(_ l: TerminalLink) -> Bool {
        // A window of this Mac is `mirror-<id>` on the host: a dock the host
        // made between its terminal and its mirror of one here (0.4.140).
        func name(_ id: String) -> String? {
            guard let w = controller?.canvasWindows.first(where: { $0.id == id }) else { return nil }
            return w.isMirror ? hostID(of: w) : "mirror-" + w.id
        }
        guard let conn else {
            Toast.shared.show(L("Reconnect to undock"), kind: .action, duration: 5)
            return false
        }
        guard let a = name(l.a), let b = name(l.b) else {
            Log.warn("remote", "cannot undock \(l.a.prefix(15)) x \(l.b.prefix(15)): no id on \(connectedHost ?? "?")")
            return false
        }
        conn.send(["cmd": "unlink", "a": a, "b": b])
        Log.info("remote", "asked \(connectedHost ?? "?") to undock \(a.prefix(8)) x \(b.prefix(8))")
        return true
    }

    // MARK: - A terminal here docked to one of the host's (0.4.130)

    /// Cross links the host knows about: "<host id>|<local id>".
    private var crossSent: Set<String> = []
    /// Notes here docked to the host's terminals, as `<host terminal>|<note>` (0.4.132).
    private var crossNoteSent: Set<String> = []

    /// Notes here docked to the host's terminals: the Claude there follows
    /// them through its mirrors of them (0.4.132).
    private func crossNotePairs() -> [(host: String, note: CanvasWindowView)] {
        guard let controller else { return [] }
        var out: [(String, CanvasWindowView)] = []
        for l in controller.links {
            let a = controller.canvasWindows.first { $0.id == l.a }, b = controller.canvasWindows.first { $0.id == l.b }
            guard let a, let b, a.isMirror != b.isMirror else { continue }
            let mirror = a.isMirror ? a : b, local = a.isMirror ? b : a
            guard mirror.kind == .remote, local.kind == .note, let hid = hostID(of: mirror) else { continue }
            out.append((hid, local))
        }
        return out
    }
    private var crossTitles: [String: String] = [:]
    private var crossStateSent: [String: String] = [:]
    private var crossTimer: Timer?

    /// Pairs of a terminal here and a mirror, from this canvas's links.
    private func crossPairs() -> [(host: String, local: CanvasWindowView)] {
        guard let controller else { return [] }
        var out: [(String, CanvasWindowView)] = []
        for l in controller.links {
            let a = controller.canvasWindows.first { $0.id == l.a }, b = controller.canvasWindows.first { $0.id == l.b }
            guard let a, let b, a.isMirror != b.isMirror else { continue }
            let mirror = a.isMirror ? a : b, local = a.isMirror ? b : a
            guard mirror.kind == .remote, local.kind == .terminal, let hid = hostID(of: mirror) else { continue }
            out.append((hid, local))
        }
        return out
    }

    /// Tells the host which of its terminals are docked to terminals here.
    func syncCrossLinks() {
        guard let conn, connectedHost != nil else { return }
        let pairs = crossPairs()
        var now: Set<String> = []
        for (hid, local) in pairs {
            let key = hid + "|" + local.id
            now.insert(key)
            guard !crossSent.contains(key) || crossTitles[key] != local.title else { continue }
            crossTitles[key] = local.title
            conn.send(["cmd": "cross-link", "id": hid, "peer": local.id, "title": local.title, "on": true,
                       "claude": controller?.isLocalClaude(local) ?? false])
            Log.info("remote", "docked \(local.id.prefix(8)) here to \(hid.prefix(8)) on \(connectedHost ?? "?")")
        }
        for key in crossSent.subtracting(now) {
            let parts = key.split(separator: "|", omittingEmptySubsequences: false).map(String.init)
            conn.send(["cmd": "cross-link", "id": parts[0], "peer": parts[1], "on": false])
            crossStateSent[key] = nil
        }
        crossSent = now
        var notesNow: Set<String> = []
        for (hid, note) in crossNotePairs() {
            let key = hid + "|" + note.id
            notesNow.insert(key)
            guard !crossNoteSent.contains(key) else { continue }
            conn.send(["cmd": "cross-note", "id": hid, "note": note.id, "title": note.title, "on": true])
            Log.info("remote", "docked note \(note.id.prefix(8)) here to \(hid.prefix(8)) on \(connectedHost ?? "?")")
        }
        for key in crossNoteSent.subtracting(notesNow) {
            let parts = key.split(separator: "|", omittingEmptySubsequences: false).map(String.init)
            conn.send(["cmd": "cross-note", "id": parts[0], "note": parts[1], "on": false])
        }
        crossNoteSent = notesNow
        crossTimer?.invalidate()
        crossTimer = nil
        guard !now.isEmpty else { return }
        pushCrossState()
        let t = Timer(timeInterval: 2, repeats: true) { [weak self] _ in self?.pushCrossState() }
        RunLoop.main.add(t, forMode: .common)
        crossTimer = t
    }

    /// The Claude here, as the host's Claude reads it (`partner read`): sent
    /// when it changes.
    private func pushCrossState() {
        guard let conn, let controller else { return }
        for (hid, local) in crossPairs() {
            let key = hid + "|" + local.id
            let read = controller.partnerStateOfLocal(local)
            let sig = "\(read.state)|\(read.turns)|\(read.text.hashValue)"
            guard crossStateSent[key] != sig else { continue }
            crossStateSent[key] = sig
            conn.send(["cmd": "cross-state", "id": hid, "peer": local.id, "title": local.title,
                       "state": read.state, "turns": read.turns, "hooked": read.hooked, "conversation": read.text])
        }
    }

    /// The host's docked pairs, as mirror windows here.
    private var hostLinks: [[String]] = []

    func applyHostLinks() {
        guard let controller else { return }
        let pairs = hostLinks.compactMap { p -> TerminalLink? in
            guard p.count == 2 else { return nil }
            func window(_ id: String) -> String? {
                if let w = mirrors[id] { return w.id }
                // The host's mirror of a note here: that note (0.4.132).
                if id.hasPrefix("mirror-"), let own = controller.canvasWindows.first(where: { !$0.isMirror && $0.id == String(id.dropFirst(7)) }) {
                    return own.id
                }
                return NoteSync.shared.mirrors[id].map { $0.window.id }
            }
            guard let a = window(p[0]), let b = window(p[1]) else { return nil }
            return TerminalLink(a: a, b: b)
        }
        controller.setRemoteLinks(pairs)
    }

    /// Mirror ids locked on this Mac (terminals and notes of the other one).
    func isLockedMirror(_ id: String) -> Bool { lockedMirrors.contains(id) }

    /// A mirror window was closed locally (red dot): just forget it.
    func mirrorClosedLocally(_ windowId: String) {
        mirrors = mirrors.filter { $0.value.id != windowId }
    }

    /// Closing a mirror closes the REAL terminal on the host (0.3.9+ hosts).
    /// The mirror itself is removed by the host's close broadcast, so the
    /// close is confirmed; an older host answers {ok: false} and the toast
    /// explains, the mirror stays. Returns false when not connected: the
    /// caller then just drops the mirror locally.
    /// ⌘Z of a window of the host closed from here: the host reopens it
    /// from its own history (a host older than this ignores it).
    /// The theme changed here: every program the mirrored terminals run draws again on the host.
    func requestRedrawOfMirrors() {
        guard let conn else { return }
        for (id, w) in mirrors where w.kind == .remote || w.kind == .terminal { conn.send(["cmd": "redraw", "id": id]) }
    }

    func requestReopenHostWindow(id: String) -> Bool {
        guard let conn else { return false }
        Log.info("remote", "asking \(connectedHost ?? "?") to reopen \(id.prefix(8))")
        conn.send(["cmd": "reopen", "id": id])
        return true
    }

    func requestCloseHostWindow(for w: CanvasWindowView) -> Bool {
        guard let conn,
              let hostId = mirrors.first(where: { $0.value === w })?.key
        else { return false }
        Log.info("remote", "closing \(w.kind.rawValue) \(hostId.prefix(8)) on \(connectedHost ?? "?")")
        conn.send(["cmd": "close", "id": hostId])
        return true
    }

    /// A Mac's name for a toast: "Kostya’s MacBook Air" is "MacBook Air".
    static func shortName(_ name: String) -> String {
        for mark in ["’s ", "'s "] {
            if let r = name.range(of: mark), !name[r.upperBound...].isEmpty { return String(name[r.upperBound...]) }
        }
        return name
    }

    /// True while a host `frame` event is being applied to a mirror, so the
    /// resulting didSet is not sent back to the host as a move.
    private var applyingHostFrame = false

    /// A mirror was dragged locally: the host window follows (0.3.6+ hosts).
    /// Sends are coalesced to ~30 Hz: the drag fires at display rate, and a
    /// flood of tiny frame lines made the host window trail jerkily. The last
    /// position always flushes, so host and mirror end up aligned.
    private lazy var frameBatcher = Coalescer<String, NSRect>(
        interval: 1.0 / 30.0,
        emit: { [unowned self] id, f in
            var cmd: [String: Any] = ["cmd": "frame", "id": id, "x": f.minX, "y": f.minY, "w": f.width, "h": f.height]
            if self.controller?.isPersonDragging == true { cmd["drag"] = true; self.draggedFrameIDs.insert(id) }
            self.conn?.send(cmd)
        })

    /// Host windows whose frames went out marked `drag` since the last drop.
    private var draggedFrameIDs: Set<String> = []

    func resendDraggedFrames() {
        let ids = draggedFrameIDs
        draggedFrameIDs = []
        for id in ids {
            guard let w = mirrors[id], !w.isClosing else { continue }
            frameBatcher.submit(id, w.frame)
        }
    }

    func mirrorFrameChanged(_ w: CanvasWindowView) {
        guard !applyingHostFrame, conn != nil,
              let hostId = mirrors.first(where: { $0.value === w })?.key
        else { return }
        localMoves[hostId] = (w.frame, Date())
        frameBatcher.submit(hostId, w.frame)
    }

    /// Where the host last said each of its windows stands (a snapshot or a
    /// `frame` event), by host id.
    private var hostFrames: [String: NSRect] = [:]
    /// Mirrors this Mac moved itself, by host id: where to and when.
    private var localMoves: [String: (to: NSRect, at: Date)] = [:]

    /// A snapshot the host built before this Mac's move and delivered after
    /// it (22.12: the Air, 36 MB behind after its restart, resynced with a
    /// snapshot from 10:05:47 that reached the Pro at 10:06:05; the swap at
    /// 10:05:56 in between went back): a mirror this Mac moved in the last
    /// minute, which the snapshot puts back where the host had it before,
    /// keeps its new place and the host gets it again.
    static func keepsLocalMove(snapshot: NSRect, hostBefore: NSRect?, moved: NSRect, at: Date, now: Date = Date()) -> Bool {
        guard now.timeIntervalSince(at) < 60, let before = hostBefore else { return false }
        func same(_ a: NSRect, _ b: NSRect) -> Bool {
            abs(a.minX - b.minX) < 1 && abs(a.minY - b.minY) < 1 && abs(a.width - b.width) < 1 && abs(a.height - b.height) < 1
        }
        return same(snapshot, before) && !same(snapshot, moved)
    }

    /// Mirror output received in this main-queue turn, fed in one go per
    /// mirror right after the receive callback: same latency, one parser
    /// pass instead of one per line (older hosts send a line per pty chunk).
    private var pendingFeeds: [String: Data] = [:]
    private var feedFlushScheduled = false

    private func flushFeeds() {
        feedFlushScheduled = false
        guard !pendingFeeds.isEmpty else { return }
        let batch = pendingFeeds
        pendingFeeds = [:]
        for (id, data) in batch {
            guard let pane = mirrors[id]?.contentPane as? RemoteTerminalPane else { continue }
            pane.feed(data)
        }
    }

    // MARK: - Paste into a mirror

    /// Starts a real upload; local paths are never mistaken for host paths.
    /// The caller accepts a drag only when this returns true. All callbacks
    /// and target checks run on main, while source reads run on a worker.
    @discardableResult
    func sendFiles(_ urls: [URL], to mirror: CanvasWindowView) -> Bool {
        guard let connection = conn, let host = connectedHost, !mirror.isOfflineMirror,
              let hostID = mirrors.first(where: { $0.value === mirror })?.key else {
            Toast.shared.show(L("Reconnect to send files"), kind: .action, duration: 5)
            return false
        }
        guard !mirror.isLocked else {
            Toast.shared.show(L("Unlock the terminal first"), kind: .action, duration: 5,
                              button: ToastButton(title: L("Unlock")) { [weak self, weak mirror] in
                                  if let mirror, !mirror.isClosing { self?.controller?.setLocked(mirror, false) }
                              })
            return false
        }
        guard hostSupportsFileTransfer else {
            Toast.shared.show(L("Update Qeepl on %@ first", "\(host)"), kind: .action, duration: 7)
            return false
        }
        guard fileSender == nil else {
            Toast.shared.show(L("A transfer is still running"), kind: .action, duration: 5)
            return false
        }
        guard !urls.isEmpty else { return false }
        let token = UUID()
        fileTransferToken = token
        let count = urls.count
        let label = count == 1 ? "file" : "\(count) files"
        fileSender = RemoteFileTransferSender(urls: urls, target: hostID,
            send: { [weak self, weak connection, weak mirror] request in
                guard let self, self.fileTransferToken == token else { return }
                guard let connection, self.conn === connection, self.connectedHost != nil,
                      let mirror, self.mirrors[hostID] === mirror,
                      !mirror.isLocked, !mirror.isOfflineMirror else {
                    self.fileSender?.cancel("File transfer interrupted; reconnect or unlock the terminal and drop the files again")
                    return
                }
                connection.send(request)
            }, completed: { [weak self] paths in
                guard let self, self.fileTransferToken == token else { return }
                self.fileSender = nil
                self.fileTransferToken = nil
                Log.info("remote", "transferred \(paths.count) file(s) to \(host), terminal \(hostID.prefix(8))")
                Toast.shared.show(count == 1 ? L("File sent to %@", host)
                                  : L("%d files sent to %@", count, host), kind: .success, duration: 5)
            }, failed: { [weak self, weak connection] error in
                guard let self, self.fileTransferToken == token else { return }
                if let id = self.fileSender?.id, self.conn === connection {
                    connection?.send(["cmd": "file-cancel", "transfer": id])
                }
                self.fileSender = nil
                self.fileTransferToken = nil
                Log.error("remote", "file transfer to \(host) failed: \(error)")
                Toast.shared.show(error, kind: .error, duration: 7)
            }, progress: { [weak self] sent, total in
                guard let self, self.fileTransferToken == token else { return }
                let share = total == 0 ? 1 : Double(sent) / Double(total)
                Toast.shared.show(L("Sending %@ to %@…", "\(label)", "\(host)"), kind: .progress, duration: nil, progress: share)
            })
        Toast.shared.show(L("Sending %@ to %@…", "\(label)", "\(host)"), kind: .progress, duration: nil, progress: 0)
        fileSender?.start()
        return true
    }

    private func cancelFileTransfer() {
        guard let sender = fileSender else { return }
        conn?.send(["cmd": "file-cancel", "transfer": sender.id])
        sender.cancel("File transfer interrupted by disconnection")
        fileSender = nil
        fileTransferToken = nil
    }

    /// Pasteboard payloads above this stop with a toast instead of stalling
    /// the connection (a 5K screenshot PNG is well under it).
    static let maxClipboardBytes = 32 * 1_048_576

    private var pasteMonitor: Any?

    /// Paste shortcuts aimed at a mirror are intercepted before SwiftTerm
    /// sees them (its keyDown is not open to overriding; the project routes
    /// global key handling through local monitors anyway). Ctrl+V ships the
    /// whole local pasteboard; Cmd+V ships it only when it holds just an
    /// image, because the default paste types text into the pty fine but
    /// does nothing at all for images.
    private func installPasteMonitorIfNeeded() {
        guard pasteMonitor == nil else { return }
        pasteMonitor = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { [weak self] event in
            guard let self, self.handlePasteShortcut(event) else { return event }
            return nil
        }
    }

    private func handlePasteShortcut(_ event: NSEvent) -> Bool {
        guard conn != nil, TerminalKeyboard.isPasteKey(event) else { return false }
        let mods = event.modifierFlags.intersection(.deviceIndependentFlagsMask)
        let isCtrlV = mods.contains(.control) && !mods.contains(.command) && !mods.contains(.option)
        let isCmdV = mods.contains(.command) && !mods.contains(.control) && !mods.contains(.option)
        guard isCtrlV || isCmdV else { return false }

        // Only when the keystroke is headed into a mirror's terminal.
        var view = event.window?.firstResponder as? NSView
        while let v = view, !(v is RemoteTerminalPane) { view = v.superview }
        guard let pane = view as? RemoteTerminalPane,
              let hostId = mirrors.first(where: { $0.value.contentPane === pane })?.key else {
            return false
        }

        let pb = NSPasteboard.general
        var png = pb.data(forType: .png)
        if png == nil, let img = NSImage(pasteboard: pb),
           let tiff = img.tiffRepresentation {
            // Whatever image format is on the pasteboard (screenshots can be
            // HEIC these days): AppKit decodes it, PNG travels.
            png = NSBitmapImageRep(data: tiff)?.representation(using: .png, properties: [:])
        }
        png = png.map(Self.compactPNG)
        let text = pb.string(forType: .string)
        // The picture is kept here too, for its "[Image #N]" in the box: the
        // paste never reached the terminal's own record (01.12: only the
        // newest tag opened, from what was still on the pasteboard).
        if png != nil, isCmdV ? text == nil : true { (pane.terminal as? PaneTerminalView)?.notePastedPicture() }
        if isCmdV {
            guard text == nil, png != nil else { return false }
            return shipClipboard(png: png, text: nil, pasteInto: hostId)
        }
        // An empty pasteboard falls through: the bare 0x16 still reaches the
        // host pty as before.
        guard png != nil || text != nil else { return false }
        return shipClipboard(png: png, text: text, pasteInto: hostId)
    }

    /// A paste shortcut on a mirror: copy this Mac's pasteboard onto the
    /// host's, then press Ctrl+V in the real pty. The program there (Claude
    /// Code's image paste, say) reads the host pasteboard and finds the same
    /// content the user just copied here. Ordering is guaranteed: both lines
    /// travel the same TCP stream, the host applies them in sequence.
    /// Puts a picture on the connected Mac's clipboard as well, without
    /// pasting it anywhere (Copy Window Image, 0.4.183); its name, or nil when
    /// no Mac is connected or the picture is too large.
    /// The person looked at a window here: the other Mac's bot hears it
    /// (0.4.187, `seen` in RemoteBridge) and its red frame goes there too
    /// (0.4.371). Each window once in 2 s at most: typing calls this on every
    /// key, and a click right after the agent finished must still get through.
    func tellSeen(_ id: String) {
        guard let conn else { return }
        let now = Date()
        if let at = seenSent[id], now.timeIntervalSince(at) < 2 { return }
        seenSent[id] = now
        if seenSent.count > 300 { seenSent = seenSent.filter { now.timeIntervalSince($0.value) < 2 } }
        conn.send(["cmd": "seen", "id": id])
    }
    private var seenSent: [String: Date] = [:]

    /// Pictures of a host conversation that are not here yet: each asked
    /// once, again after a minute without an answer (an older host is silent).
    private var picturesAsked: [String: Date] = [:]
    func askPictures(_ talk: [ClaudeTranscript.Message]) {
        guard let conn else { return }
        let now = Date()
        for key in talk.flatMap(\.images) where !SimpleImages.shared.has(key) {
            if let at = picturesAsked[key], now.timeIntervalSince(at) < 60 { continue }
            picturesAsked[key] = now
            conn.send(["cmd": "image", "key": key])
        }
    }

    /// A picture to send, as an ordinary PNG: 8 bits a channel, sRGB. A
    /// screenshot of a wide colour screen is 16 bits a channel, and its PNG
    /// came to 18-27 MB (22.12: Kostya pasted a screenshot into a terminal of
    /// the Air, both Macs stalled on 36 MB of base64 on the line the
    /// terminals' output takes). Small pictures go as they are.
    nonisolated static func compactPNG(_ data: Data) -> Data {
        guard data.count > 3 * 1_048_576,
              let src = CGImageSourceCreateWithData(data as CFData, nil),
              let image = CGImageSourceCreateImageAtIndex(src, 0, nil) else { return data }
        let w = image.width, h = image.height
        guard let space = CGColorSpace(name: CGColorSpace.sRGB),
              let ctx = CGContext(data: nil, width: w, height: h, bitsPerComponent: 8, bytesPerRow: 0, space: space,
                                  bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else { return data }
        ctx.draw(image, in: CGRect(x: 0, y: 0, width: w, height: h))
        guard let flat = ctx.makeImage() else { return data }
        let out = NSMutableData()
        guard let dst = CGImageDestinationCreateWithData(out, "public.png" as CFString, 1, nil) else { return data }
        CGImageDestinationAddImage(dst, flat, nil)
        guard CGImageDestinationFinalize(dst), out.length < data.count else { return data }
        Log.info("remote", "picture \(w)x\(h) made ordinary: \(data.count) -> \(out.length) bytes")
        return out as Data
    }

    func shareClipboardImage(_ png: Data) -> String? {
        let png = Self.compactPNG(png)
        guard let conn, let host = connectedHost, png.count <= Self.maxClipboardBytes else { return nil }
        conn.send(["cmd": "clipboard", "kind": "png", "data": png.base64EncodedString()])
        return host
    }

    func shipClipboard(png: Data?, text: String?, pasteInto hostId: String) -> Bool {
        guard let conn else { return false }
        if let png {
            guard png.count <= Self.maxClipboardBytes else {
                Toast.shared.show(L("Image too large: %@ MB", "\(png.count / 1_048_576)"), kind: .error, duration: 5)
                return true
            }
            Log.info("remote", "shipping clipboard image (\(png.count) bytes) to \(connectedHost ?? "?")")
            conn.send(["cmd": "clipboard", "kind": "png",
                       "data": png.base64EncodedString()])
        } else if let text {
            conn.send(["cmd": "clipboard", "kind": "text",
                       "data": Data(text.utf8).base64EncodedString()])
        } else {
            return false
        }
        conn.send(["cmd": "input", "id": hostId,
                   "data": Data([0x16]).base64EncodedString()])
        return true
    }

    /// Opens a NEW terminal on the connected host; its mirror arrives as an
    /// `open` event and the camera flies to it.
    func requestNewTerminal(at worldPoint: CGPoint? = nil) {
        guard let conn, let host = connectedHost else { return }
        Log.info("remote", "requesting new terminal on \(host)")
        flyToNextOpened = true
        var req: [String: Any] = ["cmd": "remote-term"]
        if let worldPoint {
            req["x"] = worldPoint.x
            req["y"] = worldPoint.y
        }
        conn.send(req)
    }

    // MARK: - Protocol

    /// `memory` from the host: its window id -> bytes; a mirror it leaves
    /// out (asleep, nothing running) shows none.
    static func applyMemory(_ obj: [String: Any], to windows: [String: CanvasWindowView]) {
        let map = obj["windows"] as? [String: Any] ?? [:]
        for (id, w) in windows { w.memoryBytes = (map[id] as? NSNumber)?.uint64Value }
    }

    private func handle(_ obj: [String: Any]) {
        // Ordering barrier: every event other than output (snapshot, open,
        // close, frame...) must see the mirrors with all earlier bytes fed.
        if (obj["event"] as? String) != "output" { flushFeeds() }
        if let hello = obj["hello"] as? [String: Any] {
            approveTimer?.invalidate()
            approveTimer = nil
            attemptTimer?.invalidate()
            attemptTimer = nil
            if (hello["ok"] as? Bool) == true {
                hostSupportsFileTransfer = hello["fileTransfer"] as? Int == RemoteFileTransfer.version
                // A stale sticky toast ("Waiting for approval…") must not
                // outlive the successful connect: quiet auto-reconnects show
                // no toast of their own to replace it.
                Toast.shared.hide()
                let host = (hello["name"] as? String) ?? pendingHost ?? "?"
                if let token = hello["token"] as? String, let pending = pendingHost {
                    hostTokens[pending] = token
                    saveHosts()
                }
                if let list = hello["routes"] as? [String], let pending = pendingHost {
                    saveRoutes(list, for: pending)
                }
                connectedHost = host
                hostPeerID = hello["peer"] as? String
                // From now on, reconnect by ourselves: remembered under the
                // name we DIALED (the Bonjour service name), which is what
                // the reconnect lookup searches discovery for; the hello
                // name is display-only and may differ.
                setAutoConnect(pendingHost ?? host)
                autoAttempt = false
                autoRetryTimer?.invalidate()
                autoRetryTimer = nil
                conn?.send(["cmd": "remote-attach"])
                // The subscriptions' names, both ways (17.12).
                conn?.send(["cmd": "account-names", "names": AccountNames.shared.wire])
                // The docking mode, both ways: the later choice wins (0.4.484).
                conn?.send(["cmd": "dock-mode"].merging(DockMode.wire) { a, _ in a })
                startPings()
                // A hello is not a canvas. Bound the wait for its first snapshot as well.
                attemptTimer = Timer(timeInterval: snapshotTimeout, repeats: false) { [weak self] _ in
                    guard let self, !self.sawFirstSnapshot, self.conn != nil else { return }
                    Log.warn("remote", "snapshot from \(host) timed out after hello; reconnecting")
                    self.conn?.cancel()
                }
                if let timer = attemptTimer { RunLoop.main.add(timer, forMode: .common) }
                // Runs that were going when the link dropped: ask how they are (0.4.164).
                for r in runs.values where r.state == "running" || r.state == "starting" {
                    conn?.send(["cmd": "run-status", "rid": r.rid])
                }
                if hello["notes"] as? Int == NoteSync.version, let c = conn {
                    let ch = NoteSync.Channel(name: host) { [weak c] obj in c?.send(obj) }
                    noteChannel = ch
                    NoteSync.shared.open(ch)
                }
                Log.info("remote", "connected to \(host)")
                // Mirrors still gray until the snapshot comes: they say so.
                for w in mirrors.values { w.mirrorLoading = true; w.refreshOpacity() }
                Telemetry.shared.track("remote_connect")
                // Two Macs, one version: when the host is ahead, this Mac
                // updates itself right away (the banner's ✕ postpones).
                // A host that is behind catches up on its own: it reads the
                // client's version from the hello.
                hostVersion = hello["ver"] as? String
                sendAccountLimits()
                if let hostVer = hello["ver"] as? String,
                   UpdateController.version(hostVer, isNewerThan: RemoteBridge.appVersion),
                   UpdateController.shared.checkNow() {
                    Log.info("remote", "\(host) runs \(hostVer), this Mac \(RemoteBridge.appVersion): updating")
                    Toast.shared.show(L("Updating to Qeepl %2$@", "\(host)", "\(hostVer)"), kind: .info, duration: 6)
                }
            } else {
                let host = pendingHost ?? "the other Mac"
                Log.warn("remote", "host denied the connection")
                Toast.shared.show(L("%@ declined the connection", "\(host)"), kind: .error, duration: 5)
                if autoAttempt {
                    // Never loop a denied host: every retry would pop the
                    // approval alert over there again.
                    setAutoConnect(nil)
                }
                disconnect()
            }
            return
        }

        if obj["event"] as? String == "file-transfer" {
            fileSender?.receive(obj)
            return
        }

        if let note = obj["note"] as? [String: Any] {
            if let ch = noteChannel { NoteSync.shared.receive(note, from: ch) }
            return
        }

        // A host that predates a command answers {ok: false}; silence here
        // looked like a dead button (0.3.0 hosts and `remote-term`).
        if (obj["ok"] as? Bool) == false {
            let err = (obj["error"] as? String) ?? "error"
            let host = connectedHost ?? "Host"
            flyToNextOpened = false
            Log.warn("remote", "host rejected a command: \(err)")
            if err == "unknown remote command" {
                Toast.shared.show(L("Update Qeepl on %@ first", "\(host)"), kind: .action, duration: 6)
            } else {
                Toast.shared.show(L("%@: %@", "\(host)", "\(err)"), kind: .error, duration: 5)
            }
            return
        }

        switch obj["event"] as? String {
        case "snapshot":
            autoRouteTurn = 0
            attemptTimer?.invalidate()
            attemptTimer = nil
            // Every mirror is made anew: the one the person was in comes back
            // active, with the keyboard if it had it (a reconnect used to
            // leave the typing going nowhere).
            let active = mirrors.first { $0.value === controller?.activeWindow }
            let hadKeys = active?.value.holdsKeyboard ?? false
            let hostBefore = hostFrames
            removeAllMirrors()
            for w in (obj["windows"] as? [[String: Any]]) ?? [] {
                addMirror(w)
            }
            for (id, move) in localMoves {
                guard let w = mirrors[id] else { continue }
                if Self.keepsLocalMove(snapshot: w.frame, hostBefore: hostBefore[id], moved: move.to, at: move.at) {
                    Log.info("remote", "snapshot put \(id.prefix(8)) back where it was; it keeps this Mac's move")
                    w.frame = move.to
                }
            }
            localMoves = localMoves.filter { Date().timeIntervalSince($0.value.at) < 60 }
            // Docks with these windows are judged where the snapshot put them.
            controller?.scheduleLinkValidation()
            if let id = active?.key, let w = mirrors[id] {
                controller?.activateWindow(w, raise: false, focus: hadKeys)
            }
            for item in (obj["items"] as? [[String: Any]]) ?? [] { upsertItem(item) }
            let host = connectedHost ?? "?"
            applyHostLinks()
            // Docks made before a reconnect: the host learns them again.
            DispatchQueue.main.async { [weak self] in self?.syncCrossLinks() }
            if movingToLAN {
                movingToLAN = false
                sawFirstSnapshot = true
                Log.info("remote", "\(host) now over the local network: \(mirrors.count) terminal(s)")
            } else if sawFirstSnapshot {
                // The host rebuilt its canvas (profile switch): mirrors were
                // replaced in place, no fanfare.
                Log.info("remote", "snapshot refresh from \(host): \(mirrors.count) terminal(s)")
            } else if let first = mirrors.values.first {
                sawFirstSnapshot = true
                // Short (0.4.487): the count of terminals said nothing.
                Toast.shared.show(L("Connected to %@", Self.shortName(host)), kind: .success, duration: 3.5)
                if flyOnFirstSnapshot { controller?.flyToWindow(first) }
            } else {
                sawFirstSnapshot = true
                Toast.shared.show(L("Connected to %@", Self.shortName(host)), kind: .success, duration: 6,
                                  button: ToastButton(title: L("New Terminal")) { [weak self] in self?.requestNewTerminal() })
            }
        case "open":
            if let w = obj["window"] as? [String: Any] {
                addMirror(w)
                applyHostLinks()
                if flyToNextOpened, let id = w["id"] as? String, let mirror = mirrors[id] {
                    flyToNextOpened = false
                    controller?.flyToWindow(mirror)
                }
            }
        case "close":
            if let id = obj["id"] as? String, let w = mirrors.removeValue(forKey: id) {
                Log.info("remote", "mirror \(id.prefix(8)) \"\(w.title)\" closed by the host")
                controller?.forgetLinks(of: w.id)
                if controller?.activeWindow === w { controller?.mirrorWindowRemoved(w) }
                w.isClosing = true
                w.animateOut { w.removeFromSuperview() }
            }
        case "item":
            if let item = obj["item"] as? [String: Any] { upsertItem(item) }
        case "item-close":
            if let id = obj["id"] as? String, let t = textMirrors.removeValue(forKey: id) {
                t.removeFromSuperview()
            }
        case "frame":
            if let id = obj["id"] as? String, let w = mirrors[id],
               let x = num(obj["x"]), let y = num(obj["y"]),
               let wd = num(obj["w"]), let h = num(obj["h"]),
               controller?.holdRegapFrame(w, CanvasWindowView.sanitizedFrame(NSRect(x: x, y: y, width: wd, height: h))) != true {
                applyingHostFrame = true
                hostFrames[id] = CanvasWindowView.sanitizedFrame(NSRect(x: x, y: y, width: wd, height: h))
                w.noteRemoteDrag(obj)
                // Exactly where the host has it (0.4.140): one canvas on both Macs.
                w.frame = CanvasWindowView.sanitizedFrame(NSRect(x: x, y: y, width: wd, height: h))
                applyingHostFrame = false
                controller?.scheduleMirrorOverlapCheck()
            }
        case "file-part":
            RemoteFiles.shared.receivePart(obj)
        case "geometry":
            if let id = obj["id"] as? String,
               let pane = mirrors[id]?.contentPane as? RemoteTerminalPane {
                pane.applyHostGeometry(obj)
            }
        case "agent":
            // Claude Code state of a host terminal (host 0.4.9+).
            if let id = obj["id"] as? String, let w = mirrors[id],
               let raw = obj["state"] as? String, let state = AgentState(rawValue: raw) {
                w.applyAgent(state, message: obj["message"] as? String)
                w.remoteClaude = true
            }
        case "jobs":
            if let id = obj["id"] as? String, let w = mirrors[id] {
                let text = obj["text"] as? String ?? ""
                w.setJobs(RunningJob.list(obj["list"]), text: text.isEmpty ? nil : text)
                Self.learnClaude(obj, mirror: w)
            }
        case "loading":
            if let id = obj["id"] as? String, let w = mirrors[id] { w.loading = LoadingMoment(dict: obj["loading"]) }
        case "links":
            hostLinks = (obj["pairs"] as? [[String]]) ?? []
            applyHostLinks()
        case "partner-say":
            // The host's Claude prompts a terminal here docked to it (0.4.130).
            if let peer = obj["peer"] as? String, let text = obj["text"] as? String, !text.isEmpty {
                controller?.pasteFromPartner(into: peer, text: text, from: (obj["from"] as? String) ?? (connectedHost ?? "the other Mac"))
            }
        case "lock":
            if let id = obj["id"] as? String, let w = mirrors[id] {
                applyHostLock(w, obj["locked"] as? Bool ?? false)
                Self.learnClaude(obj, mirror: w)
            }
        case "appearance":
            // Light Terminals switched on the host: mirrors paint this Mac's own choice (0.4.385).
            break
        case "pong":
            if let t = num(obj["t"]) {
                let rtt = max(0, Date().timeIntervalSince1970 - Double(t))
                roundTrip = RemoteReconnect.smoothed(roundTrip, rtt)
                pingOutstanding = nil
                considerLAN()
            }
        case "load":
            lastHostLoad = MacLoad(dict: obj)
            controller?.showHostBatteries()
        case "run":
            receiveRun(obj)
        case "talk":
            // The host Claude's last turns, for the mirror's simple view (host 0.4.245+).
            if let id = obj["id"] as? String, let pane = mirrors[id]?.contentPane as? RemoteTerminalPane {
                pane.talk = SimpleTranscript.decode(obj["talk"])
                askPictures(pane.talk)
            }
        case "image":
            // A picture of the host's Claude conversation, asked for below (host 0.4.265+).
            if let b64 = obj["data"] as? String, let key = SimpleImages.shared.add(base64: b64) {
                picturesAsked[key] = nil
                for case let pane as RemoteTerminalPane in mirrors.values.map(\.contentPane)
                where pane.talk.contains(where: { $0.images.contains(key) }) {
                    pane.picturesArrived()
                }
            }
        case "dock-mode":
            controller?.receiveDockMode(obj)
        case "account-names":
            // The host's names of the Claude subscriptions (17.12).
            AccountNames.shared.receive(obj["names"], from: hostPeerID ?? connectedHost ?? "host")
        case "account-limits":
            // What the host knows of the subscriptions' limits (19.12).
            AccountLimits.shared.receive(obj["limits"])
        case "claude-status":
            // Claude's line under a host terminal (host 0.4.200+).
            if let id = obj["id"] as? String, let w = mirrors[id] {
                w.claudeStatus = (obj["status"] as? [String: Any]).flatMap(ClaudeStatus.init(dict:))
            }
        case "memory":
            // What the host's windows take (host 0.4.150+), shown like our own.
            Self.applyMemory(obj, to: mirrors)
        case "title":
            if let id = obj["id"] as? String, let w = mirrors[id],
               let t = obj["title"] as? String {
                w.title = mirrorTitle(t)
            }
        case "output":
            if let id = obj["id"] as? String, mirrors[id] != nil,
               let b64 = obj["data"] as? String, let data = Data(base64Encoded: b64) {
                if pendingFeeds[id] != nil {
                    pendingFeeds[id]!.append(data)
                } else {
                    pendingFeeds[id] = data
                }
                if !feedFlushScheduled {
                    feedFlushScheduled = true
                    DispatchQueue.main.async { [weak self] in self?.flushFeeds() }
                }
            }
        default:
            break
        }
    }

    /// A host terminal runs Claude, or sleeps with it (host 0.4.176, on `lock`
    /// and `jobs`): a note of this Mac may dock to its mirror now. Before,
    /// only the snapshot and hook events said so, and a terminal asleep at
    /// the snapshot stayed "not Claude" here after it woke.
    static func learnClaude(_ obj: [String: Any], mirror w: CanvasWindowView) {
        if obj["claude"] as? Bool == true { w.remoteClaude = true }
        if obj["codex"] as? Bool == true { w.remoteCodex = true }
    }

    private func num(_ v: Any?) -> CGFloat? {
        if let d = v as? Double { return CGFloat(d) }
        if let i = v as? Int { return CGFloat(i) }
        return nil
    }

    private func mirrorTitle(_ t: String) -> String {
        // The host is named by the amber titlebar badge; the title stays the
        // host window's own title.
        t
    }

    private func addMirror(_ info: [String: Any]) {
        guard let controller,
              let id = info["id"] as? String,
              let x = num(info["x"]), let y = num(info["y"]),
              let wd = num(info["w"]), let h = num(info["h"]) else { return }
        let pane = RemoteTerminalPane()
        pane.onInput = { [weak self] data in
            self?.conn?.send(["cmd": "input", "id": id,
                              "data": data.base64EncodedString()])
        }
        if let ver = hostVersion, !UpdateController.version(Self.quotesSince, isNewerThan: ver) {
            pane.onQuote = { [weak self] words in
                self?.conn?.send(["cmd": "reply-quote", "id": id, "text": words])
            }
        }
        pane.onFontChange = { [weak self] change in
            guard let self, let conn = self.conn, self.connectedHost != nil else {
                Toast.shared.show(L("Reconnect to change the size"), kind: .action, duration: 4)
                return
            }
            conn.send(change.request.merging(["cmd": "font-size", "id": id]) { _, new in new })
        }
        let w = CanvasWindowView(id: "mirror-\(id)", kind: .remote, contentPane: pane,
                                 frame: CanvasWindowView.sanitizedFrame(
                                     NSRect(x: x, y: y, width: wd, height: h)))
        hostFrames[id] = w.frame
        w.title = mirrorTitle((info["title"] as? String) ?? "zsh")
        if let jobs = info["jobs"] as? String, !jobs.isEmpty { w.setJobs(RunningJob.list(info["jobsList"]), text: jobs) }
        if info["hooked"] as? Bool == true { w.markHookDriven() }
        // Working or asking right now.
        DispatchQueue.main.async { [weak w] in w?.takeHostAgent(info) }
        if info["claude"] as? Bool == true || info["hooked"] as? Bool == true { w.remoteClaude = true }
        w.remoteCodex = info["codex"] as? Bool == true
        w.hostBadge = connectedHost ?? pendingHost
        pane.onBell = { [weak w] in
            guard let w, !w.isWatched, !w.hookDriven, !w.agentRuns() else { return }
            w.needsAttention = true
        }
        pane.onBurst = { [weak controller] in controller?.armAttentionTick() }
        pane.onUserInput = { [weak w] in
            w?.needsAttention = false
            w?.personSaw()
        }
        controller.attachMirror(w)
        // The host's lock wins; a host without the field (older Qeepl)
        // leaves the lock this Mac remembered.
        if let locked = info["locked"] as? Bool {
            if locked { applyHostLock(w, true) }
        } else if lockedMirrors.contains(w.id) {
            controller.setLocked(w, true)
        }
        w.claudeStatus = (info["status"] as? [String: Any]).flatMap(ClaudeStatus.init(dict:))
        w.loading = LoadingMoment(dict: info["loading"])
        if info["talk"] != nil {
            pane.talk = SimpleTranscript.decode(info["talk"])
            askPictures(pane.talk)
        }
        w.layoutSubtreeIfNeeded()
        pane.applyLook(light: TerminalAppearance.light)
        pane.applyHostGeometry(info)
        if let b64 = info["buffer"] as? String, let data = Data(base64Encoded: b64),
           !data.isEmpty {
            pane.feedSnapshot(data)
            pane.resetAttention()
        }
        mirrors[id] = w
    }

    // MARK: - Browsers, VS Code and canvas text of the host (0.4.140)

    /// Opens or updates the mirror of the host's canvas text (an older host
    /// may still send its browser or VS Code windows: they are skipped).
    private func upsertItem(_ info: [String: Any]) {
        guard let controller, let id = info["id"] as? String, let kind = info["kind"] as? String,
              let x = num(info["x"]), let y = num(info["y"]) else { return }
        if kind == "text" {
            let text = (info["text"] as? String) ?? ""
            if let t = textMirrors[id] {
                t.setText(text)
                t.setFrameOrigin(NSPoint(x: x, y: y))
                t.alphaValue = 1
            } else {
                let t = controller.addTextItem(text: text, at: NSPoint(x: x, y: y), id: "mirror-" + id, edit: false)
                t.isMirror = true
                // Typed or moved here: the host's text changes, every mirror follows.
                t.onChanged = { [weak self, weak t] in
                    guard let self, let t else { return }
                    self.conn?.send(["cmd": "text-set", "id": id, "text": t.text,
                                     "x": Double(t.frame.minX), "y": Double(t.frame.minY)])
                }
                t.onFinished = { [weak self] t in
                    self?.conn?.send(["cmd": "close", "id": id])
                    self?.textMirrors[id] = nil
                    t.removeFromSuperview()
                }
                textMirrors[id] = t
            }
            return
        }
        // Browsers and VS Code of an older Mac are not shown here (gone in 0.4.198).
    }

    // MARK: - Locked mirrors (0.4.62)

    /// Mirrors are rebuilt from every host snapshot, so their lock lives
    /// here by mirror id (support dir), not on the view.
    private var lockedMirrors: Set<String> = {
        guard let data = try? Data(contentsOf: RemoteClient.lockedURL),
              let list = (try? JSONSerialization.jsonObject(with: data)) as? [String] else { return [] }
        return Set(list)
    }()

    private static var lockedURL: URL {
        SessionStore.directory.appendingPathComponent("remote-locked.json")
    }

    /// True while the host's lock is applied to a mirror: not sent back.
    private(set) var applyingHostLock = false

    /// The host locked or unlocked its window: the mirror follows.
    func applyHostLock(_ w: CanvasWindowView, _ locked: Bool) {
        guard w.isLocked != locked, let controller else { return }
        applyingHostLock = true
        controller.setLocked(w, locked)
        applyingHostLock = false
    }

    func mirrorLockChanged(_ w: CanvasWindowView) {
        // Locked here: the host locks its window too, and every other mirror
        // of it follows (0.4.126). The host's own change is not echoed.
        if !applyingHostLock, w.kind == .remote, let conn,
           let id = mirrors.first(where: { $0.value === w })?.key {
            conn.send(["cmd": "lock", "id": id, "locked": w.isLocked])
            Log.info("remote", "\(w.isLocked ? "locked" : "unlocked") terminal \(id.prefix(8)) on \(connectedHost ?? "?")")
        }
        rememberMirrorLock(w)
    }

    /// The lock of a mirror, kept for hosts that do not send theirs.
    func rememberMirrorLock(_ w: CanvasWindowView) {
        let changed = w.isLocked ? lockedMirrors.insert(w.id).inserted : lockedMirrors.remove(w.id) != nil
        guard changed, let data = try? JSONSerialization.data(withJSONObject: lockedMirrors.sorted()) else { return }
        try? data.write(to: Self.lockedURL, options: .atomic)
    }

    private func removeAllMirrors() {
        if !mirrors.isEmpty {
            Log.info("remote", "removing all \(mirrors.count) mirrors: "
                     + mirrors.values.map { "\"\($0.title)\"" }.joined(separator: ", "))
        }
        for (_, w) in mirrors {
            w.removeFromSuperview()
        }
        mirrors = [:]
        for (_, t) in textMirrors { t.removeFromSuperview() }
        textMirrors = [:]
        controller?.mirrorsRemoved()
    }

    // MARK: - Host tokens

    private func loadHosts() {
        guard let data = try? Data(contentsOf: hostsURL),
              let dict = (try? JSONSerialization.jsonObject(with: data)) as? [String: String] else { return }
        hostTokens = dict
    }

    private func saveHosts() {
        guard let data = try? JSONSerialization.data(withJSONObject: hostTokens,
                                                     options: [.prettyPrinted, .sortedKeys]) else { return }
        try? data.write(to: hostsURL, options: .atomic)
    }

    /// This Mac's docking mode changed: the host takes it (0.4.484).
    func dockModeChanged() {
        guard connectedHost != nil else { return }
        conn?.send(["cmd": "dock-mode"].merging(DockMode.wire) { a, _ in a })
    }

}
