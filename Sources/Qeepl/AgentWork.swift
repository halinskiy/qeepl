import Foundation

/// What an agent still does after its turn (0.4.173): a restart
/// for an update kills it. 24.11 the installer saw only "the turn is over" and
/// restarted both Macs under another agent: its frontend gate on the Pro and
/// its wait for the dev deploy died, and the resumed agent then sat idle for
/// four hours because nothing woke it.
///
/// Work: background commands of its claude (Bash `run_in_background`, a
/// Monitor: a CI or gate wait, `qeeplctl remote-run`, a test) and subagents
/// that took a step lately. Not work: waits for the person and things that
/// run for good, or no Mac would ever update: `qeeplctl note-watch` sits in
/// the background of every docked Claude, and a dev server, `caffeinate` or
/// `tail -f` never ends. A background command older than `foreverAfter`
/// counts as one of those.
enum AgentWork {
    static let foreverAfter: TimeInterval = 3 * 3600
    /// A subagent's steps (tool calls) come every few seconds to a minute;
    /// none for this long and it has finished or stalled.
    static let subagentQuietAfter: TimeInterval = 5 * 60

    /// Commands that run until someone stops them.
    static let runsForever: Set<String> = ["caffeinate", "vite", "next", "http-server", "serve"]
    /// Pipe helpers around a wait (`note-watch … | tail -3`).
    static let helpers: Set<String> = ["tail", "head", "cat", "grep", "tee", "sed", "awk"]

    /// One background shell of an agent, by the argv of the processes it runs
    /// right now and its age: is it work an update must wait for?
    static func isWork(_ processes: [[String]], age: TimeInterval) -> Bool {
        guard !processes.isEmpty, age < foreverAfter, !isGitMonitor(processes) else { return false }
        var waits = false
        for argv in processes {
            let exe = ((argv.first ?? "") as NSString).lastPathComponent
            let args = Array(argv.dropFirst())
            if exe == "qeeplctl", ["note-watch", "note-wake"].contains(args.first ?? "") { waits = true; continue }
            if runsForever.contains(exe) { return false }
            if exe == "tail", args.contains(where: { $0 == "-f" || $0 == "-F" || $0.hasPrefix("-f") }) { return false }
            if ["npm", "pnpm", "yarn", "bun"].contains(exe),
               args.contains(where: { ["dev", "start", "serve", "preview"].contains($0) }) { return false }
            if helpers.contains(exe) { continue }
            return true
        }
        // Only a wait for the person and its pipe helpers; helpers alone are
        // a moment of a bigger command, still work.
        return !waits
    }

    /// Claude Code's own `git fsmonitor--daemon run`, one per repository it
    /// touched, with the `sh` that ends it when Claude closes. It watches
    /// files for git and runs until Claude quits: not the agent's work. 12.12
    /// Qeepl Temp showed "13" in its header with nothing to do, a column of
    /// these git commands from 17 hours to 2 days old.
    static func isGitMonitor(_ processes: [[String]]) -> Bool {
        !processes.isEmpty && processes.allSatisfy { $0.contains("fsmonitor--daemon") }
    }

    /// A background shell that only waits for the person: Qeepl's own
    /// waker (`qeeplctl note-wake`, every docked Claude since 0.4.216) or
    /// `note-watch`, with its pipe helpers. Not a job: with it counted, a
    /// docked agent's window never fell asleep and a locked one kept its
    /// Claude (29.11, LFE held 350 MB for 19 hours).
    static func isWait(_ processes: [[String]]) -> Bool {
        var waits = false
        for argv in processes {
            let exe = ((argv.first ?? "") as NSString).lastPathComponent
            let args = Array(argv.dropFirst())
            if exe == "qeeplctl", ["note-watch", "note-wake"].contains(args.first ?? "") { waits = true; continue }
            if helpers.contains(exe) { continue }
            return false
        }
        return waits
    }

    /// A background shell running only Qeepl's own waits (a note waiter,
    /// `partner wait`, `partner say --wait`, `remote-run`) with their pipe
    /// helpers: Qeepl names these itself in the jobs chip (`AgentWaits`), so
    /// the bare "qeeplctl" command is left out of it.
    static func namedByQeepl(_ processes: [[String]]) -> Bool {
        var any = false
        for argv in processes {
            let exe = ((argv.first ?? "") as NSString).lastPathComponent
            let args = Array(argv.dropFirst())
            if exe == "qeeplctl" {
                switch args.first ?? "" {
                case "note-watch", "note-wake", "remote-run": any = true; continue
                case "partner" where args.contains("wait") || args.contains("--wait"): any = true; continue
                default: return false
                }
            }
            if helpers.contains(exe) { continue }
            return false
        }
        return any
    }

    static func subagentActive(lastStep: Date?, now: Date = Date()) -> Bool {
        guard let lastStep else { return false }
        return now.timeIntervalSince(lastStep) < subagentQuietAfter
    }

    /// The first prompt of a Claude whose work a restart cut (`wake` saved
    /// with the session): without it the resumed agent waits at its prompt
    /// for nobody. Appended to `claude --resume <id>` (its optional prompt
    /// argument); other commands stay as they are.
    static func waking(_ command: String?, wake: String?) -> String? {
        guard let command, let wake, !wake.isEmpty, TerminalPane.claudeCommand(command) != nil else { return command }
        return command + " " + TerminalPane.shellQuote(wakeMessage(wake))
    }

    /// My words (24.11): "I interrupted you, sorry, go on if you did not
    /// finish". Also typed after the trust dialog when the resume prompt was lost.
    static func wakeMessage(_ wake: String) -> String {
        "Извини, я прервал тебя перезапуском Qeepl (\(wake)): ход, фоновые команды и субагенты оборвались. "
            + "Если ты не всё закончил, продолжай: проверь, что успело закончиться, и запусти оборванное заново."
    }
}
