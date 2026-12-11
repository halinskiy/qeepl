import AppKit
import SwiftTerm

extension CanvasViewController {
    // MARK: - Session

    func snapshot(codexHome: URL = FileManager.default.homeDirectoryForCurrentUser) -> SessionData {
        // Mirrors of another Mac's terminals are view-only; they never
        // belong to this canvas's saved session.
        var wins = canvasWindows.filter { !$0.isMirror }.map { w -> SessionWindow in
            var s = SessionWindow(id: w.id, type: w.kind.rawValue,
                                  x: w.frame.minX, y: w.frame.minY,
                                  w: w.frame.width, h: w.frame.height,
                                  title: w.title, url: nil, cwd: nil, text: nil)
            if w.isLocked { s.locked = true }
            s.claude = w.claudeStatus
            if let t = w.contentPane as? TerminalPane {
                s.cwd = t.currentWorkingDirectory()
                s.resume = t.isFrozen ? t.frozenCommand : t.resumableCommand()
                if s.resume != nil { s.wake = agentWorkReason(w) }
            }
            if let n = w.contentPane as? NotePane {
                s.text = n.text
                s.color = n.colorId
                s.created = n.createdAt.timeIntervalSince1970
                s.agent = n.agentNote
            }
            return s
        }
        session.preserveCodexConversations(&wins, home: codexHome)
        assignAgentSessions(&wins, home: codexHome)
        wins += textItems.filter { !$0.isMirror }.map { t in
            SessionWindow(id: t.id, type: "text",
                          x: t.frame.minX, y: t.frame.minY,
                          w: t.frame.width, h: t.frame.height,
                          title: nil, url: nil, cwd: nil, text: t.text)
        }
        let liveIDs = Set(wins.map(\.id))
        wins += restoringWindows.filter { !liveIDs.contains($0.id) }
        let cam = camera()
        let saved = Set(wins.map(\.id))
        // A pair with a window of the other Mac is kept too (0.4.144): after
        // a restart it waits for that mirror and docks again by itself.
        func kept(_ l: TerminalLink) -> Bool {
            let here = [l.a, l.b].filter { saved.contains($0) }.count
            return here == 2 || (here == 1 && [l.a, l.b].contains { $0.hasPrefix("mirror-") })
        }
        var pairs: [[String]] = []
        for l in links + dormantLinks.map(\.link) where kept(l) && !pairs.contains([l.a, l.b]) { pairs.append([l.a, l.b]) }
        return SessionData(windows: wins, cameraX: cam.center.x, cameraY: cam.center.y,
                           zoom: cam.zoom, gridGap: Double(CanvasGrid.gap),
                           links: pairs.isEmpty ? nil : pairs)
    }

    // MARK: - Agent session matching

    func resumeForThaw(_ window: CanvasWindowView,
                       home: URL = FileManager.default.homeDirectoryForCurrentUser) -> String? {
        guard let pane = window.contentPane as? TerminalPane else { return nil }
        var record = [SessionWindow(id: window.id, type: "terminal",
            x: window.frame.minX, y: window.frame.minY, w: window.frame.width, h: window.frame.height,
            title: window.title, url: nil, cwd: pane.startCwd, text: nil, resume: pane.frozenCommand)]
        session.preserveCodexConversations(&record, home: home)
        return record.first?.resume
    }

    /// Pins each resumable Claude agent to ITS conversation. `claude --continue`
    /// reopens the newest conversation OF THE FOLDER, and every terminal here
    /// lives in ~: after one update restart, ten terminals all opened the
    /// same chat. A transcript's mtime tracks the terminal's own last output
    /// (the CLI writes as it prints), so matching the two by closeness hands
    /// every window its own session id, each id used once.
    private func assignAgentSessions(_ wins: inout [SessionWindow], home: URL) {
        var claudeGroups: [URL: [(index: Int, at: Date)]] = [:]
        // Every conversation already pinned, frozen windows included: they
        // have no live process to ask, and missing them let the guess below
        // hand a frozen window's conversation to a second window (0.4.74).
        var knownIDs = Set(wins.compactMap { $0.resume.flatMap(Self.pinnedClaudeID) })
        defer { Self.dropDuplicateResumes(&wins) }
        for (i, s) in wins.enumerated() {
            guard let r = s.resume,
                  let w = canvasWindows.first(where: { $0.id == s.id }),
                  let pane = w.contentPane as? TerminalPane else { continue }
            if let known = pane.knownClaudeSession() { knownIDs.insert(known) }
            if TerminalPane.isBareClaudeContinue(r),
               let known = pane.knownClaudeSession() {
                // Exact id from the hooks or the launch argv: the mtime
                // guess swapped conversations between windows (0.4.19).
                wins[i].resume = r.replacingOccurrences(of: "--continue", with: "--resume " + known)
                knownIDs.insert(known)
            } else if TerminalPane.isBareClaudeContinue(r),
               let cwd = pane.resumableChildCwd() {
                claudeGroups[Self.claudeProjectsDirectory(for: r, cwd: cwd, home: home), default: []]
                    .append((index: i, at: pane.lastOutputAt))
            } else if r == "codex resume --last" {
                // There is no exact association with this window. Codex
                // rollouts include other windows and subagents; mtime is
                // not proof. Restore the shell and history instead.
                wins[i].resume = nil
            }
        }
        guard !claudeGroups.isEmpty else { return }
        for (dir, cands) in claudeGroups {
            let free = Self.cachedTranscripts(in: dir).filter { !knownIDs.contains($0.id) }
            matchSessions(cands, transcripts: free, wins: &wins) { id, old in
                old.replacingOccurrences(of: "--continue", with: "--resume " + id)
            }
        }
    }

    /// Transcript listings for the save path, cached for 30 s and refreshed
    /// off the main thread. `snapshot()` runs on every debounced session save
    /// (1.2 s after any camera move), and weeks of agent work grow these
    /// folders to thousands of files: a recursive stat walk per save froze
    /// the UI progressively. A save that catches the cache empty keeps the
    /// bare `--continue`; the 30 s heartbeat re-saves with ids, and a crash
    /// in that window is healed on restore by rescueDuplicateResumes.
    private static var transcriptCache: [String: (at: Date, items: [(id: String, mtime: Date)])] = [:]
    private static var transcriptRefreshing: Set<String> = []

    private static func cachedTranscripts(in dir: URL) -> [(id: String, mtime: Date)] {
        let key = dir.path
        let cached = transcriptCache[key]
        if let cached, Date().timeIntervalSince(cached.at) < 30 { return cached.items }
        if !transcriptRefreshing.contains(key) {
            transcriptRefreshing.insert(key)
            DispatchQueue.global(qos: .utility).async {
                let items = transcripts(in: dir)
                DispatchQueue.main.async {
                    transcriptCache[key] = (Date(), items)
                    transcriptRefreshing.remove(key)
                }
            }
        }
        return cached?.items ?? []
    }

    /// Restore-side rescue: a session saved by an OLDER build (or before an
    /// agent's transcript settled) can carry several bare `--continue` /
    /// `resume --last` commands: they would all reopen the same newest
    /// conversation. Claude retains its project-based transcript matching;
    /// unbound Codex windows keep their shell/history without guessing.
    func rescueDuplicateResumes(_ wins: inout [SessionWindow],
                                home: URL = FileManager.default.homeDirectoryForCurrentUser) {
        session.preserveCodexConversations(&wins, home: home)
        var claudeGroups: [URL: [(index: Int, at: Date)]] = [:]
        for (i, s) in wins.enumerated() {
            guard let r = s.resume else { continue }
            let at = session.scrollbackMtime(for: s.id) ?? .distantPast
            if TerminalPane.isBareClaudeContinue(r) {
                let dir = Self.claudeProjectsDirectory(for: r, cwd: s.cwd ?? NSHomeDirectory(), home: home)
                claudeGroups[dir, default: []].append((index: i, at: at))
            } else if r == "codex resume --last" {
                wins[i].resume = nil
            }
        }
        let pinned = Set(wins.compactMap { $0.resume.flatMap(Self.pinnedClaudeID) })
        for (dir, cands) in claudeGroups where cands.count > 1 {
            Log.info("session", "rescuing \(cands.count) duplicate claude --continue in \(dir.path)")
            matchSessions(cands, transcripts: Self.transcripts(in: dir).filter { !pinned.contains($0.id) },
                          wins: &wins) { id, old in
                old.replacingOccurrences(of: "--continue", with: "--resume " + id)
            }
        }
        // A bare --continue left over reopens the folder's NEWEST
        // conversation, usually another window's: shell and history instead.
        for i in wins.indices {
            if let r = wins[i].resume, r.hasSuffix("--continue"), r.contains("claude") {
                Log.info("session", "window \(wins[i].id.prefix(8)) has no known conversation; resume dropped")
                wins[i].resume = nil
            }
        }
        Self.dropDuplicateResumes(&wins)
    }

    /// Where the transcripts of a saved Claude command live: its profile's
    /// `projects/<slug>` (`CLAUDE_CONFIG_DIR=… claude`, 0.4.143), else ~/.claude's.
    static func claudeProjectsDirectory(for resume: String, cwd: String, home: URL) -> URL {
        let base = TerminalPane.claudeCommand(resume)?.configDirectory.map { URL(fileURLWithPath: $0) }
            ?? home.appendingPathComponent(".claude")
        return base.appendingPathComponent("projects/" + claudeProjectSlug(cwd))
    }

    /// The conversation id of a `claude … --resume <uuid>` command.
    static func pinnedClaudeID(_ resume: String) -> String? {
        let parts = resume.split(separator: " ")
        guard resume.contains("claude"), let i = parts.firstIndex(of: "--resume"), i + 1 < parts.count,
              UUID(uuidString: String(parts[i + 1])) != nil else { return nil }
        return String(parts[i + 1])
    }

    /// One conversation, one window. Two windows resuming the same id both
    /// opened it after every restart, so the canvas grew "duplicate"
    /// terminals and a conversation seemed to jump between places. The
    /// first keeps it; the others come back as their shell and history.
    static func dropDuplicateResumes(_ wins: inout [SessionWindow]) {
        var seen: Set<String> = []
        for i in wins.indices {
            guard let id = wins[i].resume.flatMap(pinnedClaudeID) else { continue }
            if seen.insert(id).inserted { continue }
            Log.info("session", "window \(wins[i].id.prefix(8)) shared conversation \(id.prefix(8)); resume dropped")
            wins[i].resume = nil
        }
    }

    func matchSessions(_ cands: [(index: Int, at: Date)],
                               transcripts: [(id: String, mtime: Date)],
                               wins: inout [SessionWindow],
                               rewrite: (String, String) -> String) {
        guard !transcripts.isEmpty else { return }
        var free = transcripts
        // The most recently active terminal picks first: its match is the
        // sharpest (output and transcript written moments apart).
        for c in cands.sorted(by: { $0.at > $1.at }) {
            guard !free.isEmpty else { break }
            let best = free.enumerated().min {
                abs($0.element.mtime.timeIntervalSince(c.at)) < abs($1.element.mtime.timeIntervalSince(c.at))
            }!
            if let old = wins[c.index].resume {
                wins[c.index].resume = rewrite(best.element.id, old)
            }
            free.remove(at: best.offset)
        }
    }

    /// Claude Code's project folder name for a cwd: every non-alphanumeric
    /// character becomes "-" ("/Users/you" → "-Users-you").
    private static func claudeProjectSlug(_ path: String) -> String {
        String(path.map { $0.isLetter || $0.isNumber ? $0 : "-" })
    }

    /// Recent transcript files (id = the UUID in the basename), newest first.
    /// Recurses through the project directory, keeps the last 7 days.
    private static func transcripts(in dir: URL) -> [(id: String, mtime: Date)] {
        let fm = FileManager.default
        guard let walker = fm.enumerator(at: dir, includingPropertiesForKeys: [.contentModificationDateKey],
                                         options: [.skipsHiddenFiles]) else { return [] }
        let cutoff = Date().addingTimeInterval(-7 * 86_400)
        var out: [(String, Date)] = []
        for case let url as URL in walker {
            guard url.pathExtension == "jsonl" else { continue }
            let base = url.deletingPathExtension().lastPathComponent
            let candidate = String(base.suffix(36))
            guard UUID(uuidString: candidate) != nil,
                  let mtime = try? url.resourceValues(forKeys: [.contentModificationDateKey]).contentModificationDate,
                  mtime > cutoff else { continue }
            out.append((candidate, mtime))
        }
        return out.sorted { $0.1 > $1.1 }
    }

    func scheduleSessionSave() {
        guard !didShutdown, restoringFrames.isEmpty else { return }
        session.scheduleSave { [weak self] in
            self?.snapshot() ?? SessionData(windows: [], cameraX: 0, cameraY: 0, zoom: 1)
        }
    }

    /// Writes every terminal's output ring to disk (skipping clean ones), so
    /// a restored canvas shows its history instead of blank prompts. The ring
    /// snapshots are taken on the main thread (Data is copy-on-write), the
    /// writes happen off it: ten busy agents × 256 KB every 30 s stalled the
    /// UI measurably when written synchronously.
    func persistScrollbacks(sync: Bool = false) {
        // full: the ring replaces the file (first save, big burst, or the
        // file grew past twice the ring); otherwise just the new bytes.
        var writes: [(id: String, ring: Data, delta: Data?)] = []
        let cap = SessionStore.scrollbackCap
        for w in canvasWindows where w.kind == .terminal {
            guard let t = w.contentPane as? TerminalPane, t.scrollbackDirty else { continue }
            let delta = t.totalOutput - t.savedOutput
            let ring = t.outputRing
            let full = t.savedOutput == 0 || delta >= UInt64(cap) || delta > UInt64(ring.count)
            writes.append((w.id, ring, full ? nil : Data(ring.suffix(Int(delta)))))
            t.savedOutput = t.totalOutput
            t.scrollbackDirty = false
        }
        guard !writes.isEmpty else { return }
        let store = session
        let work = {
            for (id, ring, delta) in writes {
                if let delta, store.scrollbackSize(for: id) + delta.count <= 2 * cap {
                    store.appendScrollback(delta, for: id)
                } else {
                    // First save, a burst bigger than the ring, or the file
                    // doubled: compact it back to the ring.
                    store.saveScrollback(ring, for: id)
                }
            }
        }
        // Serial queue: appends and rewrites of one file never interleave.
        // On quit the process dies right after: write before returning.
        if sync {
            SessionStore.scrollbackQueue.sync(execute: work)
        } else {
            SessionStore.scrollbackQueue.async(execute: work)
        }
    }

    /// 30 s heartbeat: flush scrollbacks, and save the session when what is
    /// running in a terminal changed (a claude started or quit): the camera
    /// debounce alone would miss that, and a crash would restore stale state.
    func periodicPersist() {
        guard !didShutdown else { return }
        persistScrollbacks()
        // Resume signature can only change when a shell printed something (a
        // claude starting or exiting always prints at least a prompt). On a
        // quiet canvas this guard skips the expensive part: resumableCommand
        // walks the kernel process table per terminal (KERN_PROC_ALL copies
        // the whole table out), which was the only real CPU burn at idle.
        let terminals = canvasWindows.compactMap { w -> TerminalPane? in
            w.kind == .terminal ? w.contentPane as? TerminalPane : nil
        }
        let outputSince = terminals.contains { $0.lastOutputAt > lastPersistAt }
        lastPersistAt = Date()
        guard outputSince || terminals.count != lastPersistTerminalCount else { return }
        lastPersistTerminalCount = terminals.count
        let sig = terminals.map { $0.resumableCommand() ?? "" }.joined(separator: "|")
        if sig != lastResumeSignature {
            lastResumeSignature = sig
            scheduleSessionSave()
        }
    }
}
