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
    private let queue = DispatchQueue(label: "qeepl.pty-keeper", qos: .userInitiated)
    /// Sessions taken at launch and not claimed by a window yet (main).
    private var collected: [String: Live]?
    /// Every live shell handed to the keeper, with our own copy of its pty,
    /// so a keeper that went away can be given them all again (queue).
    private var registry: [String: (pid: pid_t, fd: Int32)] = [:]
    private var lease: Int32 = -1
    private var leasePid = 0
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
        return queue.sync { lease >= 0 }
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

    /// A new shell started by the keeper (0.4.398), so it belongs to the
    /// keeper's launchd job and not to this Qeepl. nil when no keeper of this
    /// protocol answers: the caller starts the shell itself.
    func spawnShell(id: String, executable: String, argv: [String], environment: [String],
                    currentDirectory: String, size: winsize) -> (pid: pid_t, fd: Int32)? {
        guard enabled else { return nil }
        startHealthChecks()
        return queue.sync { [self] () -> (pid: pid_t, fd: Int32)? in
            guard ensureLease(spawn: true) else { return nil }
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
        }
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
            if hello() != nil, ensureLease(spawn: false) {
                out = takeAll(from: socketPath, release: false)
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
    private func takeAll(from path: String, release: Bool) -> [String: Live] {
        guard let list = PtyKeep.request(path, ["op": "list"], timeout: 1)?.obj["sessions"] as? [[String: Any]] else {
            return [:]
        }
        var out: [String: Live] = [:]
        for s in list {
            guard let id = s["id"] as? String else { continue }
            guard let reply = PtyKeep.request(path, ["op": "take", "id": id], timeout: 5),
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

    /// Queue: the keeper's pid, nil when nobody answers.
    private func hello() -> Int? {
        guard let r = PtyKeep.request(socketPath, ["op": "hello"], timeout: 1), r.obj["ok"] as? Bool == true else {
            return nil
        }
        return (r.obj["pid"] as? NSNumber)?.intValue
    }

    /// Queue: a keeper runs and this Qeepl holds its lease. A new keeper (the
    /// old one was killed) gets every live shell again.
    private func ensureLease(spawn: Bool) -> Bool {
        var pid = hello()
        if pid == nil, spawn, self.spawn() {
            for _ in 0..<40 {
                usleep(50_000)
                pid = hello()
                if pid != nil { break }
            }
        }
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
        guard let sock = PtyKeep.connect(socketPath, timeout: 2),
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
    private func spawn() -> Bool {
        guard let exe = Self.executable else { return false }
        let label = jobLabel
        _ = Self.launchctl(["remove", label])
        let ok = Self.launchctl(["submit", "-l", label, "--", exe, "pty-keeper", socketPath, Self.logPath, label])
        guard ok else {
            Log.error("terminal", "pty keeper job \(label) was not accepted by launchd")
            return false
        }
        Log.info("terminal", "pty keeper started as launchd job \(label)")
        return true
    }

    /// Runs launchctl and waits up to 3 s. True on exit code 0.
    @discardableResult
    static func launchctl(_ args: [String]) -> Bool {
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
        let all: [String] = ["/bin/launchctl"] + args
        var cArgs: [UnsafeMutablePointer<CChar>?] = all.map { strdup($0) } + [nil]
        defer { cArgs.forEach { free($0) } }
        let path: [String] = ["PATH=/usr/bin:/bin:/usr/sbin:/sbin"]
        var cEnv: [UnsafeMutablePointer<CChar>?] = path.map { strdup($0) } + [nil]
        defer { cEnv.forEach { free($0) } }
        var pid: pid_t = 0
        guard posix_spawn(&pid, "/bin/launchctl", &actions, &attr, &cArgs, &cEnv) == 0 else { return false }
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