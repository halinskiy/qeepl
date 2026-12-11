import AppKit

/// Job chips (0.4.25): an agent's own commands (`TerminalPane.agentJobs`)
/// show as a chip at the right of the terminal's titlebar while they run,
/// e.g. a `codex exec` started in the background. A command has to survive
/// two polls (2 s) before it shows, so quick foreground calls never flicker.
@MainActor
final class JobWatch {
    private weak var controller: CanvasViewController?
    private var timer: Timer?
    private var lastSeen: [String: [String]] = [:]
    /// Terminals seen running Claude: the other Mac hears when one starts (0.4.176).
    private var claudeSeen: Set<String> = []
    /// QEEPL_UNLOAD_AFTER (seconds) shortens it for tests.
    static let unloadAfter: TimeInterval = ProcessInfo.processInfo.environment["QEEPL_UNLOAD_AFTER"].flatMap(Double.init) ?? 300

    init(controller: CanvasViewController) {
        self.controller = controller
    }

    func start() {
        guard timer == nil else { return }
        let t = Timer(timeInterval: 2, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated { self?.poll() }
        }
        t.tolerance = 0.5
        RunLoop.main.add(t, forMode: .common)
        timer = t
        // A dropped ssh tries again at once when the network is back (0.4.150).
        let again: @Sendable (Notification) -> Void = { [weak self] _ in
            MainActor.assumeIsolated {
                for w in self?.controller?.canvasWindows ?? [] { (w.contentPane as? TerminalPane)?.networkCameBack() }
            }
        }
        NotificationCenter.default.addObserver(forName: NetworkWatch.cameBack, object: nil, queue: .main, using: again)
        NSWorkspace.shared.notificationCenter.addObserver(forName: NSWorkspace.didWakeNotification, object: nil,
                                                          queue: .main, using: again)
    }

    private func poll() {
        guard let controller else { return }
        var seen: [String: [String]] = [:]
        for w in controller.canvasWindows {
            guard let pane = w.contentPane as? TerminalPane else { continue }
            // Asleep: Claude is gone; it comes back on waking and is heard again.
            if pane.isFrozen { w.jobsText = nil; claudeSeen.remove(w.id); pane.stopRemoteTalk(); continue }
            w.sshHost = pane.sshHost()
            pane.followRemoteTalk()
            if !w.isLocked { pane.reconnectDroppedSSH(networkUp: NetworkWatch.shared.isUp) }
            if !w.isLocked { pane.restartCodexAfterUpdate() }
            // Claude's own agents run inside its process: read from its file.
            let details = pane.agentJobDetails() + pane.runningSubagents().map {
                (name: Self.agentName, job: RunningJob(command: $0.description, since: $0.since, agent: true))
            }
            let now = details.map(\.name)
            // Locked and quiet for 5 minutes with nothing running: unload
            // it, the screen stays (`TerminalPane.unload`).
            if w.isLocked, now.isEmpty, w.agentState != .working,
               Date().timeIntervalSince(pane.lastOutputAt) > Self.unloadAfter {
                controller.persistScrollbacks()
                pane.unload()
                w.jobsText = nil
                Log.info("window", "terminal \(w.id.prefix(8)) frozen (locked, idle)")
                Telemetry.shared.track("terminal_freeze", [:])
                controller.windowMetadataChanged()
                continue
            }
            seen[w.id] = now
            if pane.runsClaude {
                if claudeSeen.insert(w.id).inserted { RemoteBridge.shared.claudeAppeared(w) }
            } else {
                claudeSeen.remove(w.id)
            }
            let before = lastSeen[w.id] ?? []
            // Names present in both polls, as a multiset.
            var pool = before
            let steady = details.filter { d in
                guard let i = pool.firstIndex(of: d.name) else { return false }
                pool.remove(at: i)
                return true
            }
            // What it waits on through Qeepl, named; and the working dots
            // never without a chip that says why.
            let shown = Self.shown(steady, waits: AgentWaits.shared.jobs(for: w.id), reason: w.busyReason)
            w.setJobs(shown.map(\.job), text: Self.label(shown.map(\.name)))
        }
        lastSeen = seen
    }

    /// Before the words of a wait among the names (`AgentWaits`).
    static let waitMark = "\u{2}"

    /// The chip's pills: the commands and agents, what it waits on, and
    /// with none of those, why the window works at all.
    static func shown(_ steady: [(name: String, job: RunningJob)], waits: [RunningJob],
                      reason: RunningJob?) -> [(name: String, job: RunningJob)] {
        var shown = steady + waits.map { (name: waitMark + $0.command, job: $0) }
        if shown.isEmpty, let reason { shown = [(name: waitMark + reason.command, job: reason)] }
        return shown
    }

    /// The name a running agent of Claude's goes by among the commands.
    static let agentName = "\u{1}agent"

    /// The chip's words: a command first, then Claude's agents, then a wait.
    static func label(_ jobs: [String]) -> String? {
        guard !jobs.isEmpty else { return nil }
        if let first = jobs.first(where: { $0 != agentName && !$0.hasPrefix(waitMark) }) {
            let name = String(first.prefix(18))
            return jobs.count == 1 ? L("%@ running", name) : L("%@ +%d running", name, jobs.count - 1)
        }
        let agents = jobs.filter { $0 == agentName }.count
        if agents > 0 {
            let words = agents == 1 ? L("agent running") : L("%d agents running", agents)
            return agents == jobs.count ? words : L("%@ +%d", words, jobs.count - agents)
        }
        let words = String(jobs[0].dropFirst().prefix(28))
        return jobs.count == 1 ? words : L("%@ +%d", words, jobs.count - 1)
    }
}
