import Darwin
import Foundation
import PtyKeep

/// Qeepl's side of the keeper that lets terminals outlive a quit, an update
/// or a crash (0.4.195, see `PtyKeep`). Every shell Qeepl starts is handed to
/// the keeper (`keep`); a closed window takes it back (`drop`); the next
/// launch takes every pty still alive (`claim`) before the canvas restores,
/// and a restored terminal reads on from its live shell instead of starting
/// a new one. Qeepl holds the keeper's lease for its whole life: the keeper
/// reads the ptys only once that connection closes.
final class PtyKeeper {
    static let shared = PtyKeeper()

    /// Off in unit tests (no keeper may outlive `swift test`) and without
    /// `qeeplctl` next to the app.
    var enabled: Bool
    let socketPath: String
    /// Internal for tests, which hold it up.
    let queue = DispatchQueue(label: "qeepl.pty-keeper", qos: .userInitiated)
    /// Sessions taken at launch and not claimed by a window yet (main).
    private var collected: [String: Live]?
    /// Every live shell handed to the keeper, with our own copy of its pty,
    /// so a keeper that went away can be given them all again (queue).
    private var registry: [String: (pid: pid_t, fd: Int32)] = [:]
    private var lease: Int32 = -1 { didSet { publishLease() } }
    private var leasePid = 0 { didSet { publishLease() } }
    /// `lease` and `leasePid` as main reads them: written on the queue, read
    /// under a lock. Main asked the queue itself (`queue.sync`) and waited
    /// behind a keeper being started or replaced, up to 30 s (26.12 re-review).
    private let leaseLock = NSLock()
    private var leaseSeen = (held: false, pid: 0)
    private func publishLease() { leaseLock.withLock { leaseSeen = (lease >= 0, leasePid) } }
    private var healthTimer: Timer?
    private var warned = false

    struct Live {
        let fd: Int32
        let pid: pid_t
        /// What the shell printed while no Qeepl read it.
        let pending: Data
    }

    init(socketPath: String = SessionStore.directory.appendingPathComponent(PtyKeep.socketName).path,
         enabled: Bool? = nil) {
        self.socketPath = socketPath
        self.enabled = enabled ?? (!Self.underTests && Self.executable != nil)
    }

    static var underTests: Bool { NSClassFromString("XCTestCase") != nil }

    /// The keeper is Qeepl's own executable with `pty-keeper` (0.4.398): a
    /// launchd job of `qeeplctl` had no Full Disk Access, and every program in
    /// a terminal would have lost the permissions given to Qeepl.
    static var executable: String? {
        guard let exe = Bundle.main.executableURL?.path,
              FileManager.default.isExecutableFile(atPath: exe) else { return nil }
        return exe
    }

    /// The launchd job of this folder's keeper.
    var jobLabel: String {
        var h: UInt64 = 0xcbf29ce484222325
        for b in socketPath.utf8 { h = (h ^ UInt64(b)) &* 0x100000001b3 }
        return "com.empq.qeepl.pty-keeper.\(String(h, radix: 16))"
    }

    static var logPath: String { Log.directory.appendingPathComponent("pty-keeper.log").path }

    // MARK: Keep and drop

    /// A new shell: the keeper holds a copy of its pty from now on.
    /// The keeper is up and holds this Qeepl's shells: a restart cuts no
    /// terminal (0.4.206: updates waited hours for agents that a
    /// restart no longer interrupts).
    var keepsShells: Bool {
        guard enabled else { return false }
        return leaseLock.withLock { leaseSeen.held }
    }

    /// The keeper that answers now runs from Qeepl's copy of its own: shells
    /// it starts keep their access through updates.
    var runsFromOwnCopy: Bool {
        guard enabled else { return false }
        let pid = leaseLock.withLock { leaseSeen.held ? leaseSeen.pid : 0 }
        return pid > 0 && !KeeperHome.lostAccess(responsible: pid_t(pid), path: KeeperHome.path(of: pid_t(pid)))
    }

    func keep(id: String, pid: pid_t, fd: Int32) {
        guard enabled, fd >= 0, pid > 0 else { return }
        let copy = dup(fd)
        guard copy >= 0 else { return }
        _ = fcntl(copy, F_SETFD, FD_CLOEXEC)
        startHealthChecks()
        queue.async { [self] in
            if let old = registry[id] { close(old.fd) }
            registry[id] = (pid, copy)
            guard ensureLease(spawn: true) else { return }
            send(id: id, pid: pid, fd: copy)
        }
    }

    /// How long main waits for the keeper to start a shell. A keeper being
    /// started or replaced, or a slow one, held main up to 30 s; past this
    /// the shell starts here and goes to the keeper once it answers (`keep`).
    static let spawnPatience: TimeInterval = 2

    /// A new shell started by the keeper (0.4.398), so it belongs to the
    /// keeper's launchd job and not to this Qeepl. nil when no keeper of this
    /// protocol answers in `spawnPatience`: the caller starts the shell itself.
    func spawnShell(id: String, executable: String, argv: [String], environment: [String],
                    currentDirectory: String, size: winsize) -> (pid: pid_t, fd: Int32)? {
        guard enabled else { return nil }
        startHealthChecks()
        let shell = Self.waitBriefly(on: queue, patience: Self.spawnPatience, work: { [self] wanted -> (pid: pid_t, fd: Int32)? in
            guard ensureLease(spawn: true), wanted() else { return nil }
            let req: [String: Any] = ["op": "spawn", "id": id, "exe": executable, "argv": argv, "env": environment,
                                      "cwd": currentDirectory, "rows": Int(size.ws_row), "cols": Int(size.ws_col),
                                      "xpixel": Int(size.ws_xpixel), "ypixel": Int(size.ws_ypixel)]
            guard let reply = PtyKeep.request(socketPath, req, timeout: 3), reply.obj["ok"] as? Bool == true,
                  let fd = reply.fd, let pid = (reply.obj["pid"] as? NSNumber)?.int32Value, pid > 0 else {
                Log.warn("terminal", "pty keeper did not start a shell for \(id.prefix(8)): starting it here")
                return nil
            }
            let copy = dup(fd)
            if copy >= 0 {
                _ = fcntl(copy, F_SETFD, FD_CLOEXEC)
                if let old = registry[id] { close(old.fd) }
                registry[id] = (pid, copy)
            }
            return (pid, fd)
        }, discard: { [self] late in
            // Came after the shell started here: the keeper's ends, before
            // the `keep` of the one here, which is queued after this.
            Log.warn("terminal", "pty keeper started a shell for \(id.prefix(8)) too late: ended")
            if let entry = registry.removeValue(forKey: id) { close(entry.fd) }
            close(late.fd)
            _ = PtyKeep.request(socketPath, ["op": "drop", "id": id], timeout: 1)
        }, gaveUp: {
            Log.warn("terminal", "pty keeper is slow to start a shell for \(id.prefix(8)): starting it here")
        })
        return shell
    }

    private final class Handoff<T>: @unchecked Sendable {
        let lock = NSLock()
        var value: T?
        var finished = false
        var abandoned = false
    }

    /// Runs `work` on `queue` and waits for it at most `patience`. Given up
    /// on, it runs to its end anyway (`wanted` says false from then on), and
    /// what it still makes goes to `discard`, on the queue.
    static func waitBriefly<T>(on queue: DispatchQueue, patience: TimeInterval,
                               work: @escaping (_ wanted: () -> Bool) -> T?,
                               discard: @escaping (T) -> Void, gaveUp: () -> Void = {}) -> T? {
        let h = Handoff<T>()
        let done = DispatchSemaphore(value: 0)
        queue.async {
            let made = work { h.lock.withLock { !h.abandoned } }
            let kept = h.lock.withLock { () -> Bool in
                guard !h.abandoned else { return false }
                h.value = made
                h.finished = true
                return true
            }
            if !kept, let made { discard(made) }
            done.signal()
        }
        if done.wait(timeout: .now() + patience) == .success { return h.value }
        let late = h.lock.withLock { () -> T?? in
            if h.finished { return .some(h.value) }
            h.abandoned = true
            return nil
        }
        guard let late else { gaveUp(); return nil }
        return late
    }

    /// The window is closed, or its shell ended.
    func drop(id: String) {
        guard enabled else { return }
        queue.async { [self] in
            guard let entry = registry.removeValue(forKey: id) else { return }
            close(entry.fd)
            _ = PtyKeep.request(socketPath, ["op": "drop", "id": id], timeout: 1)
        }
    }

    /// Queue.
    private func send(id: String, pid: pid_t, fd: Int32) {
        let reply = PtyKeep.request(socketPath, ["op": "keep", "id": id, "pid": Int(pid)], fd: fd)
        if reply?.obj["ok"] as? Bool != true {
            Log.warn("terminal", "pty keeper did not take \(id.prefix(8)): \(reply?.obj["error"] as? String ?? "no answer")")
        }
    }

    // MARK: After a restart

    /// The live shell of window `id`, if the keeper still holds one. The
    /// descriptor belongs to the caller.
    func claim(_ id: String) -> Live? {
        guard enabled else { return nil }
        if collected == nil { collected = collectAll() }
        let live = collected?.removeValue(forKey: id)
        if live != nil { claimedIDs.insert(id) }
        return live
    }

    /// The shell of window `id` outlived the last run (claimed or not yet).
    func outlived(_ id: String) -> Bool {
        guard enabled else { return false }
        if collected == nil { collected = collectAll() }
        return collected?[id] != nil || claimedIDs.contains(id)
    }
    private var claimedIDs = Set<String>()

    /// The restore is over: a session no window claimed has nobody to show
    /// it (its window was closed while Qeepl was down, or its profile is
    /// gone), so it ends like a closed window.
    func releaseUnclaimed() {
        guard enabled else { return }
        DispatchQueue.global(qos: .utility).asyncAfter(deadline: .now() + 10) { KeeperHome.prune() }
        if collected == nil { collected = collectAll() }
        guard let left = collected else { return }
        collected = [:]
        for (id, s) in left {
            Log.warn("terminal", "live shell \(s.pid) of \(id.prefix(8)) has no window after the restore: ended")
            let fg = tcgetpgrp(s.fd)
            if fg > 1, fg != getpgrp() { kill(-fg, SIGHUP) }
            kill(s.pid, SIGHUP)
            close(s.fd)
            drop(id: id)
        }
    }

    /// Main, once, before the first terminal is restored.
    private func collectAll() -> [String: Live] {
        queue.sync { [self] in
            var out: [String: Live] = [:]
            // No keeper: nothing outlived the last run; one starts with the first shell.
            // One that is there and does not answer is waited for: on a Mac
            // out of memory it took ten seconds, was taken for gone after one,
            // and its replacement ended eleven live terminals (0.4.450).
            // A busy Mac answers late too (23.12: the Air under a booting
            // simulator gave its list 25 s late, after Qeepl had started five
            // working agents anew; the keeper's own copies of them died later).
            let slow = MacLoad.patience(perCore: MacLoad.nowPerCore)
            if slow > 1 { Log.warn("terminal", "the Mac is busy (load \(Int(MacLoad.nowPerCore * Double(MacLoad.coresNow)))): waiting longer for the pty keeper") }
            if waitForKeeper(20 * slow) != nil, ensureLease(spawn: false) {
                out = takeAll(from: socketPath, release: false, patience: slow)
            }
            // The keeper of an earlier build: its shells move to ours once, and it
            // leaves by itself when it holds nothing.
            var moved = 0
            for path in legacySocketPaths {
                for (id, live) in takeAll(from: path, release: true) where out[id] == nil {
                    out[id] = live
                    moved += 1
                }
            }
            if moved > 0, ensureLease(spawn: true) {
                for (id, e) in registry where out[id] != nil { send(id: id, pid: e.pid, fd: e.fd) }
                Log.info("terminal", "moved \(moved) live shell(s) from the keeper of an earlier Qeepl")
            }
            if !out.isEmpty {
                let bytes = out.values.reduce(0) { $0 + $1.pending.count }
                Log.info("terminal", "pty keeper gave back \(out.count) live shell(s), \(bytes) bytes printed meanwhile")
            }
            return out
        }
    }

    var legacySocketPaths: [String] {
        let dir = (socketPath as NSString).deletingLastPathComponent
        return PtyKeep.legacySocketNames.map { (dir as NSString).appendingPathComponent($0) }.filter { $0 != socketPath }
    }

    /// Queue: every shell a keeper holds. `release` lets that keeper go of
    /// each one after (an old keeper we move away from).
    private func takeAll(from path: String, release: Bool, patience: Double = 1) -> [String: Live] {
        guard let list = PtyKeep.request(path, ["op": "list"], timeout: 10 * patience)?.obj["sessions"] as? [[String: Any]] else {
            return [:]
        }
        var out: [String: Live] = [:]
        for s in list {
            guard let id = s["id"] as? String else { continue }
            guard let reply = PtyKeep.request(path, ["op": "take", "id": id], timeout: 5 * patience),
                  reply.obj["ok"] as? Bool == true, let fd = reply.fd,
                  let pid = (reply.obj["pid"] as? NSNumber)?.int32Value else { continue }
            let pending = (reply.obj["buffered"] as? String).flatMap { Data(base64Encoded: $0) } ?? Data()
            let copy = dup(fd)
            if copy >= 0 {
                _ = fcntl(copy, F_SETFD, FD_CLOEXEC)
                if let old = registry[id] { close(old.fd) }
                registry[id] = (pid, copy)
            }
            out[id] = Live(fd: fd, pid: pid, pending: pending)
            if release { _ = PtyKeep.request(path, ["op": "drop", "id": id], timeout: 1) }
        }
        return out
    }

    // MARK: The keeper process

    /// Main: a keeper that was killed or crashed is replaced within a minute,
    /// with every live shell handed to it again.
    private func startHealthChecks() {
        guard healthTimer == nil else { return }
        let t = Timer(timeInterval: 60, repeats: true) { [weak self] _ in
            guard let self else { return }
            self.queue.async {
                guard !self.registry.isEmpty else { return }
                _ = self.ensureLease(spawn: true)
            }
        }
        RunLoop.main.add(t, forMode: .common)
        healthTimer = t
    }

    enum Answer: Equatable {
        case up(Int)
        /// It listens and does not answer: busy, or swapped out.
        case silent
        case nobody
    }

    static func ask(_ path: String, timeout: TimeInterval) -> Answer {
        guard let sock = PtyKeep.connect(path, timeout: timeout) else { return .nobody }
        defer { close(sock) }
        guard PtyKeep.send(sock, ["op": "hello"]), let r = PtyKeep.receive(sock), r.obj["ok"] as? Bool == true,
              let pid = (r.obj["pid"] as? NSNumber)?.intValue else { return .silent }
        return .up(pid)
    }

    /// Queue: the keeper's pid, nil when nobody answers.
    private func hello(_ timeout: TimeInterval = 1) -> Int? {
        if case .up(let pid) = Self.ask(socketPath, timeout: timeout) { return pid }
        return nil
    }

    /// Queue: the keeper's pid; one that is there but slow, or only being
    /// started by launchd, gets up to `limit`. One long question, not many
    /// short ones: those pile up in its queue.
    private func waitForKeeper(_ limit: TimeInterval) -> Int? {
        switch Self.ask(socketPath, timeout: 1) {
        case .up(let pid): return pid
        case .silent:
            Log.warn("terminal", "pty keeper is there and does not answer: waiting")
            return hello(limit)
        case .nobody:
            guard Self.jobLoaded(jobLabel) else { return nil }
            let deadline = Date().addingTimeInterval(min(limit, 8))
            while Date() < deadline {
                usleep(100_000)
                if let pid = hello() { return pid }
                if !Self.jobLoaded(jobLabel) { return nil }
            }
            return nil
        }
    }

    /// Since when a loaded keeper has not answered (queue).
    private var silentSince: Date?
    /// A keeper silent for so long is hung, and only then replaced: its end
    /// is the end of every terminal it holds alone.
    static let hungAfter: TimeInterval = 120

    /// On a busy Mac a slow keeper is not hung (23.12: the Air's was taken
    /// for hung two minutes into a load of 500 and ended with five agents).
    static func mayReplace(loaded: Bool, silentSince: Date?, now: Date = Date(), patience: Double = 1) -> Bool {
        !loaded || silentSince.map { now.timeIntervalSince($0) > hungAfter * patience } == true
    }

    /// Queue: a keeper runs and this Qeepl holds its lease. A new keeper (the
    /// old one was killed) gets every live shell again.
    private func ensureLease(spawn: Bool) -> Bool {
        // While it is known to be slow, main is not held for long again.
        var pid = hello(silentSince == nil ? 1 : 0.3)
        if pid == nil, spawn {
            let loaded = Self.jobLoaded(jobLabel)
            if loaded, silentSince == nil {
                silentSince = Date()
                pid = hello(3)
            }
            if pid == nil, Self.mayReplace(loaded: loaded, silentSince: silentSince, patience: MacLoad.patience(perCore: MacLoad.nowPerCore)),
               self.spawn() {
                silentSince = Date()
                for _ in 0..<40 {
                    usleep(50_000)
                    if let up = hello(0.5) { pid = up; break }
                }
            }
        }
        if pid != nil { silentSince = nil }
        guard let pid else {
            if spawn, !warned {
                warned = true
                Log.error("terminal", "pty keeper does not start: terminals will end with Qeepl")
            }
            return false
        }
        if lease >= 0, pid == leasePid { return true }
        if lease >= 0 { close(lease) }
        lease = -1
        guard let sock = PtyKeep.connect(socketPath, timeout: 5),
              PtyKeep.send(sock, ["op": "lease"]),
              let reply = PtyKeep.receive(sock), reply.obj["ok"] as? Bool == true else {
            Log.warn("terminal", "pty keeper \(pid) gave no lease")
            return false
        }
        let renewed = leasePid != 0
        lease = sock
        leasePid = pid
        if renewed, !registry.isEmpty {
            Log.warn("terminal", "pty keeper was replaced (now \(pid)): handing it \(registry.count) live shell(s) again")
            for (id, e) in registry { send(id: id, pid: e.pid, fd: e.fd) }
        }
        return true
    }

    /// A launchd job, not our child: a process Qeepl starts belongs to Qeepl,
    /// and macOS ends all of them when the leftover "Qeepl" in the Dock is
    /// quit. launchd starts the job again if the keeper crashes; the keeper
    /// removes it when it leaves on purpose.
    ///
    /// The Dock's Quit also removes every job the app has loaded (launchd's
    /// log, 14.12: "removing job: caller = Dock"), and a job belongs to the
    /// app instance whose descendant loaded it. So a tiny background app of
    /// ours, an instance of its own, loads it.
    private func spawn() -> Bool {
        // Tests run keepers of their own; none may start a launchd job.
        guard !Self.underTests else { return false }
        // From its own copy of Qeepl: an update deletes the app's file, and
        // with it the terminals' access to Downloads, Desktop and Documents.
        guard let exe = KeeperHome.executable() ?? Self.executable else { return false }
        let label = jobLabel
        _ = Self.launchctl(["remove", label])
        let job = [label, exe, "pty-keeper", socketPath, Self.logPath, label]
        if let starter = Self.starter, Self.run("/usr/bin/open", ["-g", "-n", starter, "--args"] + job) {
            for _ in 0..<30 {
                if Self.jobLoaded(label) {
                    Log.info("terminal", "pty keeper started apart from Qeepl as launchd job \(label)")
                    return true
                }
                usleep(100_000)
            }
            Log.warn("terminal", "the keeper's starter did not load its job: loading it here")
        }
        let ok = Self.launchctl(["submit", "-l", label, "--"] + job.dropFirst())
        guard ok else {
            Log.error("terminal", "pty keeper job \(label) was not accepted by launchd")
            return false
        }
        Log.info("terminal", "pty keeper started as launchd job \(label)")
        return true
    }

    static var starter: String? {
        let app = Bundle.main.bundleURL.appendingPathComponent("Contents/Helpers/KeeperStarter.app")
        return FileManager.default.fileExists(atPath: app.path) ? app.path : nil
    }

    /// launchd knows this job: it runs, or launchd is about to start it.
    static func jobLoaded(_ label: String) -> Bool { launchctl(["list", label]) }

    /// Runs launchctl and waits up to 3 s. True on exit code 0.
    @discardableResult
    static func launchctl(_ args: [String]) -> Bool { run("/bin/launchctl", args) }

    static func run(_ tool: String, _ args: [String]) -> Bool {
        var attr: posix_spawnattr_t?
        posix_spawnattr_init(&attr)
        defer { posix_spawnattr_destroy(&attr) }
        // A GCD thread blocks most signals and a spawned process inherits that mask.
        var none = sigset_t()
        sigemptyset(&none)
        posix_spawnattr_setsigmask(&attr, &none)
        // POSIX_SPAWN_CLOEXEC_DEFAULT | SETSIGMASK
        posix_spawnattr_setflags(&attr, Int16(0x4000 | 0x0008))
        var actions: posix_spawn_file_actions_t?
        posix_spawn_file_actions_init(&actions)
        defer { posix_spawn_file_actions_destroy(&actions) }
        posix_spawn_file_actions_addopen(&actions, 0, "/dev/null", O_RDONLY, 0)
        posix_spawn_file_actions_addopen(&actions, 1, "/dev/null", O_WRONLY, 0)
        posix_spawn_file_actions_addopen(&actions, 2, "/dev/null", O_WRONLY, 0)
        let all: [String] = [tool] + args
        var cArgs: [UnsafeMutablePointer<CChar>?] = all.map { strdup($0) } + [nil]
        defer { cArgs.forEach { free($0) } }
        let path: [String] = ["PATH=/usr/bin:/bin:/usr/sbin:/sbin"]
        var cEnv: [UnsafeMutablePointer<CChar>?] = path.map { strdup($0) } + [nil]
        defer { cEnv.forEach { free($0) } }
        var pid: pid_t = 0
        guard posix_spawn(&pid, tool, &actions, &attr, &cArgs, &cEnv) == 0 else { return false }
        var status: Int32 = 0
        for _ in 0..<60 {
            if waitpid(pid, &status, WNOHANG) == pid { return status == 0 }
            usleep(50_000)
        }
        kill(pid, SIGKILL)
        waitpid(pid, &status, 0)
        return false
    }
}