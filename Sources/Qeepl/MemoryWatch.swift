import AppKit
import Darwin

/// What each window costs in memory and what Qeepl itself takes (0.4.118).
///
/// macOS puts everything started in a terminal on the terminal app's bill:
/// "Qeepl 8.9 GB" in Force Quit was mostly a Unity editor, Claude Code
/// sessions and Swift builds running in its terminals, Qeepl itself held
/// ~150 MB. So every window shows its own share in the title bar, the log
/// keeps Qeepl's footprint every 10 minutes, and terminals nobody used for
/// 3 hours lock themselves: the locked-idle unload (`JobWatch`) then ends
/// their processes and keeps the way back (`TerminalPane.unload`).
final class MemoryWatch {
    weak var controller: CanvasViewController?
    private var timer: Timer?
    private var ticks = 0
    private var busy = false
    private var warnedSelf = false

    static let interval: TimeInterval = 15
    /// Untouched this long, a quiet terminal locks itself: View > View
    /// Settings > Sleep Idle Windows After (0.4.202; 3 h before).
    /// A sleeping window lets go of its agent, a GB each on the Air.
    static var idleLockAfter: TimeInterval { SleepAfter.seconds() ?? .infinity }
    /// ...and only if nothing came out of it for this long.
    static let quietFor: TimeInterval = 30 * 60
    /// Processes an idle terminal may hold and still be safe to unload: its
    /// shell and an agent CLI that resumes. Anything else (a Unity editor, a
    /// server, a long script) keeps the terminal alive.
    static let unloadable: Set<String> = [
        "zsh", "-zsh", "bash", "-bash", "sh", "fish", "login",
        "claude", "codex", "qeeplctl", "caffeinate", "ssh", "tmux",
    ]
    /// The agents themselves: they resume, so their terminal may sleep.
    static let agents: Set<String> = ["claude", "codex"]
    /// Runtimes an agent starts its MCP servers and tools with. Started by
    /// claude or codex they come back with it; as the terminal's own job
    /// (`npm run dev`, `python3 train.py`) they are the person's work.
    static let agentHelpers: Set<String> = [
        "node", "npm", "npx", "uv", "uvx", "bun", "python", "python3", "Python",
    ]

    func start() {
        guard timer == nil else { return }
        let t = Timer(timeInterval: Self.interval, repeats: true) { [weak self] _ in self?.tick() }
        RunLoop.main.add(t, forMode: .common)
        timer = t
        tick()
    }

    // MARK: - Process table

    struct Proc {
        let pid: pid_t
        let ppid: pid_t
        let name: String
        let footprint: UInt64
    }

    static func processTable() -> [pid_t: Proc] {
        let count = proc_listallpids(nil, 0)
        guard count > 0 else { return [:] }
        var pids = [pid_t](repeating: 0, count: Int(count) + 64)
        let n = pids.withUnsafeMutableBytes { proc_listallpids($0.baseAddress, Int32($0.count)) }
        var table: [pid_t: Proc] = [:]
        for pid in pids.prefix(Int(max(0, n))) where pid > 0 {
            var info = proc_bsdinfo()
            guard proc_pidinfo(pid, PROC_PIDTBSDINFO, 0, &info, Int32(MemoryLayout<proc_bsdinfo>.size)) > 0 else { continue }
            var usage = rusage_info_v2()
            let footprint: UInt64 = withUnsafeMutablePointer(to: &usage) { ptr in
                ptr.withMemoryRebound(to: rusage_info_t?.self, capacity: 1) { raw in
                    proc_pid_rusage(pid, RUSAGE_INFO_V2, raw) == 0 ? ptr.pointee.ri_phys_footprint : 0
                }
            }
            let name = withUnsafePointer(to: info.pbi_comm) {
                $0.withMemoryRebound(to: CChar.self, capacity: Int(MAXCOMLEN) + 1) { String(cString: $0) }
            }
            table[pid] = Proc(pid: pid, ppid: pid_t(info.pbi_ppid), name: name, footprint: footprint)
        }
        return table
    }

    /// One process of a terminal's tree, as the idle-lock rule sees it.
    struct Member: Equatable {
        let name: String
        /// claude or codex itself, also when a runtime runs it (`node …/bin/codex`).
        var agent = false
        /// Started by an agent, however deep: its MCP servers and tools.
        var underAgent = false
    }

    /// The footprint of `root` and everything under it, and who they are.
    static func tree(_ root: pid_t, table: [pid_t: Proc], children: [pid_t: [pid_t]],
                     argv: (pid_t) -> [String]? = TerminalPane.processArgv(pid:)) -> (bytes: UInt64, members: [Member]) {
        var bytes: UInt64 = 0
        var members: [Member] = []
        var stack: [(pid: pid_t, underAgent: Bool)] = [(root, false)]
        var seen = Set<pid_t>()
        while let (p, under) = stack.popLast() {
            guard seen.insert(p).inserted else { continue }
            var agent = false
            if let proc = table[p] {
                bytes += proc.footprint
                agent = isAgent(proc, argv: argv)
                members.append(Member(name: proc.name, agent: agent, underAgent: under))
            }
            stack += (children[p] ?? []).map { ($0, under || agent) }
        }
        return (bytes, members)
    }

    /// claude or codex by name, or a runtime whose script is one of them
    /// (`node /opt/homebrew/bin/claude`, `node …/bin/codex`).
    static func isAgent(_ proc: Proc, argv: (pid_t) -> [String]?) -> Bool {
        if agents.contains(proc.name) { return true }
        guard agentHelpers.contains(proc.name), let args = argv(proc.pid),
              let script = args.dropFirst().first(where: { !$0.hasPrefix("-") }) else { return false }
        return agents.contains(((script as NSString).lastPathComponent as NSString).deletingPathExtension)
    }

    /// Safe to end with its terminal: a shell, an agent, or a runtime the agent started.
    static func mayUnload(_ m: Member) -> Bool {
        m.agent || unloadable.contains(m.name) || (agentHelpers.contains(m.name) && m.underAgent)
    }

    static func format(_ bytes: UInt64) -> String {
        let mb = Double(bytes) / 1_048_576
        return mb >= 1000 ? String(format: "%.1f GB", mb / 1024) : String(format: "%.0f MB", mb)
    }

    // MARK: - Tick

    private struct Window {
        let id: String
        let title: String
        let pid: pid_t
    }

    private func tick() {
        guard !busy, let controller else { return }
        ticks += 1
        // Roots on the main thread, the process walk off it.
        let roots: [Window] = controller.canvasWindows.compactMap { w in
            if let t = w.contentPane as? TerminalPane, !t.isFrozen, let pid = t.shellPid { return Window(id: w.id, title: w.title, pid: pid) }
            return nil
        }
        let logNow = ticks % 40 == 1   // every 10 minutes, and at start
        busy = true
        DispatchQueue.global(qos: .utility).async { [weak self] in
            let table = Self.processTable()
            var children: [pid_t: [pid_t]] = [:]
            for p in table.values { children[p.ppid, default: []].append(p.pid) }
            var perWindow: [String: (bytes: UInt64, members: [Member])] = [:]
            for r in roots { perWindow[r.id] = Self.tree(r.pid, table: table, children: children) }
            let own = table[getpid()]?.footprint ?? 0
            DispatchQueue.main.async {
                guard let self else { return }
                self.busy = false
                self.apply(perWindow, own: own, roots: roots, log: logNow)
            }
        }
    }

    private func apply(_ perWindow: [String: (bytes: UInt64, members: [Member])], own: UInt64, roots: [Window], log: Bool) {
        guard let controller else { return }
        // A mirror's number comes from its own Mac (`memory` event, 0.4.150).
        for w in controller.canvasWindows where !w.isMirror {
            w.memoryBytes = perWindow[w.id]?.bytes
        }
        RemoteBridge.shared.memoryMeasured(perWindow.mapValues(\.bytes))
        RemoteBridge.shared.loadMeasured(MacLoad.measure(agentsWorking: controller.agentsWorkingHere))
        MainActor.assumeIsolated {
            controller.showHostBatteries()
            PersonRelay.tick()
        }
        if log {
            let total = perWindow.values.reduce(0) { $0 + $1.bytes }
            let top = roots.compactMap { r in perWindow[r.id].map { (r.title, $0.bytes) } }
                .sorted { $0.1 > $1.1 }.prefix(3)
                .map { "\"\($0.0.prefix(30))\" \(Self.format($0.1))" }.joined(separator: ", ")
            Log.info("memory", "qeepl \(Self.format(own)), windows \(Self.format(total))\(top.isEmpty ? "" : ": " + top)")
        }
        // Qeepl itself past 2 GB is a leak worth a report, once a run.
        if own > 2 << 30, !warnedSelf {
            warnedSelf = true
            Log.error("memory", "qeepl footprint \(Self.format(own))")
        }
        if ticks % 4 == 0 { lockIdleTerminals(perWindow) }
        renewTerminalWithoutAccess()
    }

    /// Terminals given a new shell in this run: once each, whatever comes of it.
    private var renewed = Set<String>()
    /// Why a terminal without access still waits for its new shell, as last logged.
    private var renewWaits: [String: String] = [:]

    /// A shell whose keeper's file went with an update reads no Downloads,
    /// Desktop or Documents any more (`KeeperHome`). Once its agent rests it
    /// gets a new shell and the agent its conversation back, one window per
    /// tick, so a canvas full of agents does not start all at once. An agent
    /// waiting for answers in its note keeps its shell: a resumed Claude
    /// waits again only after its next turn, and the answer would wake nobody.
    private func renewTerminalWithoutAccess() {
        guard let controller, ticks > 4, !controller.isRestoring, PtyKeeper.shared.runsFromOwnCopy else { return }
        for w in controller.canvasWindows where w.kind == .terminal && !w.isLocked && !w.isClosing && !renewed.contains(w.id) {
            guard let pane = w.contentPane as? TerminalPane, !pane.isFrozen, let shell = pane.shellPid,
                  KeeperHome.lostAccess(shell: shell) else { continue }
            let wait = NoteFeed.of(w.id).isWaiting ? "its agent waits for answers in a note"
                : Self.renewWait(program: pane.busyReason(), resume: pane.resumableCommand(), draft: pane.hasDraft,
                                 busy: w.agentState == .working || w.agentState == .asking,
                                 jobs: pane.agentJobs() + pane.runningSubagents().map(\.description),
                                 typed: pane.typedAt, lastOutput: pane.lastOutputAt)
            if let wait {
                if renewWaits[w.id] != wait {
                    renewWaits[w.id] = wait
                    Log.info("window", "terminal \(w.id.prefix(8)) lost the person's folders with an update, its new shell waits: \(wait)")
                }
                continue
            }
            renewed.insert(w.id)
            Log.info("window", "terminal \(w.id.prefix(8)) gets a new shell: macOS refuses the old one the person's folders")
            Telemetry.shared.track("terminal_renewed", [:])
            pane.unload()
            pane.thaw(command: controller.resumeForThaw(w))
            return
        }
    }

    /// What a new shell would cut now, nil when nothing: a bare prompt, or an
    /// agent at rest whose conversation comes back, nothing typed and unsent,
    /// the person away from this terminal for ten minutes. An agent's MCP
    /// servers, whatever their names, come back with it; its commands are `jobs`.
    static func renewWait(program: String?, resume: String?, draft: Bool, busy: Bool, jobs: [String],
                          typed: Date?, lastOutput: Date, now: Date = Date()) -> String? {
        if busy { return "its agent works" }
        if let job = jobs.first { return "a command runs (\(job.prefix(40)))" }
        if draft { return "words wait in its box, or no box is in sight" }
        if now.timeIntervalSince(typed ?? .distantPast) <= 600 { return "the person typed here lately" }
        if now.timeIntervalSince(lastOutput) <= 20 { return "something was just printed" }
        guard let program else { return nil }
        switch program.lowercased() {
        case "claude": return resume?.contains("--resume ") == true ? nil : "its conversation is not known"
        case "codex": return resume?.contains("resume ") == true && resume?.contains("--last") == false ? nil : "its conversation is not known"
        default: return "\(program) runs"
        }
    }

    /// Terminals untouched for 3 hours, quiet, with nothing but a shell or a
    /// resumable agent in them, lock; JobWatch unloads them 5 minutes later.
    private func lockIdleTerminals(_ perWindow: [String: (bytes: UInt64, members: [Member])]) {
        guard let controller else { return }
        let now = Date()
        for w in controller.canvasWindows where w.kind == .terminal && !w.isLocked && !w.isClosing {
            guard let pane = w.contentPane as? TerminalPane, !pane.isFrozen,
                  controller.activeWindow !== w, !w.isLinked, let members = perWindow[w.id]?.members,
                  Self.shouldLock(lastUsed: w.lastUsedAt, lastOutput: pane.lastOutputAt,
                                  working: w.agentState == .working, jobs: pane.agentJobs() + pane.subagents.map(\.description), members: members, now: now)
            else { continue }
            controller.setLocked(w, true)
            Log.info("window", "terminal \(w.id.prefix(8)) locked: unused for \(Int(now.timeIntervalSince(w.lastUsedAt) / 3600)) h")
            Telemetry.shared.track("terminal_autolock", [:])
        }
    }

    /// The idle-lock rule: untouched 3 h, quiet 30 min, no agent turn or
    /// job running, nothing in it but a shell or a resumable agent and its helpers.
    static func shouldLock(lastUsed: Date, lastOutput: Date, working: Bool, jobs: [String],
                           members: [Member], now: Date = Date()) -> Bool {
        now.timeIntervalSince(lastUsed) > idleLockAfter
            && now.timeIntervalSince(lastOutput) > quietFor
            && !working && jobs.isEmpty
            && members.allSatisfy(mayUnload)
    }
}
