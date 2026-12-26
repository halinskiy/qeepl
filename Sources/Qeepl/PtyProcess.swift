import Darwin
import Foundation
import SwiftTerm

protocol PtyProcessDelegate: AnyObject {
    /// Raw output, on this terminal's own read queue (direct delivery: the
    /// terminal parses it there, not on main).
    func dataReceived(slice: ArraySlice<UInt8>)
    /// On main, once the process exited and its last output was read.
    func processTerminated(_ source: PtyProcess, exitCode: Int32?)
    func getWindowSize() -> winsize
}

/// The shell of one terminal (0.4.195, replaces SwiftTerm's `LocalProcess`).
/// Besides starting a shell on a new pty it can `adopt` the pty of a shell
/// that outlived the previous Qeepl (`PtyKeeper`), and `detach` from its shell
/// on quit without ending it, so what the shell prints next waits in the pty.
final class PtyProcess {
    /// One shell: a pty master and its process, from start or adopt to exit.
    private final class Run {
        let fd: Int32
        let pid: pid_t
        let child: Bool
        var readSource: DispatchSourceRead?
        var exitSource: DispatchSourceProcess?
        var writeChannel: DispatchIO?
        var exited = false
        var exitCode: Int32?
        var eof = false
        var finished = false
        var detached = false

        init(fd: Int32, pid: pid_t, child: Bool) {
            self.fd = fd
            self.pid = pid
            self.child = child
        }
    }

    weak var delegate: PtyProcessDelegate?
    private let readQueue = DispatchQueue(label: "qeepl.pty.read", qos: .userInitiated)
    private let writeQueue = DispatchQueue(label: "qeepl.pty.write", qos: .userInitiated)
    private var run: Run?
    private var buffer = [UInt8](repeating: 0, count: 131_072)
    /// How long the last output may take to arrive after the process exited.
    static let drainTimeout: TimeInterval = 0.5

    init(delegate: PtyProcessDelegate) {
        self.delegate = delegate
    }

    /// A terminal let go before its shell had ended: the pty goes with it.
    /// The source held the pty open and fired for output nobody read, each
    /// such terminal burning a core until Qeepl quit (14.12, found as seven
    /// cores of a test run).
    deinit {
        guard let r = run else { return }
        r.readSource?.cancel()
        r.writeChannel?.close(flags: .stop)
    }

    /// The pty master, -1 without a shell.
    var childfd: Int32 { run.map { $0.finished ? -1 : $0.fd } ?? -1 }
    /// 0 without a shell.
    var shellPid: pid_t { run.map { $0.exited ? 0 : $0.pid } ?? 0 }
    /// Started and not exited yet.
    var running: Bool { run.map { !$0.exited && !$0.finished } ?? false }
    /// Exited, its last output still being read.
    var windingDown: Bool { run.map { $0.exited && !$0.finished } ?? false }
    /// This shell came from the previous Qeepl.
    private(set) var adopted = false

    /// The keeper started this shell (0.4.398): it already holds the pty.
    private(set) var startedByKeeper = false

    /// `keeperID` (the window) lets the keeper start the shell, so it belongs
    /// to the keeper's launchd job and not to this Qeepl; without a keeper the
    /// shell is our own child as before.
    @discardableResult
    func start(executable: String, args: [String], environment: [String], execName: String,
               currentDirectory: String, keeperID: String? = nil) -> Bool {
        guard run == nil else { return false }
        var size = delegate?.getWindowSize() ?? winsize()
        if let keeperID,
           let shell = PtyKeeper.shared.spawnShell(id: keeperID, executable: executable, argv: [execName] + args,
                                                   environment: environment, currentDirectory: currentDirectory,
                                                   size: size) {
            adopted = false
            startedByKeeper = true
            attach(Run(fd: shell.fd, pid: shell.pid, child: false))
            return true
        }
        startedByKeeper = false
        guard let (pid, fd) = PseudoTerminalHelpers.fork(andExec: executable, args: [execName] + args,
                                                          env: environment, currentDirectory: currentDirectory,
                                                          desiredWindowSize: &size) else {
            Log.error("terminal", "could not start \(executable): \(String(cString: strerror(errno)))")
            return false
        }
        adopted = false
        attach(Run(fd: fd, pid: pid, child: true))
        return true
    }

    /// The pty of a shell that is not our child: read on from where the
    /// previous Qeepl stopped.
    func adopt(fd: Int32, pid: pid_t) {
        guard run == nil else { close(fd); return }
        adopted = true
        attach(Run(fd: fd, pid: pid, child: false))
    }

    private func attach(_ r: Run) {
        _ = fcntl(r.fd, F_SETFD, FD_CLOEXEC)
        _ = fcntl(r.fd, F_SETFL, fcntl(r.fd, F_GETFL) | O_NONBLOCK)
        run = r
        let writeFd = dup(r.fd)
        if writeFd >= 0 {
            _ = fcntl(writeFd, F_SETFD, FD_CLOEXEC)
            r.writeChannel = DispatchIO(type: .stream, fileDescriptor: writeFd, queue: writeQueue) { _ in
                close(writeFd)
            }
        }
        let source = DispatchSource.makeReadSource(fileDescriptor: r.fd, queue: readQueue)
        // Strong on purpose: dispatch drops both blocks once the source is
        // cancelled, which ends the cycle Run -> source -> handler -> Run.
        source.setEventHandler { [weak self] in self?.readAvailable(r) }
        // The descriptor closes only once nothing reads it any more.
        source.setCancelHandler { close(r.fd) }
        r.readSource = source
        source.activate()

        let exit = DispatchSource.makeProcessSource(identifier: r.pid, eventMask: .exit, queue: .main)
        exit.setEventHandler { [weak self, weak r] in
            guard let r else { return }
            // Its terminal is gone already: `terminate` still asks whether it ended.
            guard let self else { r.exited = true; return }
            self.processExited(r)
        }
        r.exitSource = exit
        exit.activate()
        // Gone before the source was armed: NOTE_EXIT would never come.
        if kill(r.pid, 0) != 0, errno == ESRCH {
            DispatchQueue.main.async { [weak self] in self?.processExited(r) }
        }
    }

    /// Read queue.
    private func readAvailable(_ r: Run) {
        // A few big reads per event, then back to the queue: a terminal that
        // prints without pause must not keep its thread forever.
        for _ in 0..<16 {
            let n = buffer.withUnsafeMutableBytes { read(r.fd, $0.baseAddress, $0.count) }
            if n > 0 {
                delegate?.dataReceived(slice: buffer[0..<n])
                if n < buffer.count { return }
                continue
            }
            if n < 0, errno == EAGAIN || errno == EINTR { return }
            // 0 or EIO: nobody holds the other side of the pty any more.
            r.eof = true
            r.readSource?.cancel()
            DispatchQueue.main.async { [weak self] in self?.finishIfDone(r) }
            return
        }
    }

    /// Main.
    private func processExited(_ r: Run) {
        guard !r.exited else { return }
        r.exited = true
        r.exitSource?.cancel()
        if r.child {
            var status: Int32 = 0
            if waitpid(r.pid, &status, WNOHANG) == r.pid {
                // WIFEXITED / WEXITSTATUS by hand: the macros are not imported.
                if status & 0x7F == 0 { r.exitCode = (status >> 8) & 0xFF }
            }
        }
        if r.eof {
            finishIfDone(r)
        } else {
            DispatchQueue.main.asyncAfter(deadline: .now() + Self.drainTimeout) { [weak self] in
                self?.finishIfDone(r, force: true)
            }
        }
    }

    /// Main: the process is gone and its output read (or the wait is over).
    private func finishIfDone(_ r: Run, force: Bool = false) {
        guard r.exited, r.eof || force, !r.finished else { return }
        r.finished = true
        readQueue.async { r.readSource?.cancel() }
        r.writeChannel?.close(flags: .stop)
        guard run === r else { return }
        run = nil
        if r.detached { return }
        delegate?.processTerminated(self, exitCode: r.exitCode)
    }

    func send(data: ArraySlice<UInt8>) {
        guard let r = run, !r.finished, let channel = r.writeChannel, !data.isEmpty else { return }
        let bytes = data.withUnsafeBytes { DispatchData(bytes: $0) }
        channel.write(offset: 0, data: bytes, queue: writeQueue) { _, _, _ in }
    }

    @discardableResult
    func updateWindowSize(_ size: inout winsize) -> Bool {
        guard let r = run, !r.finished else { return false }
        return ioctl(r.fd, TIOCSWINSZ, &size) == 0
    }

    /// Ends the session like closing a terminal window: SIGHUP to the
    /// foreground job and the shell (an interactive zsh ignores SIGTERM, and
    /// the keeper's copy of the pty keeps the kernel from hanging up), SIGKILL
    /// to whatever is still there after 5 s.
    func terminate() {
        guard let r = run, !r.exited else { return }
        let fg = r.finished ? -1 : tcgetpgrp(r.fd)
        if fg > 1, fg != getpgrp() { kill(-fg, SIGHUP) }
        kill(r.pid, SIGHUP)
        DispatchQueue.main.asyncAfter(deadline: .now() + 5) {
            guard !r.exited else { return }
            if fg > 1, fg != getpgrp() { kill(-fg, SIGKILL) }
            kill(r.pid, SIGKILL)
            Log.info("window", "terminal process \(r.pid) did not exit on SIGHUP, killed")
        }
    }

    /// Qeepl quits (0.4.195): stop reading and let the shell be. Waits for a
    /// read in flight, so everything read so far has reached the delegate;
    /// so `dataReceived` must never wait for main (`OutputTap.released`).
    func detach() {
        guard let r = run else { return }
        r.detached = true
        r.exitSource?.cancel()
        readQueue.sync { r.readSource?.cancel() }
        run = nil
    }
}
