import Foundation

/// What an agent waits on through Qeepl itself, for its jobs chip (10.12: a
/// window lit its working dots with no chip while its agent sat on
/// `qeeplctl partner wait`). The waits are Qeepl's own requests, so Qeepl
/// names them: work handed to a docked terminal (`Errands`), the docked note
/// (note-wake and note-watch ask every 3 s) and a command run on the other Mac
/// (`remote-run`). A wait stays out of `AgentWork`: it does not keep a window
/// awake or hold an update.
@MainActor
final class AgentWaits {
    static let shared = AgentWaits()
    /// A note waiter asks every 3 s; quiet this long and it has gone.
    static let gone: TimeInterval = 10
    /// A run the other Mac never reported the end of.
    static let runsAtMost: TimeInterval = 6 * 3600
    private var noteWaits: [String: (since: Date, seen: Date)] = [:]

    /// A terminal's agent asked for its docked note's answers.
    func noteWatched(by window: String, now: Date = Date()) {
        let last = noteWaits[window]
        let since = last.flatMap { now.timeIntervalSince($0.seen) < Self.gone ? $0.since : nil } ?? now
        noteWaits[window] = (since, now)
    }

    func reset() { noteWaits = [:] }

    /// One pill a wait, for a terminal window.
    func jobs(for window: String, now: Date = Date()) -> [RunningJob] {
        var out: [RunningJob] = []
        var partners = Set<String>()
        for e in Errands.shared.errands(of: window) where partners.insert(e.partnerID).inserted {
            out.append(RunningJob(command: L("Waiting for %@", CanvasViewController.agentName(e.partner)),
                                  since: e.at, words: true))
        }
        let runs = RemoteClient.shared.runs.values
            .filter { $0.caller == window && ["starting", "running"].contains($0.state)
                && now.timeIntervalSince($0.started) < Self.runsAtMost }
            .sorted { $0.started < $1.started }
        for r in runs {
            out.append(RunningJob(command: L("On %@: %@", r.host, r.command), since: r.started, words: true))
        }
        if let w = noteWaits[window], now.timeIntervalSince(w.seen) < Self.gone {
            out.append(RunningJob(command: L("Waiting for the note"), since: w.since, words: true))
        }
        return out
    }
}
