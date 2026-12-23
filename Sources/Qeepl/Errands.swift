import AppKit

/// Work one Claude hands to another (0.4.164): moving load to
/// the other Mac must never cost the asking agent its task or its context.
/// Every `partner say` to a Claude is recorded here as an errand; until its
/// answer has come back to the asker as text, the asker's Stop is held (the
/// same way a person's unanswered message holds it, `handleNoteHook`). The
/// answer arrives through `partner say --wait`, `partner read`, `partner
/// wait`, a held Stop or the next step's hook, whichever comes first.
final class Errand {
    /// A display name and stable identity, independent of status marks or later renaming.
    let partner: String
    let partnerID: String
    /// The partner's finished turns at the time it was asked: one more and
    /// not working = it answered.
    let startTurns: Int
    let at: Date
    var holds = 0
    /// A `qeeplctl partner wait` polls for it: the Stop may end, the
    /// waiter wakes the agent with the answer.
    var waiterAt: Date?

    init(partner: String, partnerID: String, startTurns: Int, at: Date = Date()) {
        self.partner = CanvasViewController.agentName(partner)
        self.partnerID = partnerID; self.startTurns = startTurns; self.at = at
    }
}

final class Errands {
    static let shared = Errands()
    /// Asking terminal id → what it handed out and is still owed.
    private(set) var open: [String: [Errand]] = [:]
    /// Terminal id → who asked it something last, so its reply is
    /// not taken for a new errand of its own: no endless thank-yous.
    private var askedBy: [String: (from: String, id: String?, at: Date)] = [:]

    static let maxAge: TimeInterval = 6 * 3600
    /// Held Stops per errand before the agent may end anyway (never stuck);
    /// the errand stays and its answer comes with a later step.
    static let holdLimit = 3
    /// A `partner wait` that polled this recently is alive.
    static let waiterAlive: TimeInterval = 20

    private func sameSender(_ from: String, as partner: String) -> Bool {
        let name = CanvasViewController.partnerName(from), target = CanvasViewController.partnerName(partner)
        return name == target || name.hasPrefix(target + " on ")
    }

    func record(caller: String, partner: String, partnerID: String, startTurns: Int) {
        if let asked = askedBy[caller], asked.id.map({ $0 == partnerID }) ?? sameSender(asked.from, as: partner) {
            askedBy[caller] = nil   // a reply to what it was asked
            return
        }
        // Asked again before it answered: still the first errand.
        if errands(of: caller).contains(where: { $0.partnerID == partnerID }) { return }
        open[caller, default: []].append(Errand(partner: partner, partnerID: partnerID, startTurns: startTurns))
        Log.info("errand", "\(caller.prefix(8)) handed work to \"\(partner)\" (turn \(startTurns))")
    }

    func asked(_ id: String, by from: String, senderID: String? = nil) { askedBy[id] = (from, senderID, Date()) }

    func errands(of caller: String) -> [Errand] {
        let now = Date()
        let alive = (open[caller] ?? []).filter { now.timeIntervalSince($0.at) < Self.maxAge }
        open[caller] = alive.isEmpty ? nil : alive
        return alive
    }

    func close(caller: String, _ e: Errand, why: String) {
        open[caller]?.removeAll { $0 === e }
        if open[caller]?.isEmpty == true { open[caller] = nil }
        Log.info("errand", "\(caller.prefix(8)) errand to \"\(e.partner)\" closed: \(why)")
    }

    /// The partner `from` messaged `caller`: that is its answer.
    func answeredBy(_ from: String, to caller: String, senderID: String? = nil) {
        for e in errands(of: caller) where senderID.map({ $0 == e.partnerID }) ?? sameSender(from, as: e.partner) {
            close(caller: caller, e, why: "it wrote back")
        }
    }

    func reset() { open = [:]; askedBy = [:] }
}

extension CanvasViewController {
    enum ErrandState { case pending(String), answered(String), gone }

    /// Where an errand stands, read the way `partner read` reads.
    func errandState(_ e: Errand, caller: String) -> ErrandState {
        let r = partnerRead(for: caller, messages: 2, to: e.partnerID)
        guard (r["ok"] as? Bool) == true else { return .gone }
        let state = r["state"] as? String ?? "idle"
        let turns = r["turns"] as? Int ?? 0
        if turns > e.startTurns, state != "working" {
            return .answered((r["conversation"] as? String) ?? (r["screen"] as? String) ?? "(no text)")
        }
        return .pending(state)
    }

    /// The asker read its partner (`partner read`, `say --wait`): an
    /// answer it saw closes the errand.
    func errandsObserved(caller: String, reply: [String: Any]) {
        guard (reply["ok"] as? Bool) == true, let title = reply["title"] as? String else { return }
        let turns = reply["turns"] as? Int ?? 0
        for e in Errands.shared.errands(of: caller) where ((reply["id"] as? String).map { $0 == e.partnerID }
            ?? (Self.partnerName(e.partner) == Self.partnerName(title)))
            && turns > e.startTurns && (reply["state"] as? String) != "working" {
            Errands.shared.close(caller: caller, e, why: "the asker read the answer")
        }
    }

    /// Stop of a terminal that is still owed an answer: held, with the
    /// answer itself when it is there.
    func holdForErrands(terminal id: String) -> [String: Any]? {
        for e in Errands.shared.errands(of: id) {
            switch errandState(e, caller: id) {
            case .gone:
                Errands.shared.close(caller: id, e, why: "no longer linked")
            case .answered(let text):
                Errands.shared.close(caller: id, e, why: "answer handed over at Stop")
                return ["ok": true, "block": true, "reason":
                            "Qeepl: \"\(e.partner)\" answered what you handed it:\n\n\(text)\n\nFinish your task with it (check it, it is a draft until you did), then end your turn."]
            case .pending(let state):
                if let w = e.waiterAt, Date().timeIntervalSince(w) < Errands.waiterAlive { continue }
                guard e.holds < Errands.holdLimit else { continue }
                e.holds += 1
                if e.holds == Errands.holdLimit {
                    Log.error("errand", "\(id.prefix(8)) ended its turn \(e.holds) times without waiting for \"\(e.partner)\"")
                }
                let minutes = max(1, Int(Date().timeIntervalSince(e.at) / 60))
                return ["ok": true, "block": true, "reason":
                            "Qeepl: you handed work to \"\(e.partner)\" \(minutes) min ago and its answer has not come back (it is \(state)). Work you hand off returns to you, so the task and your context stay whole when the load drops. Start `qeeplctl partner wait --to \"\(e.partnerID)\"` with Bash run_in_background: true: it ends with the answer and wakes you. Then end your turn."]
            }
        }
        return nil
    }

    /// After a step: answers that came back meanwhile, as text.
    func errandAnswers(terminal id: String) -> [String] {
        Errands.shared.errands(of: id).compactMap { e in
            guard case .answered(let text) = errandState(e, caller: id) else { return nil }
            Errands.shared.close(caller: id, e, why: "answer handed over after a step")
            return "Qeepl: \"\(e.partner)\" answered what you handed it:\n\n\(text)"
        }
    }

    /// IPC `partner-wait`: polled by `qeeplctl partner wait`.
    func partnerWaitReply(_ request: [String: Any]) -> [String: Any] {
        guard let id = request["id"] as? String else { return ["ok": false, "error": "id is required"] }
        let all = Errands.shared.errands(of: id)
        let mine: [Errand]
        if let to = request["to"] as? String, !to.isEmpty {
            let raw = to.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
            let name = Self.partnerName(to)
            var resolvedID = crossPartner(of: id, to: to)?.peer
            if resolvedID == nil, case .success(let p) = terminalPartner(of: id, to: to) { resolvedID = p.id }
            let exact = all.filter { $0.partnerID.lowercased() == raw || $0.partnerID == resolvedID }
            let named = all.filter { Self.partnerName($0.partner) == name }
            mine = !exact.isEmpty ? exact : !named.isEmpty ? named : all.filter {
                $0.partnerID.lowercased().hasPrefix(raw) || Self.partnerName($0.partner).contains(name)
            }
        } else { mine = all }
        guard let e = mine.first else { return ["ok": true, "none": true] }
        e.waiterAt = Date()
        switch errandState(e, caller: id) {
        case .gone:
            Errands.shared.close(caller: id, e, why: "no longer linked")
            return ["ok": false, "error": "\"\(e.partner)\" is no longer linked to this terminal"]
        case .answered(let text):
            Errands.shared.close(caller: id, e, why: "partner wait got the answer")
            return ["ok": true, "partner": e.partner, "answer": text]
        case .pending(let state):
            return ["ok": true, "partner": e.partner, "pending": true, "state": state,
                    "seconds": Int(Date().timeIntervalSince(e.at))]
        }
    }

    // MARK: Overload hint

    /// Tests put fixed loads here; nil = this Mac measured, the other from Remote.
    static var loadSource: (() -> (here: MacLoad, other: MacLoad?))?
    static let overloadHintEvery: TimeInterval = 300
    private static var overloadHintAt: [String: Date] = [:]

    static func resetOverloadHints() { overloadHintAt = [:] }

    /// This Mac is so busy that agents stall (per-core load above 1.5, or
    /// memory short), and the other Mac is clearly lighter and has room
    /// (below one per core, 3 GB free).
    static func overloaded(here: MacLoad, other: MacLoad?) -> Bool {
        guard let other, MacLoad.lighter(here: here, other: other) == "other",
              other.perCore < 1, other.availableBytes >= 3 << 30 else { return false }
        return here.perCore > 1.5 || here.availableBytes < 2 << 30
    }

    /// One line after a step of an agent on an overloaded Mac, at most once
    /// in `overloadHintEvery` per terminal: without it agents never think
    /// of the other Mac (24.11 I linked them by hand).
    func overloadHint(terminal id: String, now: Date = Date()) -> String? {
        if let at = Self.overloadHintAt[id], now.timeIntervalSince(at) < Self.overloadHintEvery { return nil }
        let (here, other) = Self.loadSource?() ?? (MacLoad.measure(agentsWorking: agentsWorkingHere), RemoteClient.shared.hostLoad)
        guard Self.overloaded(here: here, other: other), let other else { return nil }
        Self.overloadHintAt[id] = now
        func gb(_ b: UInt64) -> String { String(format: "%.1f GB", Double(b) / 1_073_741_824) }
        Log.info("errand", "\(id.prefix(8)): overload hint, here \(here.load1) / \(here.cores), \(other.name) \(other.load1) / \(other.cores)")
        return "Qeepl: this Mac (\(here.name)) is overloaded: load \(String(format: "%.0f", here.load1)) on \(here.cores) cores, \(gb(here.availableBytes)) free; \(other.name) is free (load \(String(format: "%.1f", other.load1)) on \(other.cores) cores, \(gb(other.availableBytes)) free). Run heavy steps (builds, tests, simulators, releases) there with qeepl_remote_run or `qeeplctl remote-run`: only the command moves, you, your conversation and this task stay on this Mac and get its output. " + Self.projectThere(other)
    }

    /// What an agent does so the other Mac can run its command (0.4.168):
    /// 24.11 the SPV agent gave up on Pro, its Flutter project was not in git
    /// and Flutter was not installed there.
    static func projectThere(_ other: MacLoad) -> String {
        let host = other.host ?? "<\(other.name)>"
        return "The project must be there at the same path: in git, `git push` here and start the command with `git pull`; not in git, copy it first: `rsync -a --exclude build --exclude .dart_tool --exclude node_modules <folder>/ \(host):<folder>/` (ssh between the person's Macs works), and bring results back the same way. A tool missing there (an SDK, a simulator runtime): ask the person once in the note, with a poll, whether to install it there."
    }

    // MARK: Heavy step on an overloaded Mac

    /// Commands that load a Mac for minutes, one place for all of them:
    /// word sequences a step of a Bash command starts with (the last word
    /// as a prefix: `test:unit`, `build-ios`).
    static let heavyCommands: [[String]] = [
        ["swift", "build"], ["swift", "test"], ["xcodebuild"],
        ["flutter", "build"], ["flutter", "test"], ["flutter", "run"], ["xcrun", "simctl", "boot"],
        ["npm", "test"], ["npm", "run", "build"], ["npm", "run", "test"],
        ["pnpm", "build"], ["pnpm", "test"], ["pnpm", "run", "build"], ["pnpm", "run", "test"],
        ["yarn", "build"], ["yarn", "test"], ["yarn", "run", "build"], ["yarn", "run", "test"],
        ["cargo", "build"], ["cargo", "test"], ["gradle"], ["./gradlew"], ["gradlew"],
        ["make"], ["docker", "build"], ["playwright", "test"], ["npx", "playwright"],
        ["./scripts/build-app.sh"], ["./scripts/release.sh"],
    ]
    /// Say how the command after them runs, not what runs.
    private static let runners: Set<String> = ["sudo", "env", "time", "nice", "exec", "taskpolicy", "caffeinate", "nohup", "timeout", "arch"]
    static let heavyRepeatPasses: TimeInterval = 600
    private static var heavyHeldAt: [String: Date] = [:]
    static func resetHeavyHolds() { heavyHeldAt = [:] }

    /// The heavy part of a Bash command, nil when there is none.
    static func heavyStep(in command: String) -> String? {
        // Quoted text is an argument, not a step: `qeeplctl remote-run
        // "git pull && swift build"` runs on the other Mac.
        // A heredoc body is data (a script, a file's text), not a step.
        var head = command
        if let here = command.range(of: #"<<-?\s*['"]?\w+"#, options: .regularExpression),
           let lineEnd = command[here.upperBound...].firstIndex(of: "\n") {
            head = String(command[..<lineEnd])
        }
        let unquoted = head.replacingOccurrences(of: #""[^"]*"|'[^']*'"#, with: " ", options: .regularExpression)
        let separators = CharacterSet(charactersIn: ";&|\n()")
        for part in unquoted.components(separatedBy: separators) {
            var words = part.split(whereSeparator: { $0 == " " || $0 == "\t" }).map(String.init)
            // Leading VAR=value, sudo, env, time, nice don't change what runs.
            while let w = words.first, w.contains("=") && !w.hasPrefix("-") || runners.contains(w) {
                words.removeFirst()
                guard runners.contains(w) else { continue }
                // Its own options: `taskpolicy -c utility`, `nice -n 10`, `timeout 600`.
                while let o = words.first, o.hasPrefix("-") || o.first?.isNumber == true {
                    words.removeFirst()
                    if ["-c", "-n", "-t", "-w"].contains(o), words.first?.hasPrefix("-") == false { words.removeFirst() }
                }
            }
            guard !words.isEmpty else { continue }
            for pattern in heavyCommands where words.count >= pattern.count {
                let head = Array(words.prefix(pattern.count))
                if head.dropLast() == pattern.dropLast(), head.last!.hasPrefix(pattern.last!),
                   pattern.count > 1 || head.last! == pattern.last! {
                    return words.prefix(4).joined(separator: " ")
                }
            }
        }
        return nil
    }

    /// PreToolUse of any Claude: the first heavy Bash command on an
    /// overloaded Mac, while the other Mac is on line and free, does not
    /// run; the agent decides whether it can go there. The same command
    /// again within 10 minutes passes: the agent judged it must run here.
    func holdHeavyStep(_ request: [String: Any], terminal id: String, now: Date = Date()) -> [String: Any]? {
        guard (request["tool"] as? String) == "Bash", (request["mode"] as? String) != "plan" else { return nil }
        let command = ((request["input"] as? String) ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
        guard let heavy = Self.heavyStep(in: command) else { return nil }
        let (here, other) = Self.loadSource?() ?? (MacLoad.measure(agentsWorking: agentsWorkingHere), RemoteClient.shared.hostLoad)
        // No other Mac to send it to: it takes its turn here (subagents too).
        guard let other, other.perCore < 1, other.availableBytes >= 3 << 30 else {
            return holdForTurn(command: command, heavy: heavy, terminal: id, now: now)
        }
        guard (request["subagent"] as? Bool) != true else { return nil }
        let key = id + "\u{1F}" + command
        Self.heavyHeldAt = Self.heavyHeldAt.filter { now.timeIntervalSince($0.value) < Self.heavyRepeatPasses }
        if Self.heavyHeldAt[key] != nil { return nil }
        guard Self.overloaded(here: here, other: other) else { return nil }
        Self.heavyHeldAt[key] = now
        func gb(_ b: UInt64) -> String { String(format: "%.1f GB", Double(b) / 1_073_741_824) }
        Log.info("errand", "\(id.prefix(8)): held heavy step `\(heavy)` on an overloaded Mac (load \(here.load1))")
        Telemetry.shared.track("heavy_step_held")
        return ["ok": true, "deny": true, "reason":
                    "Qeepl did not run `\(heavy)`: this Mac (\(here.name)) is overloaded, load \(String(format: "%.0f", here.load1)) on \(here.cores) cores, \(gb(here.availableBytes)) free; \(other.name) is free, load \(String(format: "%.1f", other.load1)) on \(other.cores) cores, \(gb(other.availableBytes)) free. Run it there: `qeeplctl remote-run --cwd <project folder> \"<command>\"` (Bash run_in_background for long work) prints the output and exits with the command's code. Only the command moves: you, your conversation, your task and your terminal stay on this Mac. " + Self.projectThere(other) + " Only when it truly cannot run there, run the same command again: Qeepl lets it through the second time."]
    }
}
