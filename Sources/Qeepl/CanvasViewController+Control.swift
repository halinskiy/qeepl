import AppKit
import Network
import SwiftTerm


extension CanvasViewController {
    // MARK: - Control protocol (qeeplctl)

    /// Reads that repeat every few seconds and change nothing (0.4.171): they
    /// were two thirds of the log, which then held only a day and a half.
    /// Waiting on a run polls its status every 2 s (0.4.164): its start and
    /// end are logged by the run itself.
    static let quietCommands: Set<String> = [
        "logs", "remote-run-status", "note-watch", "version", "list", "link-context", "note-get", "load", "input-state",
        "agent-work", "claude-status", "heavy-wait", "world-watch", "world-watch-status",
    ]

    /// Not logged: the quiet reads, and a Claude step's end (its start is).
    static func unloggedRequest(_ cmd: String, _ request: [String: Any]) -> Bool {
        quietCommands.contains(cmd) || (cmd == "agent" && request["event"] as? String == "PostToolUse")
    }

    func handleControl(_ request: [String: Any]) -> [String: Any] {
        let cmd = (request["cmd"] as? String) ?? ""
        if !Self.unloggedRequest(cmd, request) {
            // One line, short values (0.4.160): a whole note's text went into
            // the log with each `note` request, 23.11 a 220 KB meeting.
            let args = request.filter { $0.key != "cmd" && !(cmd == "terminal-input" && $0.key == "text") }
                .map { kv -> String in
                    var v = "\(kv.value)".replacingOccurrences(of: "\n", with: "\u{23CE}")
                    if v.count > 160 { v = String(v.prefix(160)) + "\u{2026} (\(v.utf8.count) bytes)" }
                    return "\(kv.key)=\(v)"
                }.sorted().joined(separator: " ")
            Log.info("ipc", args.isEmpty ? cmd : "\(cmd) \(args)")
        }
        Telemetry.shared.bump("ipc_\(cmd)", group: "ipc")
        if let result = handleAgentControl(request) { return result }
        if let result = handlePlacementControl(request) { return result }
        if let result = handleNoteControl(request) { return result }
        func num(_ key: String) -> CGFloat? {
            if let v = request[key] as? Double { return CGFloat(v) }
            if let v = request[key] as? Int { return CGFloat(v) }
            return nil
        }
        func rect(defaultSize: NSSize) -> NSRect? {
            guard let x = num("x"), let y = num("y") else { return nil }
            return CanvasWindowView.sanitizedFrame(
                NSRect(x: x, y: y,
                       width: num("w") ?? defaultSize.width,
                       height: num("h") ?? defaultSize.height))
        }

        switch cmd {
        case "notifications":
            let notices = NotificationHistory.shared.notices.map { notice -> [String: Any] in
                ["id": notice.id, "windowID": notice.windowID, "title": notice.title,
                 "body": notice.body, "date": ISO8601DateFormatter.shared.string(from: notice.date)]
            }
            return ["ok": true, "notices": notices, "visible": notificationHistory.isOpen]

        case "list":
            let cam = camera()
            let wins = canvasWindows.map { w -> [String: Any] in
                var entry: [String: Any] = [
                    "id": w.id,
                    "type": w.isNoteMirror ? "remote-note" : w.kind.rawValue,
                    "title": w.title,
                    "x": w.frame.minX, "y": w.frame.minY,
                    "w": w.frame.width, "h": w.frame.height,
                    "active": w === activeWindow,
                    "locked": w.isLocked,
                    "agentState": w.agentState.rawValue,
                    "titleLit": w.showsWorking,
                ]
                if let n = w.contentPane as? NotePane { entry["text"] = n.text }
                if w.isNoteMirror, let host = w.hostBadge { entry["host"] = host }
                return entry
            }
            let texts = textItems.map { t -> [String: Any] in
                ["id": t.id, "text": t.text, "x": t.frame.minX, "y": t.frame.minY, "mirror": t.isMirror]
            }
            return ["ok": true, "windows": wins, "texts": texts,
                    "profile": session.activeProfileName,
                    "camera": ["x": cam.center.x, "y": cam.center.y, "zoom": cam.zoom]]

        case "agent":
            // A Claude Code hook in one of our terminals (`qeeplctl agent-hook`).
            guard let id = request["id"] as? String,
                  let w = canvasWindows.first(where: { $0.id == id }) else {
                return ["ok": false, "error": "window not found"]
            }
            // A nested `claude -p` (the terminal's claude delegating work)
            // inherits the window id. Its session is not this terminal's:
            // taking it broke the resume after a restart, and its Stop
            // flagged the window Done mid-turn (0.4.88).
            if let hookPid = request["claude_pid"] as? Int, let pane = w.contentPane as? TerminalPane,
               let own = pane.agentChildPid, own != pid_t(hookPid) {
                return ["ok": true, "ignored": "nested claude"]
            }
            if request["event"] as? String == "SessionEnd", let pane = w.contentPane as? TerminalPane {
                pane.agentEnded(reason: request["reason"] as? String)
            }
            if let session = request["session"] as? String, UUID(uuidString: session) != nil,
               let pane = w.contentPane as? TerminalPane {
                pane.claudeSessionID = request["event"] as? String == "SessionEnd" ? nil : session
            }
            w.applyHookEvent(event: (request["event"] as? String) ?? "",
                             tool: (request["tool"] as? String) ?? "",
                             type: (request["type"] as? String) ?? "",
                             message: request["message"] as? String)
            if let pane = w.contentPane as? TerminalPane {
                if let path = request["transcript"] as? String { pane.claudeTranscript = path }
                if request["event"] as? String == "Stop" {
                    pane.claudeTurns += 1
                    if let last = request["last"] as? String { pane.claudeLastAnswer = last }
                }
            }
            if request["event"] as? String == "SessionEnd", w.claudeStatus != nil {
                w.claudeStatus = nil      // Claude left: no line under the shell
                RemoteBridge.shared.claudeStatusChanged(w)
            }
            if ["Stop", "SessionEnd"].contains(request["event"] as? String ?? "") {
                stopSpinners(of: w.id)
                // Each turn may be held for a spinner again (0.4.159).
                NoteFeed.byTerminal[w.id]?.spinDenials = 0
            }
            return ["ok": true]

        case "claude-status":
            // Claude's status line input from `qeeplctl statusline` (0.4.200).
            guard let id = request["id"] as? String,
                  let w = canvasWindows.first(where: { $0.id == id && !$0.isMirror }) else {
                return ["ok": false, "error": "window not found"]
            }
            if let hookPid = request["claude_pid"] as? Int, let pane = w.contentPane as? TerminalPane,
               let own = pane.agentChildPid, own != pid_t(hookPid) {
                return ["ok": true, "ignored": "nested claude"]
            }
            var numbers = request["status"] as? [String: Any] ?? [:]
            // The limits belong to the subscription, not to this terminal (19.12): what Claude said here is
            // kept for every folder and both Macs, and a Claude that has none yet gets the newest of them.
            var known: [String: Any] = [:]
            if let dir = request["config_dir"] as? String, let account = AccountNames.shared.account(of: dir) {
                if request["limits"] as? String == "own" {
                    AccountLimits.shared.heard(numbers, account: account)
                } else {
                    known = AccountLimits.shared.numbers(of: account)
                    numbers.merge(known) { $1 }
                }
            }
            let status = ClaudeStatus(dict: numbers)
            if status != w.claudeStatus {
                w.claudeStatus = status
                RemoteBridge.shared.claudeStatusChanged(w)
            }
            // The colors of "ctx 63%", "5h 63%" and "wk 63%" in the line Claude is about to draw.
            var inks: [String: [Int]] = [:]
            for (label, percent) in [("ctx", status?.context), ("5h", status?.fiveHour), ("wk", status?.week)] {
                guard let ink = percent.flatMap(Palette.usageInk) else { continue }
                let (r, g, b) = TerminalThemeColors.bytes(ink.dark)
                inks[label] = [Int(r), Int(g), Int(b)]
            }
            var reply: [String: Any] = ["ok": true]
            if !inks.isEmpty { reply["inks"] = inks }
            if !known.isEmpty { reply["limits"] = known }
            // The subscription by its account, as the presets call it (17.12).
            if let dir = request["config_dir"] as? String, let name = AccountNames.shared.name(ofFolder: dir) {
                reply["profile"] = name
            }
            return reply

        case "link":
            // Link two neighbouring Claude terminals, or with "off" unlink one.
            guard let a = request["id"] as? String else { return ["ok": false, "error": "id is required"] }
            if (request["off"] as? Bool) == true {
                allLinks.filter { $0.has(a) }.forEach(undock)
                return ["ok": true]
            }
            guard let b = request["to"] as? String else { return ["ok": false, "error": "to is required"] }
            guard linkCandidateSeam(a, b) != nil else {
                return ["ok": false, "error": "two Claude terminals, or a Claude terminal and a note, side by side, on the same Mac"]
            }
            // Mirrors dock on the Mac they come from (0.4.126).
            dock(a, b)
            return ["ok": true]

        case "links":
            return ["ok": true, "links": links.map { ["a": $0.a, "b": $0.b] },
                    "remote": remoteLinks.map { ["a": $0.a, "b": $0.b] }]

        case "note-hook":
            return handleNoteHook(request)

        case "agy-hook":
            return handleAgyHook(request)

        case "note-watch":
            return handleNoteWatch(request)

        case "link-context":
            guard let id = request["id"] as? String else { return ["ok": false, "error": "id is required"] }
            return ["ok": true, "context": linkContext(for: id, rewake: (request["rewake"] as? Bool) == true,
                                                          prompt: request["prompt"] as? String) as Any]

        case "partner-read":
            guard let id = request["id"] as? String else { return ["ok": false, "error": "id is required"] }
            let reply = partnerRead(for: id, messages: (request["messages"] as? Int) ?? 12, to: request["to"] as? String)
            errandsObserved(caller: id, reply: reply)
            return reply

        case "partner-wait":
            return partnerWaitReply(request)

        case "partner-say":
            guard let id = request["id"] as? String else { return ["ok": false, "error": "id is required"] }
            return partnerSay(from: id, text: (request["text"] as? String) ?? "", to: request["to"] as? String)

        case "install-hooks":
            do {
                let dirs = try ClaudeHooks.install()
                return ["ok": true, "dirs": dirs.map(\.path),
                        "note": "hooks in \(dirs.map { $0.appendingPathComponent("settings.json").path }.joined(separator: ", ")); new Claude sessions report their state"]
            } catch {
                return ["ok": false, "error": error.localizedDescription]
            }

        case "term", "new-terminal":
            let focus = (request["focus"] as? Bool) ?? true
            let w = addTerminal(cwd: request["cwd"] as? String,
                                command: request["command"] as? String,
                                title: request["title"] as? String,
                                frame: rect(defaultSize: PaneKind.terminal.defaultSize),
                                focus: focus)
            return ["ok": true, "id": w.id]

        case "browser", "new-browser", "vscode", "new-vscode", "navigate":
            // Removed in 0.4.198: pages go to the person's own browser.
            return ["ok": false, "error": "Qeepl has no browser or VS Code windows any more (0.4.198); open pages in the browser instead"]

        case "text":
            // Canvas text (tool T) at a world point (0.4.140, `rpc`).
            guard let text = request["text"] as? String, !text.isEmpty else { return ["ok": false, "error": "text required"] }
            let c = camera().center
            let x = (request["x"] as? Double).map { CGFloat($0) } ?? c.x
            let y = (request["y"] as? Double).map { CGFloat($0) } ?? c.y
            let t = addTextItem(text: text, at: NSPoint(x: x.rounded(), y: y.rounded()), edit: false)
            t.onChanged?()
            return ["ok": true, "id": t.id]

        case "close":
            guard let id = request["id"] as? String,
                  let w = canvasWindows.first(where: { $0.id == id }) else {
                return ["ok": false, "error": "window not found"]
            }
            closeWindow(w)
            return ["ok": true]

        case "focus":
            guard let id = request["id"] as? String,
                  let w = canvasWindows.first(where: { $0.id == id }) else {
                return ["ok": false, "error": "window not found"]
            }
            flyToWindow(w)
            return ["ok": true]

        case "goto":
            guard let x = num("x"), let y = num("y") else {
                return ["ok": false, "error": "x and y required"]
            }
            animator.fly(toCenter: CGPoint(x: x, y: y), zoom: num("zoom") ?? camera().zoom)
            return ["ok": true]

        case "zoom":
            guard let z = num("level") ?? num("zoom") else {
                return ["ok": false, "error": "level required"]
            }
            animateZoom(to: z)
            return ["ok": true]

        case "fit":
            overview()
            return ["ok": true]

        case "title":
            guard let id = request["id"] as? String,
                  let title = request["title"] as? String,
                  let w = canvasWindows.first(where: { $0.id == id }) else {
                return ["ok": false, "error": "window not found"]
            }
            w.title = title
            return ["ok": true]

        case "note", "new-note":
            // `note` with an id reads that note (0.4.97): an agent asking for
            // a note by id used to get a new empty one that took the focus.
            if let refused = undockedNote("note", request) { return refused }
            if let id = request["id"] as? String {
                guard let w = canvasWindows.first(where: { $0.id == id || $0.id.hasPrefix(id) }),
                      w.kind == .note, let pane = w.contentPane as? NotePane else {
                    return ["ok": false, "error": "note not found"]
                }
                if w.isNoteMirror {
                    return ["ok": true, "id": w.id, "title": w.title, "text": pane.text,
                            "tasks": Self.taskList(pane.text), "remote": true, "host": w.hostBadge ?? "",
                            "shared": pane.remote?.shareURL ?? NSNull()]
                }
                return ["ok": true, "id": w.id, "title": w.title, "text": pane.text,
                        "tasks": Self.taskList(pane.text, note: w.id),
                        "shared": NoteShare.shared.url(for: w.id)?.absoluteString ?? NSNull()]
            }
            if let docked = dockedNoteInstead(of: request) { return docked }
            // An agent never takes the focus from a person picking from the
            // note archive: losing focus cancels the picker.
            let focus = notePicker.isOpen ? false : ((request["focus"] as? Bool) ?? true)
            // Agents' tasks come with comment fields under them (0.4.99).
            let raw = (request["text"] as? String) ?? ""
            let fielded = (request["fields"] as? Bool) == false ? raw : NoteText.ensureFields(raw)
            // In Qeepl's order from the start (22.11).
            let text = NoteText.enforceLayout(fielded, doneAt: { _ in nil })
            let w = addNote(text: text,
                            title: request["title"] as? String,
                            frame: rect(defaultSize: PaneKind.note.defaultSize),
                            focus: focus, agent: true)
            if !text.isEmpty {
                let writer = noteWriter(request)
                NoteJournal.shared.snapshot(w.id, text, source: "create:\(writer)")
                NoteJournal.shared.setBase(note: w.id, writer: writer, text: text)
            }
            // Made from a Qeepl terminal, it is docked to it at once: the
            // agent works only in notes docked to its terminal (`undockedNote`).
            let fromTerminal = callerWindowID(request).map { t in canvasWindows.contains { $0.id == t && $0.kind == .terminal } } ?? false
            if (request["dock"] as? Bool) == true || fromTerminal {
                return dockNewNote(w, request: request).merging(["ok": true, "id": w.id]) { $1 }
            }
            return ["ok": true, "id": w.id]

        case "note-archive":
            return noteArchiveReply(includeText: (request["text"] as? Bool) == true)

        case "note-restore":
            guard let id = request["id"] as? String,
                  let note = allArchivedNotes.first(where: { $0.id == id }) else {
                return ["ok": false, "error": "archived note not found"]
            }
            if note.peer != nil {
                guard let w = noteSync.restorePeerArchived(note, frame: rect(defaultSize: PaneKind.note.defaultSize),
                                                           focus: (request["focus"] as? Bool) ?? false) else {
                    return ["ok": false, "error": "archived note not found"]
                }
                return ["ok": true, "id": w.id]
            }
            let w = restoreArchivedNote(note, frame: rect(defaultSize: PaneKind.note.defaultSize),
                                        focus: (request["focus"] as? Bool) ?? false)
            return ["ok": true, "id": w.id]

        case "load":
            return loadReply()

        case "heavy-wait":
            return heavyWaitReply(request)

        case "remote-run":
            return remoteRunReply(request)

        case "remote-run-status":
            return remoteRunStatusReply(request)
        case "terminal-presets", "terminal-preset":
            return terminalPresetsReply(request)

        case "profiles":
            let active = session.activeProfileID
            return ["ok": true,
                    "active": session.activeProfileName,
                    "profiles": session.profiles.map {
                        ["id": $0.id, "name": $0.name, "active": $0.id == active]
                    }]

        case let c where !Licensing.pro && ["profile-switch", "profile-new", "profile-rename", "profile-delete"].contains(c):
            return ["ok": false, "error": Licensing.proOnly(.profiles)]

        case "profile-switch":
            guard let query = request["profile"] as? String,
                  let p = session.profile(matching: query) else {
                return ["ok": false, "error": "profile not found"]
            }
            if p.id != session.activeProfileID { switchProfile(to: p.id) }
            return ["ok": true, "active": session.activeProfileName]

        case "profile-new":
            guard let name = request["name"] as? String, !name.isEmpty else {
                return ["ok": false, "error": "name required"]
            }
            createProfile(named: name)
            return ["ok": true, "active": session.activeProfileName]

        case "remote-status":
            var status: [String: Any] = [
                "allowed": RemoteBridge.shared.enabled,
                "hosting": RemoteBridge.shared.hasSubscribers,
                "discovered": RemoteClient.shared.discovered.map(\.name),
            ]
            if let host = RemoteClient.shared.connectedHost { status["connected"] = host }
            if let auto = RemoteClient.shared.autoConnectHost { status["auto"] = auto }
            if !RemoteClient.shared.routes.isEmpty { status["routes"] = RemoteClient.shared.routes }
            if RemoteClient.shared.connectedHost != nil {
                status["route"] = RemoteClient.shared.onLocalNetwork ? "local network" : "saved route"
                if let rtt = RemoteClient.shared.roundTrip { status["roundTripMs"] = Int(rtt * 1000) }
            }
            return status.merging(["ok": true]) { a, _ in a }

        case let c where !Licensing.pro && ["remote-allow", "remote-connect"].contains(c):
            return ["ok": false, "error": Licensing.proOnly(.macs)]

        case "remote-allow":
            let on = (request["on"] as? Bool) ?? true
            RemoteBridge.shared.enabled = on
            return ["ok": true, "allowed": on]

        case "remote-connect":
            guard let target = request["host"] as? String else {
                return ["ok": false, "error": "host required"]
            }
            if let endpoint = RemoteClient.shared.endpoint(for: target) {
                RemoteClient.shared.connect(to: endpoint, name: target)
                return ["ok": true, "note": "connecting to \(target); approve on that Mac if asked"]
            }
            // host:port fallback for direct connections and tests.
            let parts = target.split(separator: ":")
            if parts.count == 2, let port = NWEndpoint.Port(String(parts[1])) {
                let endpoint = NWEndpoint.hostPort(host: NWEndpoint.Host(String(parts[0])), port: port)
                RemoteClient.shared.connect(to: endpoint, name: target)
                return ["ok": true, "note": "connecting to \(target)"]
            }
            return ["ok": false, "error": "no such host on this network (qeeplctl remote-status lists them)"]

        case "remote-disconnect":
            RemoteClient.shared.disconnectAndForget()
            return ["ok": true]

        case "version":
            return ["ok": true,
                    "version": AppDelegate.versionString,
                    "build": AppDelegate.buildString]

        case "logs":
            let n = (request["lines"] as? Int) ?? 100
            return ["ok": true, "lines": Log.tail(n)]

        case "update":
            guard UpdateController.shared.checkNow() else {
                return ["ok": false, "error": "updater is not running (dev build without a feed)"]
            }
            return ["ok": true, "note": "update check started; follow `qeeplctl logs`"]

        case "update-install":
            guard UpdateController.shared.installFromAgent() else {
                return ["ok": false, "error": "no staged update; run update first"]
            }
            return ["ok": true, "note": "installing staged update; saved sessions resume after restart"]

        case "request-file-access":
            // Provokes the per-folder TCC prompts ON THIS MAC (they must be
            // clicked there, or Full Disk Access ends them for good). Useful
            // remotely: trigger the prompts, approve once via Screen Sharing.
            AppDelegate.touchProtectedFolders()
            return ["ok": true,
                    "note": "folder prompts triggered on that Mac; approve them there once, or add Qeepl to Full Disk Access to stop them forever"]

        case "bench-pan" where DevBench.enabled:
            benchResult = nil
            bench.runPan(seconds: Double(num("seconds") ?? 8), speed: num("speed") ?? 14,
                         hz: Double(num("hz") ?? 97)) { [weak self] r in self?.benchResult = r }
            return ["ok": true]

        case "bench-pinch" where DevBench.enabled:
            // A pinch as the trackpad sends it: 120 steps a second around
            // the screen's center, from lo to hi and back, `rounds` times.
            let lo = num("lo") ?? 0.6, hi = num("hi") ?? 1.0, rounds = Int(num("rounds") ?? 3)
            let steps = 60
            var plan: [CGFloat] = []
            for _ in 0..<rounds {
                plan += (0...steps).map { lo * pow(hi / lo, CGFloat($0) / CGFloat(steps)) }
                plan += (0...steps).map { hi * pow(lo / hi, CGFloat($0) / CGFloat(steps)) }
            }
            let center = view.convert(NSPoint(x: view.bounds.midX, y: view.bounds.midY), to: nil)
            var i = 0
            Timer.scheduledTimer(withTimeInterval: 1.0 / 120, repeats: true) { [weak self] t in
                MainActor.assumeIsolated {
                    guard let self, i < plan.count else { t.invalidate(); return }
                    self.zoomCamera(to: plan[i], atWindowPoint: center)
                    i += 1
                }
            }
            return ["ok": true, "steps": plan.count]

        case "bench-pictures" where DevBench.enabled:
            // The windows as they show while the camera moves, with the camera
            // still: a screenshot now and one at rest compare pixel by pixel.
            let seconds = Double(num("seconds") ?? 3)
            motionStarted()
            let shown = canvasWindows.filter { $0.motionStill != nil }.count
            DispatchQueue.main.asyncAfter(deadline: .now() + seconds) { [weak self] in self?.motionRested() }
            return ["ok": true, "pictures": shown, "scale": motionScale]

        case "bench-minimap-hover" where DevBench.enabled:
            // The minimap's hover without a pointer, for two screenshots of
            // it: the panel must stay in the same pixels.
            let on = request["on"] as? Bool ?? true
            minimap.setHover(on)
            minimap.bump()
            return ["ok": true, "hovered": minimap.hovered, "frame": NSStringFromRect(minimap.frame)]

        case "bench-reply" where DevBench.enabled:
            // Reply on a Claude window without a pointer: `text` puts the
            // quote over Claude's box as the card's Reply does, `enter` is the
            // person's Return (the words typed before it go in with
            // terminal-input), `drop` is Esc.
            guard let id = request["id"] as? String,
                  let pane = canvasWindows.first(where: { $0.id == id })?.contentPane as? TerminalPane,
                  let simple = pane.simple else { return ["ok": false, "error": "no Claude window with this id"] }
            if let text = request["text"] as? String { simple.reply(quoting: text) }
            if request["drop"] as? Bool == true { pane.send(source: pane.terminal, data: [0x1B][...]) }
            if request["enter"] as? Bool == true { pane.send(source: pane.terminal, data: [0x0D][...]) }
            return ["ok": true, "simple": simple.state]

        case "bench-toast" where DevBench.enabled:
            // A toast for screenshots without a pointer: `text`, `kind`,
            // `progress` (0...1), `button` (its title), `seconds` (nil keeps
            // it), `hide`.
            if request["hide"] as? Bool == true {
                Toast.shared.hide()
            } else {
                let kind = (request["kind"] as? String).flatMap(ToastKind.init(rawValue:)) ?? .info
                let button = (request["button"] as? String).map { ToastButton(title: $0) {} }
                Toast.shared.show(request["text"] as? String ?? "Docked to the note", kind: kind,
                                  duration: request["seconds"] as? Double, progress: request["progress"] as? Double,
                                  button: button)
            }
            let bar = Toast.shared.bar
            return ["ok": true, "shown": Toast.shared.isShown, "frame": NSStringFromRect(bar?.frame ?? .zero),
                    "words": bar?.words.map(\.stringValue) ?? []]

        case "bench-settings" where DevBench.enabled:
            // Settings for screenshots without a pointer: `open` a page (its
            // path from the root), `push` one deeper, go `back` a step or to
            // an index, `close`; `animate: false` jumps.
            let panel = settingsPanel
            let animated = request["animate"] as? Bool ?? true
            if request["close"] as? Bool == true {
                panel.close(animated: animated)
            } else if let name = request["open"] as? String, let page = SettingsPage(name: name) {
                showSettings(page, animated: animated)
            } else if let name = request["push"] as? String, let page = SettingsPage(name: name) {
                if !panel.isOpen { showSettings(animated: animated) }
                panel.push(page, animated: animated)
            } else if let to = request["back"] as? Int {
                panel.back(to: to, animated: animated)
            } else if request["back"] as? Bool == true {
                panel.back()
            } else if request["presetsForTest"] as? Bool == true {
                return ["ok": true, "presets": panel.presets.rows.map(\.name)]
            }
            // The rows of the top page where a real click lands: screen points,
            // the origin at the top left, as CGEvent takes them.
            var rows: [String: String] = [:]
            if let card = panel.cards.last, let window = view.window {
                for row in card.pageView?.rows ?? [] {
                    rows[row.title] = NSStringFromRect(Self.quartzRect(row.convert(row.bounds, to: nil), in: window))
                }
            }
            return ["ok": true, "open": panel.isOpen, "pages": panel.pages.map(\.name),
                    "frame": NSStringFromRect(panel.frame), "window": view.window?.windowNumber ?? 0, "rows": rows]

        case "bench-mouse" where DevBench.enabled:
            // A press, moves and a release through the app's own event queue,
            // as the mouse sends them (screen points, top-left origin): the
            // press goes through NSApp.sendEvent and the canvas's monitors,
            // the moves and the release wait for the tracking that follows.
            // `holdUp` keeps the button down that long first, for a frame.
            guard let window = view.window, let down = request["down"] as? [Double], down.count == 2 else {
                return ["ok": false, "error": "down [x, y] required"]
            }
            let top = NSScreen.screens.first?.frame.maxY ?? 0
            func point(_ q: [Double]) -> NSPoint { window.convertPoint(fromScreen: NSPoint(x: q[0], y: Double(top) - q[1])) }
            func event(_ type: NSEvent.EventType, _ q: [Double]) -> NSEvent? {
                NSEvent.mouseEvent(with: type, location: point(q), modifierFlags: [], timestamp: ProcessInfo.processInfo.systemUptime,
                                   windowNumber: window.windowNumber, context: nil, eventNumber: 0, clickCount: 1, pressure: 1)
            }
            let moves = request["drag"] as? [[Double]] ?? []
            let up = request["up"] as? [Double] ?? moves.last ?? down
            for m in moves { if let e = event(.leftMouseDragged, m) { NSApp.postEvent(e, atStart: false) } }
            let hold = request["holdUp"] as? Double ?? 0
            if hold > 0 {
                let timer = Timer(timeInterval: hold, repeats: false) { _ in
                    MainActor.assumeIsolated { if let e = event(.leftMouseUp, up) { NSApp.postEvent(e, atStart: false) } }
                }
                RunLoop.main.add(timer, forMode: .common)
            } else if let e = event(.leftMouseUp, up) {
                NSApp.postEvent(e, atStart: false)
            }
            if request["button"] as? String == "right" {
                // A right click: the card at the pointer, then `bench-card`.
                for type in [NSEvent.EventType.rightMouseDown, .rightMouseUp] { if let e = event(type, down) { NSApp.sendEvent(e) } }
                return ["ok": true, "card": CardMenu.current?.rows.map(\.item.title) ?? []]
            }
            if let e = event(.leftMouseDown, down) { NSApp.sendEvent(e) }
            return ["ok": true, "keyboard": String(describing: type(of: window.firstResponder as Any))]

        case "bench-hover" where DevBench.enabled:
            // Moves over a window's header through the app's own queue, one
            // every `every` seconds, then `{read}` gives the cursor after each
            // move and who set every cursor on the way (`CursorTrace`).
            if request["read"] as? Bool == true {
                CursorTrace.on = false
                return ["ok": true, "after": benchHoverSeen, "sets": CursorTrace.sets]
            }
            guard let window = view.window else { return ["ok": false, "error": "no window"] }
            // A straight path `from` → `to` (window points), or across a window's header.
            var path: (NSPoint, NSPoint)
            if let a = request["from"] as? [Double], let b = request["to"] as? [Double], a.count == 2, b.count == 2 {
                path = (NSPoint(x: a[0], y: a[1]), NSPoint(x: b[0], y: b[1]))
            } else if let id = request["id"] as? String, let w = canvasWindows.first(where: { $0.id == id }) {
                let bar = w.headerInWindow
                path = (NSPoint(x: bar.minX + bar.width * 0.1, y: bar.midY), NSPoint(x: bar.maxX - bar.width * 0.1, y: bar.midY))
            } else {
                return ["ok": false, "error": "id, or from and to, required"]
            }
            if request["open"] as? String == "whats-new" { showWhatsNew() }
            let steps = request["steps"] as? Int ?? 80
            let every = request["every"] as? Double ?? 0.03
            // `responder`: the keyboard in another window first, as when the
            // person typed there (macOS 26 sends moves to the first responder).
            if let other = request["responder"] as? String, let r = canvasWindows.first(where: { $0.id == other }) {
                window.makeFirstResponder(r.focusTarget)
            }
            CursorTrace.install()
            CursorTrace.sets = []
            CursorTrace.on = true
            benchHoverSeen = []
            for i in 0..<steps {
                let f = CGFloat(i) / CGFloat(max(1, steps - 1))
                let p = NSPoint(x: path.0.x + (path.1.x - path.0.x) * f, y: path.0.y + (path.1.y - path.0.y) * f)
                let timer = Timer(timeInterval: every * Double(i + 1), repeats: false) { _ in
                    MainActor.assumeIsolated {
                        guard let e = NSEvent.mouseEvent(with: .mouseMoved, location: p, modifierFlags: [],
                                                         timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: window.windowNumber,
                                                         context: nil, eventNumber: 0, clickCount: 0, pressure: 0) else { return }
                        NSApp.postEvent(e, atStart: false)
                        DispatchQueue.main.async { self.benchHoverSeen.append(CursorTrace.name(NSCursor.current)) }
                    }
                }
                RunLoop.main.add(timer, forMode: .common)
            }
            if request["rebuild"] as? Bool == true {
                // After the last move: the cursor rects built again, as any
                // view with rects that moves makes AppKit do.
                let timer = Timer(timeInterval: every * Double(steps + 3), repeats: false) { _ in
                    MainActor.assumeIsolated {
                        CursorTrace.sets.append("-- rebuild --")
                        for w in self.canvasWindows { window.invalidateCursorRects(for: w) }
                        if let content = window.contentView { window.invalidateCursorRects(for: content) }
                        DispatchQueue.main.asyncAfter(deadline: .now() + 0.3) { self.benchHoverSeen.append("after-rebuild:" + CursorTrace.name(NSCursor.current)) }
                    }
                }
                RunLoop.main.add(timer, forMode: .common)
            }
            let close = whatsNewPanel.isHidden ? NSRect.zero : whatsNewPanel.close.convert(whatsNewPanel.close.bounds, to: nil)
            return ["ok": true, "from": [path.0.x, path.0.y], "to": [path.1.x, path.1.y], "zoom": seenZoom,
                    "whatsNewClose": [close.minX, close.minY, close.width, close.height],
                    "keyboard": String(describing: type(of: window.firstResponder as Any))]

        case "bench-hit" where DevBench.enabled:
            // What the canvas finds under a window point: the views from the hit
            // up, and the cursor it would show there.
            guard let x = request["x"] as? Double, let y = request["y"] as? Double,
                  let content = view.window?.contentView else { return ["ok": false, "error": "x and y required"] }
            let p = NSPoint(x: x, y: y)
            var chain: [String] = []
            var v = content.hitTest(content.superview?.convert(p, from: nil) ?? p)
            while let c = v, chain.count < 14 { chain.append(String(describing: type(of: c))); v = c.superview }
            return ["ok": true, "chain": chain,
                    "cursor": CursorTrace.name(canvasGripCursor(atWindowPoint: p) ?? contentCursor(atWindowPoint: p))]

        case "bench-freeze" where DevBench.enabled:
            // A locked terminal frozen now, as the job watch does after five
            // quiet minutes; `wake` then starts its program again.
            guard let id = request["id"] as? String, let w = canvasWindows.first(where: { $0.id == id }),
                  let pane = w.contentPane as? TerminalPane else { return ["ok": false, "error": "terminal id required"] }
            w.isLocked = true
            persistScrollbacks()
            pane.unload()
            windowMetadataChanged()
            return ["ok": true, "frozen": pane.isFrozen, "command": pane.frozenCommand ?? ""]

        case "bench-key" where DevBench.enabled:
            // A key with modifiers as the keyboard sends it, through the app's
            // monitors, the window and the menu; then whether anything got copied.
            guard let window = view.window, let chars = request["key"] as? String else { return ["ok": false, "error": "key required"] }
            var mods: NSEvent.ModifierFlags = []
            for m in request["mods"] as? [String] ?? [] {
                switch m { case "cmd": mods.insert(.command); case "shift": mods.insert(.shift)
                case "ctrl": mods.insert(.control); case "alt": mods.insert(.option); default: break }
            }
            let before = CopyTarget.pasteboard.changeCount
            for type in [NSEvent.EventType.keyDown, .keyUp] {
                guard let e = NSEvent.keyEvent(with: type, location: .zero, modifierFlags: mods,
                                               timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: window.windowNumber,
                                               context: nil, characters: chars, charactersIgnoringModifiers: chars,
                                               isARepeat: false, keyCode: UInt16(request["code"] as? Int ?? 0)) else { continue }
                NSApp.sendEvent(e)
            }
            let copied = CopyTarget.pasteboard.changeCount != before
            return ["ok": true, "copied": copied, "words": copied ? CopyTarget.pasteboard.string(forType: .string) ?? "" : "",
                    "keyWindow": NSApp.keyWindow === window]

        case "bench-card" where DevBench.enabled:
            // The card at the pointer: its rows, `choose` one by its title.
            guard let card = CardMenu.current else { return ["ok": false, "error": "no card"] }
            let titles = card.rows.map(\.item.title)
            if let title = request["choose"] as? String {
                guard let row = card.rows.first(where: { $0.item.title == title }) else { return ["ok": false, "error": "no row \(title)", "rows": titles] }
                row.onClick?()
            }
            return ["ok": true, "rows": titles]

        case "bench-where" where DevBench.enabled:
            // Where words of a simple view stand on the screen (top-left
            // origin), for a real drag over them; `select` reads back the
            // selection, `firstResponder` who holds the keyboard.
            guard let window = view.window, let words = request["text"] as? String else { return ["ok": false, "error": "text required"] }
            func texts(in v: NSView) -> [SimpleTextView] {
                v.subviews.flatMap { s -> [SimpleTextView] in
                    if let t = s as? SimpleTextView, !t.isHiddenOrHasHiddenAncestor { return [t] }
                    return texts(in: s)
                }
            }
            for text in canvasWindows.flatMap({ texts(in: $0) }) {
                // `last` picks the last place the words stand (a prompt quoted in the answer).
                let range = (text.string as NSString).range(of: words, options: request["last"] as? Bool == true ? .backwards : [])
                guard range.location != NSNotFound, let lm = text.layoutManager, let tc = text.textContainer else { continue }
                let glyphs = lm.glyphRange(forCharacterRange: range, actualCharacterRange: nil)
                let first = lm.boundingRect(forGlyphRange: NSRange(location: glyphs.location, length: 1), in: tc)
                let last = lm.boundingRect(forGlyphRange: NSRange(location: NSMaxRange(glyphs) - 1, length: 1), in: tc)
                let o = text.textContainerOrigin
                let from = Self.quartzRect(text.convert(first.offsetBy(dx: o.x, dy: o.y), to: nil), in: window)
                let to = Self.quartzRect(text.convert(last.offsetBy(dx: o.x, dy: o.y), to: nil), in: window)
                let picked = text.selectedRanges.map(\.rangeValue).filter { $0.length > 0 }
                    .map { (text.string as NSString).substring(with: $0) }.joined(separator: "\n")
                return ["ok": true, "from": NSStringFromRect(from), "to": NSStringFromRect(to), "selected": picked,
                        "keyboard": window.firstResponder === text ? "text" : String(describing: type(of: window.firstResponder as Any)),
                        "window": window.windowNumber]
            }
            return ["ok": false, "error": "no simple view shows these words"]

        case "bench-picture" where DevBench.enabled:
            // Copy Image for screenshots without a pointer, on the first
            // picture tile in sight: `tile-menu` (the card on the tile), `open`,
            // `menu` (the card on the open picture), `copy` (⌘C there), `close`.
            func tiles(in v: NSView) -> [PictureTileView] {
                v.subviews.flatMap { s -> [PictureTileView] in
                    if let t = s as? PictureTileView, !t.isHiddenOrHasHiddenAncestor { return [t] }
                    return tiles(in: s)
                }
            }
            guard let window = view.window, let tile = canvasWindows.lazy.flatMap({ tiles(in: $0) }).first else {
                return ["ok": false, "error": "no picture tile in sight"]
            }
            let center = tile.convert(NSPoint(x: tile.bounds.midX, y: tile.bounds.midY), to: nil)
            switch request["step"] as? String ?? "open" {
            case "tile-menu":
                if let e = NSEvent.mouseEvent(with: .rightMouseDown, location: center, modifierFlags: [], timestamp: 0,
                                              windowNumber: window.windowNumber, context: nil, eventNumber: 0, clickCount: 1, pressure: 1) {
                    tile.rightMouseDown(with: e)
                }
            case "open": tile.onOpen?(tile)
            case "menu":
                if let box = ImageLightbox.current { box.showCard(at: NSPoint(x: box.pictureFrame.midX, y: box.pictureFrame.midY)) }
            case "copy": ImageLightbox.current?.copyPicture()
            case "close":
                CardMenu.current?.close()
                ImageLightbox.current?.close()
            default: return ["ok": false, "error": "step: tile-menu, open, menu, copy, close"]
            }
            return ["ok": true, "window": window.windowNumber, "open": ImageLightbox.current != nil,
                    "card": CardMenu.current != nil, "tile": NSStringFromRect(tile.convert(tile.bounds, to: nil))]

        case "bench-window-place" where DevBench.enabled:
            // Before `bench-window-picture`: `level` "desktop" puts the canvas
            // window right over the wallpaper, under every other window, so its
            // blur shows the wallpaper alone and the copy stays out of the
            // person's way; "normal" puts it back. `deck` false hides the poll
            // cards, `minimap` true shows the map as a camera move would.
            guard let window = view.window else { return ["ok": false, "error": "no window"] }
            switch request["level"] as? String {
            case "desktop":
                NSApp.unhideWithoutActivation()
                window.level = NSWindow.Level(rawValue: Int(CGWindowLevelForKey(.desktopIconWindow)) + 1)
                window.orderFront(nil)
            case "normal":
                window.level = .normal
            default: break
            }
            if let deck = request["deck"] as? Bool { askDeck.isHidden = !deck }
            if request["minimap"] as? Bool == true { minimap.bump() }
            return ["ok": true, "level": window.level.rawValue]

        case "bench-window-picture" where DevBench.enabled:
            // The canvas window as a PNG at `path`, for pictures of a test copy
            // on a Mac where Qeepl has no Screen Recording right (screencapture
            // gets nothing then). `window`: WindowServer's own picture of this
            // window, blur behind it included; `view`: the window's views drawn
            // again (no blur behind).
            guard let window = view.window, let path = request["path"] as? String else {
                return ["ok": false, "error": "path is required"]
            }
            let png: Data?
            if request["mode"] as? String == "view", let content = window.contentView,
               let rep = content.bitmapImageRepForCachingDisplay(in: content.bounds) {
                content.cacheDisplay(in: content.bounds, to: rep)
                png = rep.representation(using: .png, properties: [:])
            } else {
                // Gone from the SDK, still in CoreGraphics: found by name.
                typealias Capture = @convention(c) (CGRect, UInt32, UInt32, UInt32) -> Unmanaged<CGImage>?
                guard let symbol = dlsym(UnsafeMutableRawPointer(bitPattern: -2), "CGWindowListCreateImage") else {
                    return ["ok": false, "error": "CGWindowListCreateImage is not there"]
                }
                let capture = unsafeBitCast(symbol, to: Capture.self)
                // Alone, the window's blur is a flat grey; `below` takes it with
                // what lies under it (the wallpaper once `bench-window-place`
                // put it there), as the screen shows it.
                let below = request["below"] as? Bool == true
                let screenHeight = NSScreen.screens.first?.frame.height ?? window.frame.maxY
                let rect = below ? CGRect(x: window.frame.minX, y: screenHeight - window.frame.maxY,
                                          width: window.frame.width, height: window.frame.height) : .null
                // .optionOnScreenBelowWindow | .optionIncludingWindow, .bestResolution
                let options: UInt32 = below ? (1 << 2 | 1 << 3) : 1 << 3
                guard let image = capture(rect, options, UInt32(window.windowNumber), 1 << 3)?.takeRetainedValue() else {
                    return ["ok": false, "error": "no picture of the window"]
                }
                png = NSBitmapImageRep(cgImage: image).representation(using: .png, properties: [:])
            }
            guard let png, (try? png.write(to: URL(fileURLWithPath: path))) != nil else {
                return ["ok": false, "error": "could not write \(path)"]
            }
            return ["ok": true, "path": path, "bytes": png.count]

        case "bench-box-pictures" where DevBench.enabled:
            // The pictures of the "[Image #N]" in a terminal's Claude box, and
            // with `open` the one of that number opened as a click on its tag would.
            guard let id = request["id"] as? String, let win = canvasWindows.first(where: { $0.id == id }),
                  let term = (win.contentPane as? TerminalPane)?.terminal as? PaneTerminalView,
                  let sel = term.inputSelection else { return ["ok": false, "error": "no Claude box in that window"] }
            let all = sel.boxPictures()
            if let n = request["open"] as? Int, let tag = sel.pictureTags().first(where: { $0.n == n }) {
                sel.openPicture(n, from: tag.rect)
            }
            return ["ok": true, "pictures": all.map { ["n": $0.n, "key": $0.key ?? "", "file": term.claudeFileTags[$0.n] != nil] },
                    "open": ImageLightbox.current != nil]

        case "bench-result" where DevBench.enabled:
            return benchResult ?? ["ok": false, "error": "running"]

        case "telegram-setup" where !Licensing.pro:
            return ["ok": false, "error": Licensing.proOnly(.bot)]

        case "license":
            return Licensing.shared.status()

        case "license-set":
            // A license token the worker signed for this Mac.
            guard let token = request["license"] as? String else { return ["ok": false, "error": "license (the token) is required"] }
            do { try Licensing.shared.install(token: token) } catch {
                return Licensing.shared.status().merging(["ok": false, "error": error.localizedDescription]) { _, b in b }
            }
            return Licensing.shared.status()

        case "license-remove":
            Licensing.shared.removeLicense()
            return Licensing.shared.status()

        case "admin-act-as":
            // An admin Mac sees Qeepl as Free, Trial or Pro; nothing leaves the Mac.
            guard Licensing.shared.isAdmin else { return ["ok": false, "error": "only a Mac with an admin license"] }
            guard let a = (request["as"] as? String).flatMap(Licensing.ActAs.init(rawValue:)) else {
                return ["ok": false, "error": "as is one of: " + Licensing.ActAs.allCases.map(\.rawValue).joined(separator: ", ")]
            }
            Licensing.shared.actAs = a
            return Licensing.shared.status()

        case "telegram-setup", "telegram-status":
            return TelegramBot.shared.control(request)

        case "reopen":
            // ⌘⇧T for agents: the last closed window back where it was.
            return ["ok": reopenClosedWindow()]

        case "undo", "redo":
            // ⌘Z / ⌘⇧Z on the canvas: window moves, closes.
            return ["ok": cmd == "undo" ? undoCanvas() : redoCanvas()]

        case "note-color":
            // A note's color, as the dots in its card.
            guard let id = request["id"] as? String,
                  let w = canvasWindows.first(where: { $0.id == id || $0.id.hasPrefix(id) }),
                  let pane = w.contentPane as? NotePane else { return ["ok": false, "error": "no note \(request["id"] ?? "")"] }
            let ids = Theme.noteColors.map(\.id)
            guard let color = (request["color"] as? String)?.lowercased(), ids.contains(color) else {
                return ["ok": false, "error": "color is one of: " + ids.joined(separator: ", "), "color": pane.colorId]
            }
            pane.applyColor(color)
            pane.onColorChange?()
            return ["ok": true, "color": color]

        case "profile-rename":
            guard let name = (request["name"] as? String)?.trimmingCharacters(in: .whitespaces), !name.isEmpty else {
                return ["ok": false, "error": "name is required"]
            }
            session.renameActiveProfile(to: name)
            return ["ok": true, "profile": name]

        case "settings":
            // Qeepl > Settings for agents (an agent can do what
            // the person can): no `set` reads, `set` {key: value} changes.
            var errors: [String] = []
            for (key, value) in (request["set"] as? [String: Any] ?? [:]).sorted(by: { $0.key < $1.key }) {
                if let e = QeeplSettings.set(key, to: value) { errors.append(e) }
            }
            var reply: [String: Any] = ["ok": errors.isEmpty, "settings": QeeplSettings.values()]
            if !errors.isEmpty { reply["error"] = errors.joined(separator: "; ") }
            return reply

        case "agent-work":
            // What an update restart would cut right now (0.4.173): agents at
            // work, not waits for the person; the quiet installer polls it.
            let busy = agentWorkBlockers()
            return ["ok": true, "busy": busy, "quiet": busy.isEmpty]

        case "update-status":
            // The same answer the auto-installer acts on: nil blocker means a
            // staged update would install and relaunch by itself right now.
            var st: [String: Any] = ["ok": true, "typingPauseSeconds": UpdateController.typingPause]
            if let blocker = UpdateController.autoInstallBlocker() {
                st["idle"] = false
                st["blocker"] = blocker
            } else {
                st["idle"] = true
            }
            return st

        default:
            return ["ok": false, "error": "unknown command: \(cmd)"]
        }
    }
}

extension CanvasViewController {
    /// A rect of the window in screen points with the origin at the top left
    /// of the main screen, where CGEvent puts the pointer (the bench).
    static func quartzRect(_ inWindow: NSRect, in window: NSWindow) -> NSRect {
        let r = window.convertToScreen(inWindow)
        let top = NSScreen.screens.first?.frame.maxY ?? r.maxY
        return NSRect(x: r.minX, y: top - r.maxY, width: r.width, height: r.height)
    }
}
