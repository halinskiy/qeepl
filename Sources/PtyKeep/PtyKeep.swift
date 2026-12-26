import Darwin
import Foundation

/// Terminals that outlive Qeepl (0.4.195, idea from Panorama).
///
/// A shell dies with Qeepl because the kernel hangs up a pty once the last
/// descriptor of its master side closes. The keeper is a tiny process of its
/// own (`qeeplctl pty-keeper`, own session, started by Qeepl) that holds a
/// duplicate of every terminal's master and never reads it. So a quit, an
/// update or a crash leaves every shell and every agent running; output waits
/// in the pty, and the next Qeepl takes the descriptors back (`take`) and goes
/// on reading where the old one stopped.
///
/// Wire: a unix stream socket, one request per connection, one JSON line each
/// way; a descriptor rides the line it belongs to as SCM_RIGHTS. A protocol is
/// frozen once released: a change gets a new socket name, so an old keeper and
/// a new Qeepl never talk past each other.
///
/// Protocol 2 (0.4.398): the keeper starts the shells itself (`spawn`) and runs
/// as a launchd job, not as a child of Qeepl. macOS counts every process an app
/// starts as part of that app; once the app quits, it stays in the Dock as
/// "Qeepl, running in background" for as long as those processes live, and
/// quitting that Dock icon terminates them all. That once ended four
/// agents in one second. A shell the keeper starts belongs to the keeper's own
/// launchd job, so no Qeepl ever owns a terminal.
///
/// Protocol 3 (0.4.445) says the same on the wire. Its keeper runs from its
/// own copy of Qeepl (`KeeperHome`), so the new name makes a new Qeepl take
/// the shells over from a keeper whose file an update has deleted.
public enum PtyKeep {
    public static let version = 3
    public static let socketName = "pty-keeper-3.sock"
    /// Keepers of earlier builds: a new Qeepl takes their shells over once.
    public static let legacySocketNames = ["pty-keeper.sock", "pty-keeper-2.sock"]
    /// No terminal held for this long: the keeper leaves (Qeepl starts it again).
    public static let idleExit: TimeInterval = 600

    // MARK: Lines with descriptors

    /// One JSON line, with `fd` attached as SCM_RIGHTS when given.
    @discardableResult
    public static func send(_ sock: Int32, _ obj: [String: Any], fd: Int32? = nil) -> Bool {
        guard var line = try? JSONSerialization.data(withJSONObject: obj) else { return false }
        line.append(0x0A)
        var bytes = [UInt8](line)
        // cmsghdr (12 bytes) + one int, Darwin aligns both to 4: 16 bytes.
        var control = [UInt8](repeating: 0, count: 16)
        var sent = 0
        while sent < bytes.count {
            let n: Int = bytes.withUnsafeMutableBytes { b in
                control.withUnsafeMutableBytes { c in
                    var iov = iovec(iov_base: b.baseAddress!.advanced(by: sent), iov_len: b.count - sent)
                    return withUnsafeMutablePointer(to: &iov) { iovp in
                        var msg = msghdr()
                        msg.msg_iov = iovp
                        msg.msg_iovlen = 1
                        // The descriptor rides the first part only.
                        if sent == 0, let fd {
                            c.storeBytes(of: UInt32(16), toByteOffset: 0, as: UInt32.self)
                            c.storeBytes(of: SOL_SOCKET, toByteOffset: 4, as: Int32.self)
                            c.storeBytes(of: SCM_RIGHTS, toByteOffset: 8, as: Int32.self)
                            c.storeBytes(of: fd, toByteOffset: 12, as: Int32.self)
                            msg.msg_control = c.baseAddress
                            msg.msg_controllen = 16
                        }
                        return sendmsg(sock, &msg, 0)
                    }
                }
            }
            if n < 0 {
                if errno == EINTR { continue }
                return false
            }
            sent += n
        }
        return true
    }

    /// Reads one JSON line and the descriptor that came with it, if any.
    public static func receive(_ sock: Int32) -> (obj: [String: Any], fd: Int32?)? {
        var data = Data()
        var fd: Int32?
        var buf = [UInt8](repeating: 0, count: 4096)
        var control = [UInt8](repeating: 0, count: 64)
        while data.count < 1 << 24 {
            let n: Int = buf.withUnsafeMutableBytes { b in
                control.withUnsafeMutableBytes { c in
                    var iov = iovec(iov_base: b.baseAddress, iov_len: b.count)
                    return withUnsafeMutablePointer(to: &iov) { iovp in
                        var msg = msghdr()
                        msg.msg_iov = iovp
                        msg.msg_iovlen = 1
                        msg.msg_control = c.baseAddress
                        msg.msg_controllen = socklen_t(c.count)
                        let n = recvmsg(sock, &msg, 0)
                        if n >= 0, msg.msg_controllen >= 16 {
                            let len = c.load(fromByteOffset: 0, as: UInt32.self)
                            let level = c.load(fromByteOffset: 4, as: Int32.self)
                            let type = c.load(fromByteOffset: 8, as: Int32.self)
                            if len >= 16, level == SOL_SOCKET, type == SCM_RIGHTS {
                                let got = c.load(fromByteOffset: 12, as: Int32.self)
                                if fd == nil { fd = got } else { close(got) }
                            }
                        }
                        return n
                    }
                }
            }
            if n < 0 {
                if errno == EINTR { continue }
                break
            }
            if n == 0 { break }
            data.append(contentsOf: buf[0..<n])
            if buf[0..<n].contains(0x0A) { break }
        }
        guard let nl = data.firstIndex(of: 0x0A),
              let obj = try? JSONSerialization.jsonObject(with: data[..<nl]) as? [String: Any] else {
            if let fd { close(fd) }
            return nil
        }
        if let fd { _ = fcntl(fd, F_SETFD, FD_CLOEXEC) }
        return (obj, fd)
    }

    // MARK: Client

    /// Connects to the keeper's socket (nil when nobody listens).
    public static func connect(_ path: String, timeout: TimeInterval = 2) -> Int32? {
        let sock = socket(AF_UNIX, SOCK_STREAM, 0)
        guard sock >= 0 else { return nil }
        _ = fcntl(sock, F_SETFD, FD_CLOEXEC)
        var one: Int32 = 1
        setsockopt(sock, SOL_SOCKET, SO_NOSIGPIPE, &one, socklen_t(MemoryLayout<Int32>.size))
        var tv = timeval(tv_sec: Int(timeout), tv_usec: Int32((timeout - floor(timeout)) * 1_000_000))
        setsockopt(sock, SOL_SOCKET, SO_RCVTIMEO, &tv, socklen_t(MemoryLayout<timeval>.size))
        setsockopt(sock, SOL_SOCKET, SO_SNDTIMEO, &tv, socklen_t(MemoryLayout<timeval>.size))
        guard var addr = address(path) else { close(sock); return nil }
        let ok = withUnsafePointer(to: &addr) {
            $0.withMemoryRebound(to: sockaddr.self, capacity: 1) {
                Darwin.connect(sock, $0, socklen_t(MemoryLayout<sockaddr_un>.size))
            }
        }
        guard ok == 0 else { close(sock); return nil }
        return sock
    }

    /// One request, one answer. The answer's descriptor (from `take`) belongs
    /// to the caller.
    public static func request(_ path: String, _ obj: [String: Any], fd: Int32? = nil,
                               timeout: TimeInterval = 2) -> (obj: [String: Any], fd: Int32?)? {
        guard let sock = connect(path, timeout: timeout) else { return nil }
        defer { close(sock) }
        guard send(sock, obj, fd: fd) else { return nil }
        return receive(sock)
    }

    static func address(_ path: String) -> sockaddr_un? {
        var addr = sockaddr_un()
        addr.sun_family = sa_family_t(AF_UNIX)
        let bytes = Array(path.utf8)
        guard bytes.count < MemoryLayout.size(ofValue: addr.sun_path) else { return nil }
        withUnsafeMutableBytes(of: &addr.sun_path) { p in
            for (i, b) in bytes.enumerated() { p[i] = b }
            p[bytes.count] = 0
        }
        return addr
    }
}

/// The keeper itself: `qeeplctl pty-keeper <socket> [log]`.
///
/// One reader per pty, always: while a Qeepl holds the lease (a connection
/// it keeps open for its whole life) the keeper never reads; when the lease
/// closes (a quit, an update, a crash) the keeper reads every pty into a
/// buffer, so a program printing in the meantime does not stall on a full
/// pty, up to `bufferCap`, then stops reading (the program waits, nothing is
/// lost). `take` stops reading and hands the buffer over with the pty.
public final class PtyKeeperServer {
    final class Held {
        let fd: Int32
        let pid: pid_t
        let since: Date
        var buffer = Data()
        var reading = false
        init(fd: Int32, pid: pid_t) {
            self.fd = fd
            self.pid = pid
            self.since = Date()
        }
    }

    public static let bufferCap = 4 << 20

    let path: String
    let logPath: String?
    private(set) var held: [String: Held] = [:]
    private var kq: Int32 = -1
    private var listener: Int32 = -1
    private var lease: Int32 = -1
    private var emptySince = Date()
    /// Tests stop the loop between turns.
    public var shouldStop = false
    /// The keeper process leaves on SIGTERM (tests leave it off).
    var watchTerm = false
    private(set) var termed = false
    /// Shells this keeper started: reaped whenever they end, held or not.
    private var children = Set<pid_t>()

    public init(path: String, logPath: String? = nil) {
        self.path = path
        self.logPath = logPath
    }

    /// The keeper process: never returns. `label` is its launchd job: the
    /// keeper removes the job when it leaves on purpose (idle, SIGTERM), so
    /// launchd starts it again only after a crash.
    public static func runMain(arguments: [String]) -> Never {
        guard let path = arguments.first else {
            FileHandle.standardError.write(Data("usage: pty-keeper <socket> [log] [launchd label]\n".utf8))
            exit(2)
        }
        var none = sigset_t()
        sigemptyset(&none)
        sigprocmask(SIG_SETMASK, &none, nil)
        // SIGTERM arrives through the kqueue, so the keeper can take its job out first.
        signal(SIGTERM, SIG_IGN)
        signal(SIGHUP, SIG_IGN)
        signal(SIGPIPE, SIG_IGN)
        signal(SIGINT, SIG_IGN)
        let server = PtyKeeperServer(path: path, logPath: arguments.count > 1 ? arguments[1] : nil)
        let label = arguments.count > 2 && !arguments[2].isEmpty ? arguments[2] : nil
        guard server.bind() else {
            // Another keeper answers on this socket: this job is not needed.
            if let label { removeJob(label) }
            exit(0)
        }
        server.watchTerm = true
        server.note("keeper \(getpid()) listening, protocol \(PtyKeep.version)\(label.map { ", job \($0)" } ?? "")")
        server.loop()
        server.note(server.termed ? "keeper \(getpid()) leaves on SIGTERM (\(server.held.count) held)"
                                  : "keeper \(getpid()) leaves: nothing held for \(Int(PtyKeep.idleExit)) s")
        if let label { removeJob(label) }
        exit(0)
    }

    /// `launchctl remove`: launchd answers with SIGTERM, which this process
    /// ignores; it exits right after, and the job is gone before launchd
    /// would start it again.
    static func removeJob(_ label: String) {
        var pid: pid_t = 0
        let all: [String] = ["/bin/launchctl", "remove", label]
        var args: [UnsafeMutablePointer<CChar>?] = all.map { strdup($0) } + [nil]
        defer { args.forEach { free($0) } }
        guard posix_spawn(&pid, "/bin/launchctl", nil, nil, &args, environ) == 0 else { return }
        var status: Int32 = 0
        for _ in 0..<40 {
            if waitpid(pid, &status, WNOHANG) == pid { return }
            usleep(50_000)
        }
    }

    /// Takes the socket. False when another keeper already answers there.
    public func bind() -> Bool {
        if let s = PtyKeep.connect(path, timeout: 1) {
            let alive = PtyKeep.send(s, ["op": "hello"]) && PtyKeep.receive(s) != nil
            close(s)
            if alive { return false }
        }
        unlink(path)
        listener = socket(AF_UNIX, SOCK_STREAM, 0)
        guard listener >= 0, var addr = PtyKeep.address(path) else { return false }
        _ = fcntl(listener, F_SETFD, FD_CLOEXEC)
        let ok = withUnsafePointer(to: &addr) {
            $0.withMemoryRebound(to: sockaddr.self, capacity: 1) {
                Darwin.bind(listener, $0, socklen_t(MemoryLayout<sockaddr_un>.size))
            }
        }
        guard ok == 0, listen(listener, 16) == 0 else { close(listener); listener = -1; return false }
        chmod(path, 0o600)
        _ = fcntl(listener, F_SETFL, O_NONBLOCK)
        kq = kqueue()
        guard kq >= 0 else { return false }
        change(listener, filter: EVFILT_READ, add: true)
        return true
    }

    private func watchSignal(_ sig: Int32) {
        var ev = kevent(ident: UInt(sig), filter: Int16(EVFILT_SIGNAL), flags: UInt16(EV_ADD), fflags: 0, data: 0,
                        udata: nil)
        _ = kevent(kq, &ev, 1, nil, 0, nil)
    }

    /// Serves until nothing is held for `idleExit` (or a test stops it).
    public func loop(idleExit: TimeInterval = PtyKeep.idleExit, tick: TimeInterval = 30) {
        var events = Array(repeating: kevent(ident: 0, filter: 0, flags: 0, fflags: 0, data: 0, udata: nil), count: 32)
        if watchTerm { watchSignal(SIGTERM) }
        while !shouldStop && !termed {
            var timeout = timespec(tv_sec: Int(tick), tv_nsec: Int((tick - floor(tick)) * 1e9))
            let n = kevent(kq, nil, 0, &events, Int32(events.count), &timeout)
            if n < 0 {
                if errno == EINTR { continue }
                note("kevent failed: \(String(cString: strerror(errno)))")
                break
            }
            for e in events.prefix(Int(n)) {
                let ident = Int32(truncatingIfNeeded: e.ident)
                if e.filter == Int16(EVFILT_SIGNAL) {
                    termed = true
                } else if e.filter == Int16(EVFILT_PROC) {
                    exited(pid_t(e.ident))
                } else if e.filter == Int16(EVFILT_READ) {
                    if ident == listener {
                        acceptAll()
                    } else if ident == lease {
                        leaseReadable()
                    } else {
                        drain(ident)
                    }
                }
            }
            reapChildren()
            if held.isEmpty {
                if Date().timeIntervalSince(emptySince) >= idleExit { break }
            } else {
                emptySince = Date()
            }
        }
        close(listener)
        unlink(path)
    }

    private func change(_ fd: Int32, filter: Int32, add: Bool) {
        var ev = kevent(ident: UInt(fd), filter: Int16(filter), flags: UInt16(add ? EV_ADD : EV_DELETE),
                        fflags: 0, data: 0, udata: nil)
        _ = kevent(kq, &ev, 1, nil, 0, nil)
    }

    private func acceptAll() {
        while true {
            let c = accept(listener, nil, nil)
            if c < 0 { return }
            _ = fcntl(c, F_SETFD, FD_CLOEXEC)
            var one: Int32 = 1
            setsockopt(c, SOL_SOCKET, SO_NOSIGPIPE, &one, socklen_t(MemoryLayout<Int32>.size))
            var tv = timeval(tv_sec: 2, tv_usec: 0)
            setsockopt(c, SOL_SOCKET, SO_RCVTIMEO, &tv, socklen_t(MemoryLayout<timeval>.size))
            setsockopt(c, SOL_SOCKET, SO_SNDTIMEO, &tv, socklen_t(MemoryLayout<timeval>.size))
            // The accepted socket inherits O_NONBLOCK from the listener.
            _ = fcntl(c, F_SETFL, fcntl(c, F_GETFL) & ~O_NONBLOCK)
            var uid: uid_t = 0, gid: gid_t = 0
            guard getpeereid(c, &uid, &gid) == 0, uid == getuid(), let req = PtyKeep.receive(c) else {
                close(c)
                continue
            }
            if req.obj["op"] as? String == "lease" {
                if let fd = req.fd { close(fd) }
                takeLease(c)
                continue
            }
            handle(req.obj, fd: req.fd, reply: c)
            close(c)
        }
    }

    /// A Qeepl reads its terminals from now on: the keeper stops reading.
    private func takeLease(_ c: Int32) {
        if lease >= 0 {
            change(lease, filter: EVFILT_READ, add: false)
            close(lease)
        }
        lease = c
        change(c, filter: EVFILT_READ, add: true)
        PtyKeep.send(c, ["ok": true, "ver": PtyKeep.version, "pid": Int(getpid())])
        note("lease taken")
    }

    private func leaseReadable() {
        var b = [UInt8](repeating: 0, count: 256)
        let n = read(lease, &b, b.count)
        if n > 0 || (n < 0 && (errno == EAGAIN || errno == EINTR)) { return }
        // Qeepl is gone: read for it until the next one takes its terminals.
        change(lease, filter: EVFILT_READ, add: false)
        close(lease)
        lease = -1
        for h in held.values { startReading(h) }
        note("lease closed: reading \(held.count) terminal(s) until Qeepl is back")
    }

    private func startReading(_ h: Held) {
        guard !h.reading, h.buffer.count < Self.bufferCap else { return }
        _ = fcntl(h.fd, F_SETFL, fcntl(h.fd, F_GETFL) | O_NONBLOCK)
        h.reading = true
        change(h.fd, filter: EVFILT_READ, add: true)
    }

    private func stopReading(_ h: Held) {
        guard h.reading else { return }
        h.reading = false
        change(h.fd, filter: EVFILT_READ, add: false)
    }

    private func drain(_ fd: Int32) {
        guard let h = held.values.first(where: { $0.fd == fd && $0.reading }) else {
            change(fd, filter: EVFILT_READ, add: false)
            return
        }
        var b = [UInt8](repeating: 0, count: 65_536)
        while h.buffer.count < Self.bufferCap {
            let n = read(fd, &b, min(b.count, Self.bufferCap - h.buffer.count))
            if n > 0 { h.buffer.append(contentsOf: b[0..<n]); continue }
            if n < 0, errno == EAGAIN || errno == EINTR { return }
            stopReading(h)        // the other side is closed
            return
        }
        // Full: the program waits until the next Qeepl reads.
        stopReading(h)
        note("buffer full for pid \(h.pid): its program waits for Qeepl")
    }

    func handle(_ req: [String: Any], fd: Int32?, reply c: Int32) {
        let id = req["id"] as? String
        switch req["op"] as? String {
        case "hello":
            PtyKeep.send(c, ["ok": true, "ver": PtyKeep.version, "pid": Int(getpid()), "count": held.count,
                             "lease": lease >= 0])
        case "keep":
            guard let id, let fd, let pid = (req["pid"] as? NSNumber)?.int32Value, pid > 0 else {
                if let fd { close(fd) }
                PtyKeep.send(c, ["ok": false, "error": "keep needs id, pid and a descriptor"])
                return
            }
            if let old = held[id] { release(old) }
            guard watch(pid) else {
                close(fd)
                held[id] = nil
                PtyKeep.send(c, ["ok": false, "error": "process \(pid) is gone"])
                return
            }
            _ = fcntl(fd, F_SETFD, FD_CLOEXEC)
            let h = Held(fd: fd, pid: pid)
            held[id] = h
            // Kept by nobody's Qeepl (should not happen): read it ourselves.
            if lease < 0 { startReading(h) }
            note("keep \(id.prefix(8)) pid \(pid) (\(held.count) held)")
            PtyKeep.send(c, ["ok": true])
        case "spawn":
            if let fd { close(fd) }
            spawnShell(req, reply: c)
        case "take":
            if let fd { close(fd) }
            guard let id, let h = held[id] else {
                PtyKeep.send(c, ["ok": false, "error": "not held"])
                return
            }
            // One reader: stop before the descriptor goes, give what was read.
            stopReading(h)
            if h.buffer.count < Self.bufferCap { drainNow(h) }
            let buffered = h.buffer
            note("take \(id.prefix(8)) pid \(h.pid) with \(buffered.count) bytes read meanwhile")
            // The taker reads from now on. The buffer goes only once the
            // answer went out: a taker gone or too slow leaves it for the next.
            if PtyKeep.send(c, ["ok": true, "pid": Int(h.pid), "buffered": buffered.base64EncodedString()], fd: h.fd) {
                h.buffer = Data()
            } else {
                note("take \(id.prefix(8)) not sent, its \(buffered.count) bytes stay")
                if lease < 0 { startReading(h) }
            }
        case "drop":
            if let fd { close(fd) }
            if let id, let h = held.removeValue(forKey: id) {
                release(h)
                note("drop \(id.prefix(8)) pid \(h.pid) (\(held.count) held)")
            }
            PtyKeep.send(c, ["ok": true])
        case "list":
            if let fd { close(fd) }
            let list: [[String: Any]] = held.map {
                ["id": $0.key, "pid": Int($0.value.pid), "since": $0.value.since.timeIntervalSince1970,
                 "buffered": $0.value.buffer.count]
            }
            PtyKeep.send(c, ["ok": true, "sessions": list])
        default:
            if let fd { close(fd) }
            PtyKeep.send(c, ["ok": false, "error": "unknown op"])
        }
    }

    /// A new shell on a new pty, started by the keeper: the shell is the
    /// keeper's child, not Qeepl's. The master goes back to the asker; the
    /// keeper holds it like a `keep`.
    private func spawnShell(_ req: [String: Any], reply c: Int32) {
        guard let id = req["id"] as? String, let exe = req["exe"] as? String,
              let argv = req["argv"] as? [String], !argv.isEmpty, let env = req["env"] as? [String] else {
            PtyKeep.send(c, ["ok": false, "error": "spawn needs id, exe, argv and env"])
            return
        }
        var size = winsize(ws_row: UInt16(clamping: (req["rows"] as? NSNumber)?.intValue ?? 24),
                           ws_col: UInt16(clamping: (req["cols"] as? NSNumber)?.intValue ?? 80),
                           ws_xpixel: UInt16(clamping: (req["xpixel"] as? NSNumber)?.intValue ?? 0),
                           ws_ypixel: UInt16(clamping: (req["ypixel"] as? NSNumber)?.intValue ?? 0))
        guard let (pid, master) = Self.forkShell(exe: exe, argv: argv, env: env,
                                                  cwd: req["cwd"] as? String, size: &size) else {
            let why = String(cString: strerror(errno))
            note("spawn \(id.prefix(8)) failed: \(why)")
            PtyKeep.send(c, ["ok": false, "error": why])
            return
        }
        _ = fcntl(master, F_SETFD, FD_CLOEXEC)
        children.insert(pid)
        if let old = held[id] { release(old) }
        _ = watch(pid)
        let h = Held(fd: master, pid: pid)
        held[id] = h
        if lease < 0 { startReading(h) }
        note("spawn \(id.prefix(8)) pid \(pid) (\(held.count) held)")
        PtyKeep.send(c, ["ok": true, "pid": Int(pid)], fd: master)
    }

    /// forkpty and exec, the child touching only async-signal-safe calls
    /// (the same steps as SwiftTerm's `PseudoTerminalHelpers.fork`).
    static func forkShell(exe: String, argv: [String], env: [String], cwd: String?,
                          size: inout winsize) -> (pid_t, Int32)? {
        let cExe = strdup(exe)
        var cArgv: [UnsafeMutablePointer<CChar>?] = argv.map { strdup($0) } + [nil]
        var cEnv: [UnsafeMutablePointer<CChar>?] = env.map { strdup($0) } + [nil]
        let cCwd = cwd.flatMap { strdup($0) }
        defer {
            free(cExe)
            cArgv.forEach { free($0) }
            cEnv.forEach { free($0) }
            free(cCwd)
        }
        var dfl = sigaction()
        dfl.__sigaction_u.__sa_handler = SIG_DFL
        sigemptyset(&dfl.sa_mask)
        dfl.sa_flags = 0
        var empty = sigset_t()
        sigemptyset(&empty)
        var master: Int32 = -1
        let pid = forkpty(&master, nil, nil, &size)
        if pid < 0 { return nil }
        if pid == 0 {
            var n: Int32 = 1
            while n < NSIG {
                if n != SIGKILL && n != SIGSTOP { _ = sigaction(n, &dfl, nil) }
                n += 1
            }
            if sigprocmask(SIG_SETMASK, &empty, nil) != 0 { _exit(127) }
            if let cCwd { _ = chdir(cCwd) }
            _ = execve(cExe, &cArgv, &cEnv)
            _exit(127)
        }
        return (pid, master)
    }

    private func reapChildren() {
        for pid in children {
            var status: Int32 = 0
            let r = waitpid(pid, &status, WNOHANG)
            if r == pid || (r < 0 && errno == ECHILD) { children.remove(pid) }
        }
    }

    /// What the pty has right now, so nothing read-ready is left behind.
    private func drainNow(_ h: Held) {
        _ = fcntl(h.fd, F_SETFL, fcntl(h.fd, F_GETFL) | O_NONBLOCK)
        var b = [UInt8](repeating: 0, count: 65_536)
        while h.buffer.count < Self.bufferCap, lease < 0 {
            let n = read(h.fd, &b, min(b.count, Self.bufferCap - h.buffer.count))
            if n <= 0 { return }
            h.buffer.append(contentsOf: b[0..<n])
        }
    }

    private func release(_ h: Held) {
        stopReading(h)
        close(h.fd)
        if !held.values.contains(where: { $0.pid == h.pid && $0 !== h }) { unwatch(h.pid) }
    }

    private func watch(_ pid: pid_t) -> Bool {
        var ev = kevent(ident: UInt(pid), filter: Int16(EVFILT_PROC), flags: UInt16(EV_ADD | EV_ONESHOT),
                        fflags: UInt32(NOTE_EXIT), data: 0, udata: nil)
        return kevent(kq, &ev, 1, nil, 0, nil) == 0
    }

    private func unwatch(_ pid: pid_t) {
        var ev = kevent(ident: UInt(pid), filter: Int16(EVFILT_PROC), flags: UInt16(EV_DELETE),
                        fflags: 0, data: 0, udata: nil)
        _ = kevent(kq, &ev, 1, nil, 0, nil)
    }

    /// The shell ended: nothing to keep alive any more. Output it printed
    /// while no Qeepl read is dropped with it: there is no window to show it.
    private func exited(_ pid: pid_t) {
        reapChildren()
        for (id, h) in held where h.pid == pid {
            stopReading(h)
            close(h.fd)
            held[id] = nil
            note("pid \(pid) of \(id.prefix(8)) exited (\(held.count) held)")
        }
    }

    func note(_ line: String) {
        guard let logPath else { return }
        let f = ISO8601DateFormatter()
        let text = "\(f.string(from: Date())) \(line)\n"
        if let h = FileHandle(forWritingAtPath: logPath) {
            defer { try? h.close() }
            if (try? h.seekToEnd()) ?? 0 > 2_000_000 {
                try? h.truncate(atOffset: 0)
            }
            try? h.write(contentsOf: Data(text.utf8))
        } else {
            FileManager.default.createFile(atPath: logPath, contents: Data(text.utf8))
        }
    }
}
