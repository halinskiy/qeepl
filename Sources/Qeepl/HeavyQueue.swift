import Foundation

/// One heavy command at a time on a Mac that is on its own (0.4.450).
///
/// On 14.12 one agent built the tests, another checked a catalog in hidden
/// browsers, a third tried models, and the Air stood still for half an hour:
/// load 93 on 8 cores, Qeepl itself swapped out. Each of them was within its
/// rights. `holdHeavyStep` only knew what to do while the other Mac was free,
/// and that one was away. Now a heavy command waits while another terminal's
/// runs, or while the Mac is overloaded, whatever made it so:
/// `qeeplctl wait-free && swift build` starts by itself when its turn comes.
extension CanvasViewController {
    /// Nobody waits longer, a rule must not stop the work.
    static let heavyWaitLimit: TimeInterval = 900
    /// A command counted as running for longer is a watcher or a server.
    static let heavyRunLimit: TimeInterval = 1800
    /// How long a started command counts before it shows among the window's jobs.
    static let heavyStartGrace: TimeInterval = 45

    private static var heavyStarts: [String: Date] = [:]
    private static var heavyWaitingSince: [String: Date] = [:]
    static func resetHeavyQueue() { heavyStarts = [:]; heavyWaitingSince = [:] }

    /// One more build here makes everything stand still.
    static func crowded(_ m: MacLoad) -> Bool { m.perCore > 1.5 || m.availableBytes < 2 << 30 }

    static func waitsForItsTurn(_ command: String) -> Bool {
        command.range(of: #"\bqeeplctl\s+wait-free\b"#, options: .regularExpression) != nil
    }

    /// The heavy command another terminal of this Mac runs, and whose it is.
    private func heavyElsewhere(than id: String, now: Date) -> (title: String, command: String)? {
        for w in canvasWindows where w.kind == .terminal && !w.isMirror && !w.isClosing && w.id != id {
            let started = Self.heavyStarts[w.id]
            for job in w.jobs where !job.agent && !job.words {
                guard let heavy = Self.heavyStep(in: job.command),
                      now.timeIntervalSince(job.since ?? now) < Self.heavyRunLimit else { continue }
                // Itself still waiting for its turn.
                if Self.waitsForItsTurn(job.command), (started ?? .distantPast) < (job.since ?? now) { continue }
                return (w.title, heavy)
            }
            if let started, now.timeIntervalSince(started) < Self.heavyStartGrace { return (w.title, "a heavy command") }
        }
        return nil
    }

    /// Why a heavy command of this terminal should wait, nil when it may go.
    func heavyWaitReason(terminal id: String, now: Date = Date()) -> String? {
        if let other = heavyElsewhere(than: id, now: now) {
            return "\"\(other.title)\" runs `\(other.command)` on this Mac right now"
        }
        let here = Self.loadSource?().here ?? MacLoad.measure(agentsWorking: agentsWorkingHere)
        guard Self.crowded(here) else { return nil }
        return "this Mac is overloaded (load \(String(format: "%.0f", here.load1)) on \(here.cores) cores, "
            + "\(String(format: "%.1f GB", Double(here.availableBytes) / 1_073_741_824)) free)"
    }

    /// `qeeplctl wait-free`, every few seconds: free, and from then on it
    /// counts as running, so two that wait never start together.
    func heavyWaitReply(_ request: [String: Any], now: Date = Date()) -> [String: Any] {
        guard let id = request["id"] as? String else { return ["ok": false, "error": "id missing"] }
        if let why = heavyWaitReason(terminal: id, now: now) { return ["ok": true, "free": false, "why": why] }
        Self.heavyStarts[id] = now
        return ["ok": true, "free": true]
    }

    /// PreToolUse of a heavy Bash command with no free Mac to send it to.
    func holdForTurn(command: String, heavy: String, terminal id: String, now: Date) -> [String: Any]? {
        if Self.waitsForItsTurn(command) { return nil }
        Self.heavyWaitingSince = Self.heavyWaitingSince.filter { now.timeIntervalSince($0.value) < Self.heavyWaitLimit * 4 }
        let key = id + "\u{1F}" + heavy
        let since = Self.heavyWaitingSince[key] ?? now
        guard now.timeIntervalSince(since) < Self.heavyWaitLimit, let why = heavyWaitReason(terminal: id, now: now) else {
            Self.heavyWaitingSince[key] = nil
            Self.heavyStarts[id] = now
            return nil
        }
        Self.heavyWaitingSince[key] = since
        Log.info("errand", "\(id.prefix(8)): `\(heavy)` waits its turn, \(why)")
        Telemetry.shared.track("heavy_step_queued")
        return ["ok": true, "deny": true, "reason":
                    "Qeepl did not start `\(heavy)` yet: \(why). One heavy command at a time here: several at once make the Mac and every agent on it stand still. Put `qeeplctl wait-free && ` in front of your command and run it with run_in_background: it starts by itself when the Mac is free (after \(Int(Self.heavyWaitLimit / 60)) minutes in any case) and you are told when it ends. Meanwhile go on with what needs no build, and keep the command itself small: only the tests you need, few parallel jobs."]
    }
}
