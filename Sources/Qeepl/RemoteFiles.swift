import AppKit
import UniformTypeIdentifiers

/// A file a window of another machine names, opened on this Mac (17.12).
///
/// A Claude in a mirror of the other Mac, or in an ssh terminal, writes the
/// path of a file it made ("/Users/you/Downloads/Audit.pdf"). That file is
/// not on this Mac: the path was coloured but did nothing, and the person had
/// to reach for the other Mac to look at it. Now a full path ("/…", "~/…") in
/// such a window is a link (`qeepl-file://file?w=<window>&p=<path>`); a click
/// copies the file to `~/Downloads/Qeepl/<machine>/<name>` and opens it in its
/// own app. The copy stays there, a real file to send on.
///
/// - Mirror of the other Mac: this Mac asks the host part by part
///   (`file-read` → `file-part`, 256 KB each). When the host's terminal runs
///   ssh itself, the host first copies the file from its server.
/// - ssh terminal here: `ssh <the terminal's connection> cat -- <path>`.
///
/// The toast of a copy has Cancel (18.12: a video of a few hundred MB could
/// only be waited out), and a link's card shows the copy in Finder.
///
/// Main thread, except the `static` helpers.
final class RemoteFiles {
    static let shared = RemoteFiles()
    static let scheme = "qeepl-file"
    static let partBytes = 262_144
    static let maxBytes = Int64(RemoteFileTransfer.maxFileBytes)
    static let partTimeout: TimeInterval = 30
    /// The first part may wait for the host to copy the file from its server.
    static let firstPartTimeout: TimeInterval = 300
    /// Where copies go; tests put their own.
    static var root = FileManager.default.homeDirectoryForCurrentUser
        .appendingPathComponent("Downloads", isDirectory: true)
        .appendingPathComponent("Qeepl", isDirectory: true)
    /// Opens the copy; tests put their own.
    static var openFile: (URL) -> Void = { NSWorkspace.shared.open($0) }
    /// Shows the copy in Finder; tests put their own.
    static var revealFile: (URL) -> Void = { NSWorkspace.shared.activateFileViewerSelecting([$0]) }

    struct Failure: Error {
        let message: String
        /// The person stopped the copy: no error to show.
        var cancelled = false
        init(_ message: String) { self.message = message }
        static var stopped: Failure {
            var f = Failure(L("Cancelled"))
            f.cancelled = true
            return f
        }
    }

    /// What happens to the copy once it is here.
    enum After { case open, reveal, keep }

    /// The size of a file and when it last changed: whether the copy here
    /// is as new as the file there (18.12: a click copied a video of a few
    /// hundred MB again, though its copy was here and the file the same).
    struct Stamp: Equatable {
        let size: Int64
        /// Seconds since 1970.
        let mtime: Double

        init(size: Int64, mtime: Double) {
            self.size = size
            self.mtime = mtime
        }

        /// A regular file here, or nil.
        init?(file: URL) {
            var info = stat()
            guard stat(file.path, &info) == 0, (info.st_mode & S_IFMT) == S_IFREG else { return nil }
            self.init(size: Int64(info.st_size),
                      mtime: Double(info.st_mtimespec.tv_sec) + Double(info.st_mtimespec.tv_nsec) / 1e9)
        }

        /// `self` is the copy here: as long as the file there, and made after
        /// it last changed (a second for clocks and rounding).
        func isSame(size: Int64, mtime: Double) -> Bool { size == self.size && mtime <= self.mtime + 1 }
    }

    // MARK: - Links

    /// Only full paths: a relative one or a bare name means the other
    /// machine's folder, which this Mac does not know.
    static func isFullPath(_ written: String) -> Bool {
        (written.hasPrefix("/") && written.count > 1) || (written.hasPrefix("~/") && written.count > 2)
    }

    static func link(window: String, path: String) -> URL? {
        var c = URLComponents()
        c.scheme = scheme
        c.host = "file"
        c.queryItems = [URLQueryItem(name: "w", value: window), URLQueryItem(name: "p", value: path)]
        return c.url
    }

    static func parse(_ url: URL) -> (window: String, path: String)? {
        guard url.scheme == scheme, let items = URLComponents(url: url, resolvingAgainstBaseURL: false)?.queryItems,
              let w = items.first(where: { $0.name == "w" })?.value, !w.isEmpty,
              let p = items.first(where: { $0.name == "p" })?.value, isFullPath(p) else { return nil }
        return (w, p)
    }

    // MARK: - The copy here

    /// A folder name for a machine: "Sam’s MacBook Air", "a server".
    static func folderName(_ machine: String) -> String {
        let cleaned = machine.map { "/:\\".contains($0) ? "-" : $0 }
        let name = String(cleaned).trimmingCharacters(in: .whitespacesAndNewlines.union(CharacterSet(charactersIn: ".")))
        return name.isEmpty ? "Other" : name
    }

    static func destination(for path: String, machine: String, root: URL) -> URL? {
        let name = (path as NSString).lastPathComponent
        guard RemoteFileTransfer.validName(name), name != "~" else { return nil }
        return root.appendingPathComponent(folderName(machine), isDirectory: true).appendingPathComponent(name)
    }

    // MARK: - ssh

    /// `ssh` arguments that print the file at `path` on the terminal's
    /// server: the terminal's own connection (options, host), no tty, no
    /// password prompt.
    static func sshArguments(connection: [String], path: String) -> [String]? {
        sshArguments(connection: connection, command: "cat -- " + remotePath(path))
    }

    /// `ssh` arguments that print the size and the last change of the file
    /// at `path`: GNU `stat` (Linux servers), else BSD (a Mac).
    static func statArguments(connection: [String], path: String) -> [String]? {
        let p = remotePath(path)
        return sshArguments(connection: connection, command: "stat -L -c '%s %Y' -- \(p) 2>/dev/null || stat -L -f '%z %m' -- \(p)")
    }

    /// "1048576 1766050000" → a stamp.
    static func stamp(fromStat output: String) -> Stamp? {
        let parts = output.split(whereSeparator: \.isWhitespace)
        guard parts.count == 2, let size = Int64(parts[0]), let mtime = Double(parts[1]) else { return nil }
        return Stamp(size: size, mtime: mtime)
    }

    private static func sshArguments(connection: [String], command: String) -> [String]? {
        guard connection.count >= 2, URL(fileURLWithPath: connection[0]).lastPathComponent == "ssh" else { return nil }
        // The terminal's own options, less its tty and its forwarded ports:
        // a second -L on the same port only warns, but there is no need.
        let args = SSHSession.withoutForwarding(Array(connection.dropFirst())).filter { !["-t", "-tt"].contains($0) }
        return ["-T", "-o", "BatchMode=yes", "-o", "ConnectTimeout=15", "-o", "ClearAllForwardings=yes"] + args + [command]
    }

    /// The path for the server's shell: "~/" stays outside the quotes, so
    /// the shell there still expands it.
    static func remotePath(_ path: String) -> String {
        path.hasPrefix("~/") ? "~/" + TerminalPane.shellQuote(String(path.dropFirst(2))) : TerminalPane.shellQuote(path)
    }

    /// The stamp of the file at `path` on the terminal's server, nil when it
    /// cannot be told. `done` runs on the main thread.
    static func statOverSSH(connection: [String], path: String, done: @escaping (Stamp?) -> Void) {
        guard let args = statArguments(connection: connection, path: path) else {
            DispatchQueue.main.async { done(nil) }
            return
        }
        let out = Pipe()
        let p = Process()
        p.executableURL = URL(fileURLWithPath: "/usr/bin/ssh")
        p.arguments = args
        p.standardInput = FileHandle.nullDevice
        p.standardOutput = out
        p.standardError = FileHandle.nullDevice
        p.terminationHandler = { proc in
            let said = String(decoding: out.fileHandleForReading.readDataToEndOfFile(), as: UTF8.self)
            let stamp = proc.terminationStatus == 0 ? Self.stamp(fromStat: said) : nil
            DispatchQueue.main.async { done(stamp) }
        }
        do {
            try p.run()
        } catch {
            DispatchQueue.main.async { done(nil) }
        }
    }

    /// Copies the file over ssh to `to`. `done` runs on the main thread.
    /// Returns what stops the copy: ssh ends, the part goes, `done` gets
    /// `Failure.stopped`.
    @discardableResult
    static func copyOverSSH(connection: [String], path: String, to: URL,
                                        done: @escaping (Failure?) -> Void) -> () -> Void {
        guard let args = sshArguments(connection: connection, path: path) else {
            DispatchQueue.main.async { done(Failure(L("Not an ssh terminal"))) }
            return {}
        }
        return copy(running: URL(fileURLWithPath: "/usr/bin/ssh"), args, to: to, done: done)
    }

    /// What a program prints goes to `to`; its last line on stderr is the
    /// failure. stderr is read while it runs (26.12: read only after the
    /// exit, an ssh with `-v` filled the pipe and the copy hung for good).
    static func copy(running program: URL, _ args: [String], to: URL,
                     done: @escaping (Failure?) -> Void) -> () -> Void {
        // Set and read on the main thread only.
        final class Stop { var stopped = false }
        let stop = Stop()
        /// The tail of stderr, filled off the main thread.
        final class Said {
            private let lock = NSLock()
            private var data = Data()
            let ended = DispatchSemaphore(value: 0)
            func add(_ more: Data) {
                lock.lock(); defer { lock.unlock() }
                data.append(more)
                if data.count > 65_536 { data = Data(data.suffix(16_384)) }
            }
            var text: String {
                lock.lock(); defer { lock.unlock() }
                return String(decoding: data, as: UTF8.self)
            }
        }
        let part = to.deletingLastPathComponent().appendingPathComponent("." + to.lastPathComponent + ".part")
        do {
            try FileManager.default.createDirectory(at: to.deletingLastPathComponent(), withIntermediateDirectories: true)
            FileManager.default.createFile(atPath: part.path, contents: nil)
            let out = try FileHandle(forWritingTo: part)
            let errors = Pipe()
            let said = Said()
            errors.fileHandleForReading.readabilityHandler = { handle in
                let data = handle.availableData
                if data.isEmpty {
                    handle.readabilityHandler = nil
                    said.ended.signal()
                } else {
                    said.add(data)
                }
            }
            let p = Process()
            p.executableURL = program
            p.arguments = args
            p.standardInput = FileHandle.nullDevice
            p.standardOutput = out
            p.standardError = errors
            p.terminationHandler = { proc in
                try? out.close()
                // The rest of stderr; a child that keeps it open (a ControlPersist
                // master) is not waited for long.
                if said.ended.wait(timeout: .now() + 2) == .timedOut {
                    errors.fileHandleForReading.readabilityHandler = nil
                }
                let text = said.text.trimmingCharacters(in: .whitespacesAndNewlines)
                var failure: Failure?
                if proc.terminationStatus == 0 && proc.terminationReason == .exit {
                    do {
                        try? FileManager.default.removeItem(at: to)
                        try FileManager.default.moveItem(at: part, to: to)
                        Self.quarantine(to)
                    } catch {
                        failure = Failure(error.localizedDescription)
                    }
                } else {
                    try? FileManager.default.removeItem(at: part)
                    let line = text.split(separator: "\n").last.map(String.init) ?? ""
                    failure = Failure(line.isEmpty ? L("ssh ended with code %d", Int(proc.terminationStatus)) : line)
                }
                DispatchQueue.main.async { done(stop.stopped ? .stopped : failure) }
            }
            do {
                try p.run()
            } catch {
                errors.fileHandleForReading.readabilityHandler = nil
                throw error
            }
            return { [weak p] in
                guard !stop.stopped else { return }
                stop.stopped = true
                if p?.isRunning == true { p?.terminate() }
            }
        } catch {
            try? FileManager.default.removeItem(at: part)
            DispatchQueue.main.async { done(Failure(error.localizedDescription)) }
            return {}
        }
    }

    // MARK: - Opening

    /// A click on a link of `link(window:path:)`.
    func open(_ url: URL) {
        guard let (window, path) = Self.parse(url) else { return }
        fetch(window: window, path: path, then: .open) { _ in }
    }

    /// "Show in Finder" on a link: the copy that is here already, or a new
    /// one once it came.
    func reveal(_ url: URL) {
        guard let (window, path) = Self.parse(url) else { return }
        if case .success(let source) = source(window: window, path: path),
           FileManager.default.fileExists(atPath: source.copy.path) {
            return Self.revealFile(source.copy)
        }
        fetch(window: window, path: path, then: .reveal) { _ in }
    }

    /// Where a window's file comes from, and where it is or goes here.
    enum Source {
        /// A mirror of the other Mac: `id` is the window's id there.
        case host(id: String, machine: String, to: URL)
        case ssh(connection: [String], machine: String, to: URL)
        /// A window of this Mac: the file itself.
        case here(URL)

        var copy: URL {
            switch self {
            case .host(_, _, let to), .ssh(_, _, let to), .here(let to): to
            }
        }
    }

    func source(window id: String, path: String) -> Result<Source, Failure> {
        guard let controller = RemoteClient.shared.controller ?? RemoteBridge.shared.controller,
              let w = controller.canvasWindows.first(where: { $0.id == id }) else {
            return .failure(Failure(L("The window is gone")))
        }
        if w.kind == .remote {
            let machine = RemoteClient.shared.connectedHost ?? w.hostBadge ?? L("the other Mac")
            guard let host = RemoteClient.shared.hostID(of: w) else {
                return .failure(Failure(L("Reconnect to %@ to open its files", machine)))
            }
            guard let to = Self.destination(for: path, machine: machine, root: Self.root) else {
                return .failure(Failure(L("Not a file name")))
            }
            return .success(.host(id: host, machine: machine, to: to))
        }
        if let pane = w.contentPane as? TerminalPane, let connection = pane.sshConnection() {
            let machine = connection.last.map { String($0.split(separator: "@").last ?? Substring($0)) } ?? "server"
            guard let to = Self.destination(for: path, machine: machine, root: Self.root) else {
                return .failure(Failure(L("Not a file name")))
            }
            return .success(.ssh(connection: connection, machine: machine, to: to))
        }
        // A window of this Mac: the file is here.
        let here = URL(fileURLWithPath: (path as NSString).expandingTildeInPath)
        guard FileManager.default.fileExists(atPath: here.path) else {
            return .failure(Failure(L("No such file on this Mac")))
        }
        return .success(.here(here))
    }

    /// Copies the file a window's machine has at `path` here, then opens or
    /// shows it. Returns where the copy goes, or nil when the window cannot
    /// give files.
    @discardableResult
    func fetch(window id: String, path: String, then after: After,
               done: @escaping (Result<URL, Failure>) -> Void) -> URL? {
        dispatchPrecondition(condition: .onQueue(.main))
        let source: Source
        switch self.source(window: id, path: path) {
        case .failure(let failure):
            fail(path, failure, done)
            return nil
        case .success(let s):
            source = s
        }
        let to = source.copy
        switch source {
        case .here:
            Self.finish(to, after)
            done(.success(to))
            return to
        case .host(let host, let machine, _):
            guard copying.insert(to.path).inserted else { return to }
            // A copy that is here already: the first part tells whether it is
            // as new, and only then does the toast come up.
            let kept = Stamp(file: to)
            if kept == nil { showCopying(to, from: machine, progress: nil) }
            let rid = read(host: host, path: path, to: to, kept: kept,
                           done: finished(to, path: path, machine: machine, after, done))
            // A read that could not start has ended already.
            if readings[rid] != nil { stops[to.path] = { [weak self] in self?.stopReading(rid) } }
            // No answer soon (the other Mac first copies the file from its
            // server): the toast comes up as for any copy.
            if kept != nil {
                DispatchQueue.main.asyncAfter(deadline: .now() + 0.6) { [weak self] in
                    guard let self, let r = self.readings[rid], r.quiet else { return }
                    r.quiet = false
                    self.showCopying(to, from: machine, progress: nil)
                }
            }
        case .ssh(let connection, let machine, _):
            guard copying.insert(to.path).inserted else { return to }
            let end = finished(to, path: path, machine: machine, after, done)
            let copy = { [weak self] in
                guard let self else { return }
                self.showCopying(to, from: machine, progress: nil)
                self.stops[to.path] = Self.copyOverSSH(connection: connection, path: path, to: to, done: end)
            }
            guard let kept = Stamp(file: to) else {
                copy()
                return to
            }
            // A copy that is here already: the server tells whether it is as new.
            Self.statOverSSH(connection: connection, path: path) { there in
                if let there, kept.isSame(size: there.size, mtime: there.mtime) { end(nil) } else { copy() }
            }
        }
        return to
    }

    /// Stops the copy that goes to `to`; what came of it goes too.
    func cancel(_ to: URL) {
        guard let stop = stops.removeValue(forKey: to.path) else { return }
        Log.info("files", "the copy to \(to.path) was cancelled")
        stop()
    }

    private static func finish(_ file: URL, _ after: After) {
        switch after {
        case .open: runsCode(file) ? revealFile(file) : openFile(file)
        case .reveal: revealFile(file)
        case .keep: break
        }
    }

    /// Programs, scripts, installers and files that open something else
    /// (a Terminal profile, a location file): a click shows them in Finder
    /// instead of running them (26.12). Plain folders still open.
    static func runsCode(_ file: URL) -> Bool {
        let ext = file.pathExtension.lowercased()
        if programExtensions.contains(ext) { return true }
        if let type = UTType(filenameExtension: ext),
           [UTType.executable, .script, .application, .diskImage].contains(where: type.conforms(to:)) { return true }
        let values = try? file.resourceValues(forKeys: [.isDirectoryKey, .isPackageKey, .isExecutableKey])
        if values?.isDirectory == true { return values?.isPackage == true }
        return values?.isExecutable == true
    }

    static var programExtensions: Set<String> { OpenLink.runs }

    /// A copy from another machine is marked as downloaded when it lands,
    /// as a browser would: Gatekeeper asks before anything in it runs (26.12).
    static func quarantine(_ file: URL) {
        var url = file
        var values = URLResourceValues()
        values.quarantineProperties = [kLSQuarantineAgentNameKey as String: "Qeepl",
                                       kLSQuarantineTypeKey as String: kLSQuarantineTypeOtherDownload as String]
        do {
            try url.setResourceValues(values)
        } catch {
            Log.warn("files", "could not mark \(file.lastPathComponent) as downloaded: \(error.localizedDescription)")
        }
    }

    private func finished(_ to: URL, path: String, machine: String, _ after: After,
                          _ done: @escaping (Result<URL, Failure>) -> Void) -> (Failure?) -> Void {
        { [weak self] failure in
            guard let self else { return }
            self.copying.remove(to.path)
            self.stops[to.path] = nil
            let name = (path as NSString).lastPathComponent
            if let failure {
                guard !failure.cancelled else {
                    if Toast.shared.text?.hasPrefix(L("Copying %@", name)) == true { Toast.shared.hide() }
                    return done(.failure(failure))
                }
                return self.fail(path, failure, done)
            }
            Log.info("files", "copied \(name) from \(machine) to \(to.path)")
            Self.finish(to, after)
            Toast.shared.show(L("%@ from %@ is in Downloads/Qeepl", name, machine), kind: .success, duration: 4,
                              button: after == .reveal ? nil : ToastButton(title: L("Show in Finder")) {
                                  Self.revealFile(to)
                              })
            done(.success(to))
        }
    }

    /// The toast of a copy on its way, with Cancel.
    private func showCopying(_ to: URL, from machine: String?, progress: Double?) {
        let name = to.lastPathComponent
        let text = machine.map { L("Copying %@ from %@…", name, $0) } ?? L("Copying %@…", name)
        Toast.shared.show(text, kind: .progress, duration: nil, progress: progress,
                          button: ToastButton(title: L("Cancel")) { [weak self] in self?.cancel(to) })
    }

    /// Copies on their way, by where they go: a second click waits for the first.
    private var copying: Set<String> = []
    /// What stops each copy on its way, by where it goes.
    private var stops: [String: () -> Void] = [:]

    private func fail(_ path: String, _ failure: Failure, _ done: (Result<URL, Failure>) -> Void) {
        let name = (path as NSString).lastPathComponent
        Log.warn("files", "could not copy \(path): \(failure.message)")
        Toast.shared.show(L("%@: %@", name, failure.message), kind: .error, duration: 6)
        done(.failure(failure))
    }

    // MARK: - From the host, part by part (client side)

    private final class Reading {
        let to: URL
        let part: URL
        let handle: FileHandle
        let host: String
        let path: String
        var offset: Int64 = 0
        var timer: Timer?
        /// The copy already here, when there is one: a first part that says
        /// the file is the same ends the read, and the copy stays.
        let kept: Stamp?
        /// The toast is not up yet: it comes with the first part, once the file needs copying.
        var quiet: Bool
        /// The file did not change: the copy here stays as it is.
        var same = false
        let done: (Failure?) -> Void
        init(to: URL, part: URL, handle: FileHandle, host: String, path: String, kept: Stamp?,
             done: @escaping (Failure?) -> Void) {
            self.to = to; self.part = part; self.handle = handle; self.host = host; self.path = path
            self.kept = kept; self.quiet = kept != nil; self.done = done
        }
    }
    private var readings: [String: Reading] = [:]
    /// Sends a request to the host; false without a connection. Tests put their own.
    var sendToHost: ([String: Any]) -> Bool = { RemoteClient.shared.sendFileRequest($0) }
    /// Tells the host a read stopped, so it drops what it copied from its
    /// server for it. Tests put their own.
    var stopOnHost: ([String: Any]) -> Void = { RemoteClient.shared.sendFileReadStop($0) }

    /// Returns the read's id.
    @discardableResult
    func read(host: String, path: String, to: URL, kept: Stamp? = nil, done: @escaping (Failure?) -> Void) -> String {
        let part = to.deletingLastPathComponent().appendingPathComponent("." + to.lastPathComponent + ".part")
        let rid = UUID().uuidString
        do {
            try FileManager.default.createDirectory(at: to.deletingLastPathComponent(), withIntermediateDirectories: true)
            FileManager.default.createFile(atPath: part.path, contents: nil)
            let handle = try FileHandle(forWritingTo: part)
            readings[rid] = Reading(to: to, part: part, handle: handle, host: host, path: path, kept: kept, done: done)
            ask(rid)
        } catch {
            done(Failure(error.localizedDescription))
        }
        return rid
    }

    /// The person stopped the read: no more parts are asked, the part file goes.
    func stopReading(_ rid: String) {
        guard let r = readings[rid] else { return }
        stopOnHost(["cmd": "file-read-stop", "rid": rid, "id": r.host])
        end(rid, .stopped)
    }

    private func ask(_ rid: String) {
        guard let r = readings[rid] else { return }
        guard sendToHost(["cmd": "file-read", "rid": rid, "id": r.host, "path": r.path, "offset": r.offset]) else {
            return end(rid, Failure(L("Reconnect to open files")))
        }
        r.timer?.invalidate()
        let wait = r.offset == 0 ? Self.firstPartTimeout : Self.partTimeout
        let timer = Timer(timeInterval: wait, repeats: false) { [weak self] _ in
            self?.end(rid, Failure(L("No answer from the other Mac: it may run an older Qeepl")))
        }
        RunLoop.main.add(timer, forMode: .common)
        r.timer = timer
    }

    /// The host's `file-part` event.
    func receivePart(_ obj: [String: Any]) {
        guard let rid = obj["rid"] as? String, let r = readings[rid] else { return }
        r.timer?.invalidate()
        if let error = obj["error"] as? String { return end(rid, Failure(error)) }
        guard let offset = (obj["offset"] as? NSNumber)?.int64Value, offset == r.offset,
              let size = (obj["size"] as? NSNumber)?.int64Value, (0...Self.maxBytes).contains(size),
              let b64 = obj["data"] as? String, let data = Data(base64Encoded: b64) else {
            return end(rid, Failure(L("The other Mac sent a broken part")))
        }
        if offset == 0, let kept = r.kept, let mtime = (obj["mtime"] as? NSNumber)?.doubleValue,
           kept.isSame(size: size, mtime: mtime) {
            r.same = true
            return end(rid, nil)
        }
        if r.quiet {
            r.quiet = false
            showCopying(r.to, from: nil, progress: size > Int64(Self.partBytes) * 4 ? 0 : nil)
        }
        do {
            try r.handle.write(contentsOf: data)
        } catch {
            return end(rid, Failure(error.localizedDescription))
        }
        r.offset += Int64(data.count)
        if size > Int64(Self.partBytes) * 4 {
            showCopying(r.to, from: nil, progress: Double(r.offset) / Double(max(size, 1)))
        }
        if r.offset >= size {
            return end(rid, nil)
        }
        guard !data.isEmpty else { return end(rid, Failure(L("The file got shorter while it was copied"))) }
        ask(rid)
    }

    private func end(_ rid: String, _ failure: Failure?) {
        guard let r = readings.removeValue(forKey: rid) else { return }
        r.timer?.invalidate()
        try? r.handle.close()
        var failure = failure
        if failure == nil, !r.same {
            do {
                try? FileManager.default.removeItem(at: r.to)
                try FileManager.default.moveItem(at: r.part, to: r.to)
                Self.quarantine(r.to)
            } catch {
                failure = Failure(error.localizedDescription)
            }
        }
        if failure != nil || r.same { try? FileManager.default.removeItem(at: r.part) }
        r.done(failure)
    }

    /// The connection to the host dropped: what was being copied stops.
    func hostGone() {
        for rid in Array(readings.keys) { end(rid, Failure(L("The connection to the other Mac dropped"))) }
    }

    // MARK: - Giving parts (host side)

    /// Files the host first copied from its terminal's server, by request.
    private var served: [String: (file: URL, at: Date)] = [:]
    static var servedRoot: URL {
        FileManager.default.temporaryDirectory.appendingPathComponent("qeepl-file-reads", isDirectory: true)
    }

    /// Answers a client's `file-read`: the part at `offset` of the file at
    /// `path`, on this Mac or, for a terminal here that runs ssh, on its
    /// server. `reply` gets the event's fields.
    func serve(_ obj: [String: Any], controller: CanvasViewController?, reply: @escaping ([String: Any]) -> Void) {
        guard let rid = obj["rid"] as? String, let path = obj["path"] as? String, Self.isFullPath(path) else {
            return reply(["error": L("Not a full path")])
        }
        // The read's id names a folder here: only a UUID (26.12: "../../Documents"
        // made a failed copy delete that folder).
        guard UUID(uuidString: rid) != nil else { return reply(["error": L("Not a valid request")]) }
        let offset = (obj["offset"] as? NSNumber)?.int64Value ?? 0
        dropStaleServed()
        if let copy = served[rid] {
            return Self.readPart(of: copy.file, offset: offset) { [weak self] result in
                self?.answer(rid, offset, result, reply)
            }
        }
        let window = (obj["id"] as? String).flatMap { id in controller?.canvasWindows.first { $0.id == id } }
        if let pane = window?.contentPane as? TerminalPane, let connection = pane.sshConnection() {
            // A later part without its copy: the same path here is another file.
            guard offset == 0 else { return reply(["error": L("The copy from the server is gone: click again")]) }
            guard let file = Self.servedFile(rid: rid, path: path) else { return reply(["error": L("Not a file name")]) }
            servingStops[rid] = Self.copyOverSSH(connection: connection, path: path, to: file) { [weak self] failure in
                guard let self else { return }
                self.servingStops[rid] = nil
                if let failure {
                    Self.removeServed(file)
                    return reply(["error": failure.message])
                }
                self.served[rid] = (file, Date())
                Self.readPart(of: file, offset: 0) { [weak self] result in self?.answer(rid, 0, result, reply) }
            }
            return
        }
        let here = URL(fileURLWithPath: (path as NSString).expandingTildeInPath)
        Self.readPart(of: here, offset: offset) { [weak self] result in self?.answer(rid, offset, result, reply) }
    }

    /// Copies from a server on their way, for reads not answered yet.
    private var servingStops: [String: () -> Void] = [:]

    /// The client's `file-read-stop`: the person cancelled the copy there.
    func stopServing(_ obj: [String: Any]) {
        guard let rid = obj["rid"] as? String else { return }
        servingStops.removeValue(forKey: rid)?()
        forgetServed(rid)
    }

    private func answer(_ rid: String, _ offset: Int64, _ result: Result<Part, Failure>,
                        _ reply: ([String: Any]) -> Void) {
        switch result {
        case .failure(let f):
            forgetServed(rid)
            reply(["error": f.message])
        case .success(let part):
            // When the file last changed, with the first part of a file of
            // this Mac (0.4.465): the client keeps a copy that is as new. A
            // copy from a server has only the time it was made here.
            let own = served[rid] == nil
            // The last part: a copy from a server is not needed any more.
            if offset + Int64(part.data.count) >= part.size { forgetServed(rid) }
            var fields: [String: Any] = ["offset": offset, "size": part.size, "data": part.data.base64EncodedString()]
            if offset == 0, own { fields["mtime"] = part.mtime }
            reply(fields)
        }
    }

    private func forgetServed(_ rid: String) {
        guard let copy = served.removeValue(forKey: rid) else { return }
        Self.removeServed(copy.file)
    }

    /// Where the copy from a server for read `rid` goes: `<root>/<rid>/<name>`;
    /// nil unless `rid` is a UUID, the name a plain file name and the path
    /// stays under `root`.
    static func servedFile(rid: String, path: String, root: URL = servedRoot) -> URL? {
        let name = (path as NSString).lastPathComponent
        guard UUID(uuidString: rid) != nil, RemoteFileTransfer.validName(name) else { return nil }
        let file = root.appendingPathComponent(rid, isDirectory: true).appendingPathComponent(name)
        guard isInside(file.deletingLastPathComponent(), root) else { return nil }
        return file
    }

    /// The folder of a copy from a server goes, never anything outside `root`.
    static func removeServed(_ file: URL, root: URL = servedRoot) {
        let folder = file.deletingLastPathComponent()
        guard isInside(folder, root) else {
            Log.warn("files", "kept \(folder.lastPathComponent): not a copy of a read")
            return
        }
        try? FileManager.default.removeItem(at: folder)
    }

    /// `url` is strictly below `root`, `..` and `.` taken out first.
    static func isInside(_ url: URL, _ root: URL) -> Bool {
        let base = root.standardizedFileURL.path
        return url.standardizedFileURL.path.hasPrefix(base.hasSuffix("/") ? base : base + "/")
    }

    private func dropStaleServed() {
        for (rid, copy) in served where Date().timeIntervalSince(copy.at) > 600 { forgetServed(rid) }
    }

    /// A part of a file: its bytes, the size of the whole file and when it
    /// last changed (seconds since 1970).
    typealias Part = (data: Data, size: Int64, mtime: Double)

    /// One part of a regular file, off the main thread; `done` on the main thread.
    static func readPart(of file: URL, offset: Int64,
                                     done: @escaping (Result<Part, Failure>) -> Void) {
        DispatchQueue.global(qos: .utility).async {
            let result = part(of: file, offset: offset)
            DispatchQueue.main.async { done(result) }
        }
    }

    static func part(of file: URL, offset: Int64, length: Int = partBytes) -> Result<Part, Failure> {
        var info = stat()
        guard stat(file.path, &info) == 0 else { return .failure(Failure(L("No such file there"))) }
        guard (info.st_mode & S_IFMT) == S_IFREG else { return .failure(Failure(L("Not a file"))) }
        guard info.st_size <= maxBytes else { return .failure(Failure(L("Larger than 1 GB"))) }
        guard offset >= 0, offset <= info.st_size else { return .failure(Failure(L("The file got shorter while it was copied"))) }
        guard let handle = try? FileHandle(forReadingFrom: file) else { return .failure(Failure(L("The file cannot be read"))) }
        defer { try? handle.close() }
        do {
            try handle.seek(toOffset: UInt64(offset))
            let data = try handle.read(upToCount: length) ?? Data()
            let mtime = Double(info.st_mtimespec.tv_sec) + Double(info.st_mtimespec.tv_nsec) / 1e9
            return .success((data, Int64(info.st_size), mtime))
        } catch {
            return .failure(Failure(error.localizedDescription))
        }
    }
}
