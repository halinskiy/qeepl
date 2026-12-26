import AppKit

/// Heavy work on the other Mac (0.4.164): an agent runs a
/// build, the tests or a release in a Qeepl terminal of the other Mac. That
/// terminal lives in the person's login session there, so codesign,
/// notarytool and gh have the keychain (an ssh session does not). Goes over
/// the Remote connection the two Macs already trust; no new port.
///
/// Host side: `remote-run` opens a terminal beside the asking agent's
/// mirror (no camera flight, no focus), types the command followed by a
/// marker that prints its exit code, watches the output for that marker and
/// answers with the `run` event: started, then done with the code and the
/// output's tail.
final class RemoteRunHost {
    static let shared = RemoteRunHost()
    weak var controller: CanvasViewController?

    /// Finished runs are kept this long for a client that asks again.
    static let keepFinished: TimeInterval = 3600
    static let tailBytes = 256 * 1024

    final class Run {
        let rid: String
        let windowID: String
        let command: String
        let started = Date()
        var finished: Date?
        var code: Int?
        var raw = Data()
        /// Back to the asking Mac (its connection, weakly).
        var reply: ([String: Any]) -> Void
        init(rid: String, windowID: String, command: String, reply: @escaping ([String: Any]) -> Void) {
            self.rid = rid; self.windowID = windowID; self.command = command; self.reply = reply
        }
    }

    private(set) var runs: [String: Run] = [:]

    /// The exit-code marker: an OSC the terminal does not draw. Its echo on
    /// the command line is plain text (`\033`), so only the real printf
    /// output carries the ESC byte that matches.
    static func marker(_ rid: String) -> Data { Data("\u{1B}]777;qeepl-run;\(rid);".utf8) }

    /// What is typed into the new shell. The command waits in a file that
    /// the shell reads, so nothing in it counts as typing (0.4.169: `ERR!` in
    /// a grep pattern was zsh history, "event not found", the command never
    /// ran and its window never closed; a command over several lines left
    /// `cursh>`). It runs in a subshell, so `set -e` or `exit` in it cannot
    /// close the window's shell; the file is printed first, for the person.
    /// The code is the command's own, or cd's when the folder is gone.
    static func typedLine(cwd: String?, rid: String, script: String) -> String {
        let cd = cwd.map { "cd -- " + TerminalPane.shellQuote(($0 as NSString).expandingTildeInPath) + " && " } ?? ""
        let file = TerminalPane.shellQuote(script)
        return cd + "{ cat -- \(file); (. \(file)); }; printf '\\033]777;qeepl-run;\(rid);%d\\007' $?\n"
    }

    /// Where a run's command waits for its shell; files older than a day go.
    static func writeScript(_ command: String, rid: String, in dir: URL = SessionStore.directory.appendingPathComponent("runs")) -> String? {
        let fm = FileManager.default
        try? fm.createDirectory(at: dir, withIntermediateDirectories: true)
        if let old = try? fm.contentsOfDirectory(at: dir, includingPropertiesForKeys: [.contentModificationDateKey]) {
            for f in old where ((try? f.resourceValues(forKeys: [.contentModificationDateKey]))?.contentModificationDate ?? Date())
                .timeIntervalSinceNow < -86_400 {
                try? fm.removeItem(at: f)
            }
        }
        let file = dir.appendingPathComponent(rid + ".sh")
        do {
            try (command.hasSuffix("\n") ? command : command + "\n").write(to: file, atomically: true, encoding: .utf8)
            return file.path
        } catch {
            Log.error("run", "\(rid.prefix(8)): cannot write its command: \(error.localizedDescription)")
            return nil
        }
    }

    /// Exit code in `data` after the marker, nil until the marker and its
    /// closing BEL arrived.
    static func exitCode(in data: Data, rid: String) -> Int? {
        let m = marker(rid)
        guard let r = data.range(of: m, options: .backwards) else { return nil }
        var digits = ""
        var i = r.upperBound
        while i < data.endIndex {
            let b = data[i]
            if b == 0x07 || b == 0x1B { return Int(digits) }
            guard (0x30...0x39).contains(b) || (b == 0x2D && digits.isEmpty) else { return nil }
            digits.append(Character(UnicodeScalar(b)))
            i += 1
        }
        return nil
    }

    /// The output as text: escape sequences out, each line as it ended up
    /// after carriage returns (progress bars), the last `lines` of them.
    static func plainTail(_ data: Data, lines: Int = 300) -> String {
        let text = String(decoding: data, as: UTF8.self)
        var out = "", i = text.startIndex
        while i < text.endIndex {
            let c = text[i]
            if c == "\u{1B}" {
                let next = text.index(after: i)
                guard next < text.endIndex else { break }
                if text[next] == "[" {
                    // CSI: parameters up to a final byte @…~.
                    var j = text.index(after: next)
                    while j < text.endIndex, !(("@"..."~").contains(text[j])) { j = text.index(after: j) }
                    i = j < text.endIndex ? text.index(after: j) : j
                } else if text[next] == "]" || text[next] == "P" || text[next] == "_" {
                    // OSC / DCS / APC: up to BEL or ESC \.
                    var j = text.index(after: next)
                    while j < text.endIndex, text[j] != "\u{07}", text[j] != "\u{1B}" { j = text.index(after: j) }
                    if j < text.endIndex, text[j] == "\u{1B}" { j = text.index(after: j) }
                    i = j < text.endIndex ? text.index(after: j) : j
                } else {
                    i = text.index(after: next)
                }
                continue
            }
            if c != "\u{07}" { out.append(c) }
            i = text.index(after: i)
        }
        let cleaned = out.replacingOccurrences(of: "\r\n", with: "\n").split(separator: "\n", omittingEmptySubsequences: false)
            .map { line -> Substring in line.split(separator: "\r", omittingEmptySubsequences: false).last ?? line }
        return cleaned.suffix(lines).joined(separator: "\n")
    }

    // MARK: Host

    func start(_ obj: [String: Any], from conn: JSONLineConnection) {
        start(obj, asker: conn.displayName) { [weak conn] in conn?.send($0) }
    }

    func status(_ obj: [String: Any], from conn: JSONLineConnection) {
        status(obj) { [weak conn] in conn?.send($0) }
    }

    func start(_ obj: [String: Any], asker: String, reply: @escaping ([String: Any]) -> Void) {
        guard let controller, let rid = obj["rid"] as? String, !rid.isEmpty,
              rid.allSatisfy({ $0.isLetter || $0.isNumber || $0 == "-" }),
              let command = obj["command"] as? String,
              !command.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
            reply(["event": "run", "rid": obj["rid"] ?? "", "state": "failed", "error": "remote-run needs rid and command"])
            return
        }
        if let run = runs[rid] { run.reply = reply; send(run); return }  // a repeat after a reconnect
        let cwd = (obj["cwd"] as? String).flatMap { $0.isEmpty ? nil : $0 }
        if let cwd {
            var dir: ObjCBool = false
            let path = (cwd as NSString).expandingTildeInPath
            guard FileManager.default.fileExists(atPath: path, isDirectory: &dir), dir.boolValue else {
                reply(["event": "run", "rid": rid, "state": "failed", "error": "no folder \(cwd) on this Mac"])
                return
            }
        }
        let title = (obj["title"] as? String).flatMap { $0.isEmpty ? nil : $0 } ?? "Run: " + String(command.prefix(48))
        let w = controller.addTerminal(title: title, frame: nil, focus: false)
        if let nearID = obj["near"] as? String, let near = controller.windowByID("mirror-" + nearID),
           let p = controller.placement(of: w, beside: near, sides: CanvasViewController.Side.allCases),
           p.displaced == nil {
            controller.apply(p, to: w)
        }
        let run = Run(rid: rid, windowID: w.id, command: command, reply: reply)
        runs[rid] = run
        if let pane = w.contentPane as? TerminalPane {
            let forward = pane.onOutput
            pane.onOutput = { [weak self] data in
                forward?(data)
                self?.feed(rid, data)
            }
            if let script = Self.writeScript(command, rid: rid) {
                pane.send(text: Self.typedLine(cwd: cwd, rid: rid, script: script))
            } else {
                pane.send(text: "{ " + command + "\n}; printf '\\033]777;qeepl-run;\(rid);%d\\007' $?\n")
            }
        }
        Log.info("run", "\(asker) runs \(rid.prefix(8)) in \(w.id.prefix(8)): a command of \(command.utf8.count) bytes")
        Telemetry.shared.track("remote_run", ["cwd": cwd != nil])
        send(run)
        prune()
    }

    /// The client asks again (it reconnected): the run's state as it is now.
    func status(_ obj: [String: Any], reply: @escaping ([String: Any]) -> Void) {
        guard let rid = obj["rid"] as? String else { return }
        guard let run = runs[rid] else {
            reply(["event": "run", "rid": rid, "state": "failed", "error": "this Mac knows no such run (restarted?)"])
            return
        }
        run.reply = reply
        send(run)
    }

    func feed(_ rid: String, _ data: Data) {
        guard let run = runs[rid], run.code == nil else { return }
        run.raw.append(data)
        if run.raw.count > Self.tailBytes { run.raw.removeFirst(run.raw.count - Self.tailBytes) }
        guard let code = Self.exitCode(in: run.raw.suffix(data.count + 64), rid: rid) else { return }
        run.code = code
        run.finished = Date()
        Log.info("run", "\(rid.prefix(8)) finished with \(code) after \(Int(run.finished!.timeIntervalSince(run.started))) s")
        send(run)
        markFinished(run)
    }

    /// Its window closed before the end (the person, or `exit` in the
    /// command): the asker learns it now instead of waiting for nothing.
    func windowClosed(_ id: String) {
        for run in runs.values where run.windowID == id && run.code == nil && run.finished == nil {
            run.finished = Date()
            Log.info("run", "\(run.rid.prefix(8)) ended with its window")
            run.reply(["event": "run", "rid": run.rid, "id": id, "state": "failed",
                       "seconds": Int(run.finished!.timeIntervalSince(run.started)),
                       "error": "its terminal was closed before the command ended",
                       "output": Self.plainTail(run.raw)])
        }
    }

    /// The run's window closes once its command ended and the asker has the
    /// output (the second time: agents opened seven of them on
    /// Pro and left them; "once it is not needed, let it close"). One the
    /// person typed in after the start is theirs now: it stays, marked Done.
    private func markFinished(_ run: Run) {
        func keptByPerson(_ w: CanvasWindowView) -> Bool {
            guard let pane = w.contentPane as? TerminalPane, let typed = pane.typedAt, typed > run.started else { return false }
            w.setAttention(.done)
            RemoteBridge.shared.agentStateChanged(w, state: .done, message: nil)
            return true
        }
        guard let w = controller?.canvasWindows.first(where: { $0.id == run.windowID }), !w.isClosing,
              !keptByPerson(w) else { return }
        DispatchQueue.main.asyncAfter(deadline: .now() + Self.closeAfter) { [weak self] in
            // Typing in those 2 s keeps it too (0.4.171).
            guard let self, let w = self.controller?.canvasWindows.first(where: { $0.id == run.windowID }), !w.isClosing,
                  !keptByPerson(w) else { return }
            Log.info("run", "\(run.rid.prefix(8)) done, its terminal closes")
            self.controller?.closeWindow(w)
        }
    }

    /// The end shows for a moment before the window goes.
    static let closeAfter: TimeInterval = 2

    private func send(_ run: Run) {
        var e: [String: Any] = ["event": "run", "rid": run.rid, "id": run.windowID,
                                "state": run.code == nil ? "running" : "done",
                                "seconds": Int((run.finished ?? Date()).timeIntervalSince(run.started))]
        if let code = run.code {
            e["code"] = code
            e["output"] = Self.plainTail(run.raw)
        }
        run.reply(e)
    }

    private func prune() {
        let now = Date()
        runs = runs.filter { _, r in r.finished.map { now.timeIntervalSince($0) < Self.keepFinished } ?? true }
    }
}

/// Client side: what this Mac's agents started on the other Mac.
struct RemoteRunRecord {
    var rid: String
    var command: String
    var host: String
    var state: String          // starting, running, done, failed
    var hostWindow: String?
    /// The terminal whose agent asked for it: its jobs chip shows the run.
    var caller: String?
    var code: Int?
    var output: String = ""
    var error: String?
    var started = Date()
    var seconds = 0

    var dict: [String: Any] {
        var d: [String: Any] = ["run": rid, "host": host, "state": state, "command": command,
                                "seconds": state == "done" ? seconds : Int(Date().timeIntervalSince(started))]
        if let hostWindow { d["window"] = "mirror-" + hostWindow }
        if let code { d["code"] = code }
        if let error { d["error"] = error }
        if state == "done" || !output.isEmpty { d["output"] = output }
        return d
    }

    mutating func apply(_ e: [String: Any]) {
        if let s = e["state"] as? String { state = s }
        if let id = e["id"] as? String { hostWindow = id }
        if let c = (e["code"] as? NSNumber)?.intValue { code = c }
        if let o = e["output"] as? String { output = o }
        if let err = e["error"] as? String { error = err }
        if let s = (e["seconds"] as? NSNumber)?.intValue { seconds = s }
    }
}

extension CanvasViewController {
    /// IPC `remote-run`: start a command on the other Mac.
    func remoteRunReply(_ request: [String: Any]) -> [String: Any] {
        guard let command = request["command"] as? String,
              !command.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
            return ["ok": false, "error": "remote-run needs command"]
        }
        let near = callerWindowID(request)
        switch RemoteClient.shared.startRun(command: command, cwd: request["cwd"] as? String,
                                            title: request["title"] as? String, near: near) {
        case .success(let record): return ["ok": true].merging(record.dict) { a, _ in a }
        case .failure(let error): return ["ok": false, "error": error.message]
        }
    }

    /// IPC `remote-run-status`: one run, or every run of this Mac's agents.
    func remoteRunStatusReply(_ request: [String: Any]) -> [String: Any] {
        let lines = max(1, min(2000, (request["lines"] as? Int) ?? 300))
        func shaped(_ r: RemoteRunRecord) -> [String: Any] {
            var d = r.dict
            if let o = d["output"] as? String {
                d["output"] = o.split(separator: "\n", omittingEmptySubsequences: false).suffix(lines).joined(separator: "\n")
            }
            return d
        }
        if let rid = request["run"] as? String, !rid.isEmpty {
            guard let r = RemoteClient.shared.runs[rid]
                    ?? RemoteClient.shared.runs.values.first(where: { rid.count >= 8 && $0.rid.hasPrefix(rid) }) else {
                return ["ok": false, "error": "no run \(rid)"]
            }
            return ["ok": true].merging(shaped(r)) { a, _ in a }
        }
        let all = RemoteClient.shared.runs.values.sorted { $0.started > $1.started }.map { r -> [String: Any] in
            var d = r.dict
            d.removeValue(forKey: "output")
            return d
        }
        return ["ok": true, "runs": all]
    }
}
