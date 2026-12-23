import AppKit

/// 24.11: after a restart the resumed agents never went on. Claude
/// Code asked again whether to trust the folder (in the home folder "Yes
/// lasts for this session only"), its choice stood on "No, exit", nobody
/// answered, and three hours later the idle window was locked. A Claude that
/// Qeepl starts again itself (a restore, an unlock) gets "Yes" picked for it
/// in its first two minutes: it ran in that same folder before the restart.
/// One whose work the restart cut is then told so, unless its resume prompt
/// already set it to work.
enum RestoreTrust {
    /// How long a dialog is answered after it first shows. Counted from the
    /// dialog, not from the start: on a loaded Mac Claude drew it after the
    /// two minutes, and nobody answered it (03.12 on the Pro).
    static let window: TimeInterval = 120
    /// The program is not up this long after the start: the header says so.
    static let stuckAfter: TimeInterval = 180
    /// How long the start is watched at most.
    static let watchLimit: TimeInterval = 1800
    /// After "Yes", this long for the resume prompt to start the agent
    /// before the message is typed.
    static let promptGrace: TimeInterval = 8
    /// Claude Code drops keys that come right after the dialog opens (a guard
    /// against a stray Enter): 0.7 s after it opened, and 1 s after any key it
    /// dropped (2.1.337: `ide=700`, `iTe=1000`). The first key waits `settle`,
    /// the next one `keyGap` once the first was taken, and `retryAfter` when
    /// the screen shows a key was dropped. 25.11 on the Pro four presses in
    /// four seconds all fell into that window and the dialog stayed on "No,
    /// exit"; 07.12 two seconds before the first key and one and a half
    /// between keys made each window wait seven seconds.
    static let settle: TimeInterval = 1
    static let keyGap: TimeInterval = 0.35
    static let retryAfter: TimeInterval = 1.5
    /// How often the screen is looked at while the program starts.
    static let tick: TimeInterval = 0.25
    /// Presses before giving up (two items; the rest covers dropped keys).
    static let maxDowns = 12
    static let marker = "── restored ──"

    enum Step: Equatable { case wait, down, confirm }

    /// What the new process drew: the screen below the restored history.
    /// The old screen can hold a trust dialog of its own (it was on screen
    /// when the window was saved), and it must not be answered.
    static func fresh(_ screen: String) -> String {
        guard let r = screen.range(of: marker, options: .backwards) else { return screen }
        return String(screen[r.upperBound...])
    }

    static func isDialog(_ screen: String) -> Bool {
        let s = screen.lowercased()
        return s.contains("yes, i trust this folder") && s.contains("enter to confirm")
    }

    /// Another question of Claude's before its box is up ("Resume this
    /// conversation?" over a long one left for hours): the person's to answer.
    /// A menu with its line of keys at the very bottom; the old conversation
    /// Claude prints on its way up can hold a numbered list, and has no such line.
    static func isQuestion(_ screen: String) -> Bool {
        let rows = fresh(screen).components(separatedBy: "\n")
        return !isDialog(fresh(screen)) && ClaudeScreen.panelInPlaceOfBox(rows) != nil && AskScreen.optionRun(rows.suffix(40).map(AskScreen.clean)) != nil
    }

    static func yesChosen(_ screen: String) -> Bool {
        screen.split(separator: "\n").contains { line in
            let t = line.trimmingCharacters(in: .whitespaces)
            return t.hasPrefix("❯") && t.contains("Yes, I trust this folder")
        }
    }

    static func step(_ screen: String) -> Step {
        let new = fresh(screen)
        guard isDialog(new) else { return .wait }
        return yesChosen(new) ? .confirm : .down
    }

    static func isWorking(_ screen: String) -> Bool { fresh(screen).contains("esc to interrupt") }

    /// Claude is up and waits at its input.
    static func atPrompt(_ screen: String) -> Bool {
        let new = fresh(screen)
        return !isDialog(new) && !isQuestion(new) && (new.contains("shift+tab") || new.contains("? for shortcuts"))
    }

    /// Claude drew its own screen: its input, or it works.
    static func claudeIsUp(_ screen: String) -> Bool { atPrompt(screen) || isWorking(screen) }

    /// Codex drew its input or its menu.
    static func codexIsUp(_ screen: String) -> Bool {
        CodexScreen.bottom(fresh(screen).components(separatedBy: "\n")) != .none
    }
}

/// How a program Qeepl started in a terminal (a restore, a wake) is getting
/// on until it draws its own screen: the header shows it (`TitlebarView.start`).
enum ProgramStart: Equatable {
    /// Not up yet: a spinner.
    case starting
    /// Its folder trust question is on the screen.
    case asking
    /// Another question of the program's is, and the person answers it.
    case question
    /// Not up after `RestoreTrust.stuckAfter`.
    case stuck
    /// It ended before it drew its screen (an error, a session not found).
    case exited
}

/// Watches a program Qeepl started in a terminal until it is up: answers
/// Claude's trust dialog, then tells a cut agent to go on, and reports how
/// the start goes (`onPhase`). Reads the screen once a second; ends by itself.
final class RestoreTrustWatch {
    private let screen: () -> String
    private let send: (String) -> Void
    private let frozen: () -> Bool
    private let message: String?
    private let label: String
    private let started: Date
    /// The program drew its screen.
    private let isUp: (String) -> Bool
    /// The program Qeepl started still runs in the terminal.
    private let running: () -> Bool
    /// The person typed in the terminal since the start: a dialog is theirs then.
    private let touched: () -> Bool
    /// Only Claude asks to trust the folder.
    private let answers: Bool
    private var downs = 0
    private var confirmedAt: Date?
    /// When the dialog was first seen and when it last showed up, when a key last went.
    private var firstDialogAt: Date?
    private var dialogAt: Date?
    private var keyAt: Date?
    private var lastStep: RestoreTrust.Step?
    private var sawRunning = false
    /// It was up once: what happens after is no longer its start.
    private var wasUp = false
    private var timer: Timer?
    private(set) var finished = false
    private(set) var phase: ProgramStart? = .starting {
        didSet { if phase != oldValue { onPhase?(phase) } }
    }
    var onPhase: ((ProgramStart?) -> Void)?

    init(label: String, message: String?, now: Date = Date(), screen: @escaping () -> String,
         send: @escaping (String) -> Void, frozen: @escaping () -> Bool,
         isUp: @escaping (String) -> Bool = RestoreTrust.claudeIsUp, running: @escaping () -> Bool = { true },
         touched: @escaping () -> Bool = { false }, answers: Bool = true, timer: Bool = true) {
        self.label = label
        self.message = message
        self.started = now
        self.screen = screen
        self.send = send
        self.frozen = frozen
        self.isUp = isUp
        self.running = running
        self.touched = touched
        self.answers = answers
        guard timer else { return }
        let t = Timer(timeInterval: RestoreTrust.tick, repeats: true) { [weak self] _ in self?.tick() }
        RunLoop.main.add(t, forMode: .common)
        self.timer = t
    }

    deinit { timer?.invalidate() }

    func stop() {
        finished = true
        timer?.invalidate()
        timer = nil
    }

    /// Done watching: up, or given up on, with what the header keeps showing.
    private func end(_ last: ProgramStart?) {
        phase = last
        stop()
    }

    func tick(now: Date = Date()) {
        guard !finished else { return }
        // A locked window does not run; an unlock starts a watch of its own.
        guard !frozen() else { return end(nil) }
        let text = screen()
        let up = isUp(text) || wasUp
        wasUp = up
        if !up {
            if running() {
                sawRunning = true
            } else if sawRunning {
                // Back at the shell before it drew its screen.
                Log.info("window", "restore: \(label) ended before it was up")
                return end(.exited)
            }
        }
        let dialog = answers && RestoreTrust.isDialog(RestoreTrust.fresh(text))
        let late = now.timeIntervalSince(started) >= RestoreTrust.stuckAfter
        phase = up ? nil : dialog ? .asking : answers && RestoreTrust.isQuestion(text) ? .question : late ? .stuck : .starting
        guard now.timeIntervalSince(started) < RestoreTrust.watchLimit else { return end(phase) }
        guard answers else {
            if up { stop() }
            return
        }
        if let at = confirmedAt {
            if RestoreTrust.isDialog(RestoreTrust.fresh(text)) {
                // The Enter was dropped: try again after a pause.
                if now.timeIntervalSince(at) >= RestoreTrust.retryAfter { confirmedAt = nil }
                return
            }
            // The resume prompt went in: the agent works on its own.
            if RestoreTrust.isWorking(text) { return stop() }
            guard now.timeIntervalSince(at) >= RestoreTrust.promptGrace, RestoreTrust.atPrompt(text) else { return }
            if let message {
                send(message)
                let send = self.send
                DispatchQueue.main.asyncAfter(deadline: .now() + 0.3) { send("\r") }
                Log.info("window", "restore: told \(label) it was cut")
            }
            return stop()
        }
        let step = RestoreTrust.step(text)
        if step == .wait {
            dialogAt = nil
            // Up without asking (a trusted folder): its resume prompt does the rest.
            if up { stop() }
            return
        }
        // The dialog is the person's once they typed here, and after its
        // own two minutes Qeepl leaves it to them.
        let first = firstDialogAt ?? now
        firstDialogAt = first
        guard !touched(), now.timeIntervalSince(first) < RestoreTrust.window else { return }
        // Keys only once the dialog has settled, one at a time.
        let seen = dialogAt ?? now
        dialogAt = seen
        // The same step again after a key: Claude dropped it, wait out its guard.
        let gap = step == lastStep ? RestoreTrust.retryAfter : RestoreTrust.keyGap
        guard now.timeIntervalSince(seen) >= RestoreTrust.settle,
              keyAt.map({ now.timeIntervalSince($0) >= gap }) ?? true else { return }
        keyAt = now
        lastStep = step
        switch step {
        case .down:
            guard downs < RestoreTrust.maxDowns else {
                Log.error("window", "restore: \(label) trust dialog, Yes never got chosen")
                return stop()
            }
            downs += 1
            send("\u{1b}[B")
        case .confirm:
            send("\r")
            confirmedAt = now
            Log.info("window", "restore: \(label) trusts its folder again")
        case .wait:
            break
        }
    }
}
