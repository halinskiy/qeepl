import AppKit

/// Line-delimited JSON over a unix socket. `qeeplctl` (and any agent inside
/// a Qeepl terminal) talks to this to open windows and drive the camera.
final class ControlServer {
    weak var controller: CanvasViewController?

    static var socketPath: String {
        SessionStore.directory.appendingPathComponent("control.sock").path
    }

    private var listenFD: Int32 = -1
    private var source: DispatchSourceRead?
    private let worldBuilder = WorldSnapshotBuilder()
    private lazy var worldWatch = WorldWatch { [unowned self] in
        guard let controller else {
            return WorldSnapshot(profile: "", windows: [], camera: .init(x: 0, y: 0, zoom: 1), tasks: [])
        }
        return worldBuilder.snapshot(controller)
    }
    private var worldStreams: [UUID: WorldWatchSocket] = [:]

    /// Accepts and reads requests, and never waits for main (26.12): each
    /// request used to hold a GCD thread in `main.sync`, and while main hung
    /// they piled up to the pool's limit. Now a request hops to main
    /// asynchronously and is answered from its completion.
    private let io = DispatchQueue(label: "qeepl.control", qos: .userInitiated)
    /// Requests read or waiting for main or for their answer. Past the cap a
    /// new one is answered `busy` at once instead of queueing behind a hung main.
    static let maxInFlight = 32
    private var inFlight = 0  // on io
    /// The time a client has to send its line.
    static let readTimeout: TimeInterval = 5

    func start() {
        let path = Self.socketPath
        unlink(path)

        listenFD = socket(AF_UNIX, SOCK_STREAM, 0)
        guard listenFD >= 0 else { return }

        var addr = sockaddr_un()
        addr.sun_family = sa_family_t(AF_UNIX)
        let maxLen = MemoryLayout.size(ofValue: addr.sun_path) - 1
        guard path.utf8.count <= maxLen else { close(listenFD); listenFD = -1; return }
        withUnsafeMutablePointer(to: &addr.sun_path) { tuplePtr in
            tuplePtr.withMemoryRebound(to: CChar.self, capacity: maxLen + 1) { dst in
                path.withCString { src in _ = strncpy(dst, src, maxLen) }
            }
        }

        let size = socklen_t(MemoryLayout<sockaddr_un>.size)
        let bound = withUnsafePointer(to: &addr) { ptr in
            ptr.withMemoryRebound(to: sockaddr.self, capacity: 1) { sa in
                bind(listenFD, sa, size)
            }
        }
        guard bound == 0, listen(listenFD, 16) == 0 else {
            close(listenFD); listenFD = -1; return
        }

        let fd = listenFD
        let src = DispatchSource.makeReadSource(fileDescriptor: fd, queue: io)
        src.setEventHandler { [weak self] in self?.acceptOne(fd) }
        // The descriptor is closed only once the source let go of it.
        src.setCancelHandler { close(fd) }
        source = src
        src.resume()
    }

    func stop() {
        worldWatch.stop()
        for stream in worldStreams.values { stream.close() }
        worldStreams.removeAll()
        worldBuilder.reset()
        if let source { source.cancel() } else if listenFD >= 0 { close(listenFD) }
        source = nil
        listenFD = -1
        unlink(Self.socketPath)
    }

    /// On `io`.
    private func acceptOne(_ listening: Int32) {
        let conn = accept(listening, nil, nil)
        guard conn >= 0 else { return }
        var one: Int32 = 1
        _ = setsockopt(conn, SOL_SOCKET, SO_NOSIGPIPE, &one, socklen_t(MemoryLayout<Int32>.size))
        // The answer may take a while to write (a big note); a client that
        // stops reading is let go after 5 s.
        var tv = timeval(tv_sec: 5, tv_usec: 0)
        _ = setsockopt(conn, SOL_SOCKET, SO_SNDTIMEO, &tv, socklen_t(MemoryLayout<timeval>.size))
        guard inFlight < Self.maxInFlight else {
            Self.write(["ok": false, "error": "busy: Qeepl has \(Self.maxInFlight) requests waiting; try again in a moment"], to: conn)
            close(conn)
            return
        }
        inFlight += 1
        read(conn)
    }

    /// One request or its end, on `io`.
    private func finished(_ conn: Int32, closing: Bool = true) {
        if closing { close(conn) }
        inFlight -= 1
    }

    /// Reads the request line without blocking `io`: a client that connects
    /// and never sends a newline is let go after `readTimeout`.
    private func read(_ conn: Int32) {
        let flags = fcntl(conn, F_GETFL)
        _ = fcntl(conn, F_SETFL, flags | O_NONBLOCK)
        let reader = DispatchSource.makeReadSource(fileDescriptor: conn, queue: io)
        var buffer = Data()
        var line: Data?
        var chunk = [UInt8](repeating: 0, count: 8192)
        reader.setEventHandler {
            // Room for a whole note (`NoteSize.limit`, 1 MB since 0.4.160) in
            // one note-set, escaped, with room to spare.
            while buffer.count < 4 * NoteSize.limit {
                let n = Darwin.read(conn, &chunk, chunk.count)
                if n < 0, errno == EINTR { continue }
                if n < 0, errno == EAGAIN || errno == EWOULDBLOCK { return }
                if n <= 0 { break }
                buffer.append(contentsOf: chunk[0..<n])
                if let end = buffer.firstIndex(of: 0x0A) {
                    line = buffer.prefix(upTo: end)
                    break
                }
            }
            reader.cancel()
        }
        // Past here the source no longer holds the descriptor.
        reader.setCancelHandler { [weak self] in
            guard let self else { close(conn); return }
            _ = fcntl(conn, F_SETFL, flags)
            guard let line else { return self.finished(conn) }
            self.dispatch(line, from: conn)
        }
        reader.resume()
        io.asyncAfter(deadline: .now() + Self.readTimeout) { [weak reader] in
            if let reader, !reader.isCancelled { reader.cancel() }
        }
    }

    /// A whole request line, on `io`: to main, answered from its completion.
    private func dispatch(_ line: Data, from conn: Int32) {
        guard var json = try? JSONSerialization.jsonObject(with: line) as? [String: Any] else {
            Self.write(["ok": false, "error": "bad request"], to: conn)
            return finished(conn)
        }
        // Who is asking (0.4.99): the caller's process chain, so a note
        // knows which agent terminal wrote it. Old qeeplctl builds still
        // running inside agents send nothing themselves.
        json["_peer_pids"] = Self.peerAncestry(conn).map { Int($0) }
        let request = json
        DispatchQueue.main.async { [weak self] in
            guard let self else { Self.write(["ok": false, "error": "not ready"], to: conn); close(conn); return }
            MainActor.assumeIsolated { self.serve(request, conn: conn) }
        }
    }

    /// On main.
    @MainActor
    private func serve(_ request: [String: Any], conn: Int32) {
        let cmd = request["cmd"] as? String
        if cmd == "world-watch", controller != nil {
            let stream = WorldWatchSocket(fd: conn)
            let id = worldWatch.subscribe { [weak stream] in stream?.enqueue($0) }
            stream.onClose = { [weak self] in
                self?.worldWatch.unsubscribe(id)
                self?.worldStreams.removeValue(forKey: id)
                if self?.worldWatch.isRunning == false { self?.worldBuilder.reset() }
            }
            worldStreams[id] = stream
            stream.start()
            // The stream owns the descriptor now; it is not a request in flight.
            io.async { [weak self] in self?.finished(conn, closing: false) }
            return
        }
        if cmd == "world-watch-status" {
            return answer(["ok": true, "subscribers": worldWatch.subscriberCount,
                           "running": worldWatch.isRunning, "snapshotCount": worldWatch.snapshotCount,
                           "sequence": worldWatch.sequence], conn: conn)
        }
        guard let controller else { return answer(["ok": false, "error": "not ready"], conn: conn) }
        controller.handleControl(request) { [weak self] result in
            guard let self else { Self.write(result, to: conn); close(conn); return }
            self.answer(result, conn: conn)
        }
    }

    /// Writes the answer off main (a note can be a megabyte of JSON) and ends the request.
    private func answer(_ response: [String: Any], conn: Int32) {
        DispatchQueue.global(qos: .userInitiated).async { [weak self] in
            Self.write(response, to: conn)
            guard let self else { close(conn); return }
            self.io.async { self.finished(conn) }
        }
    }

    /// The connecting process and its ancestors, nearest first.
    static func peerAncestry(_ conn: Int32) -> [pid_t] {
        var pid: pid_t = 0
        var len = socklen_t(MemoryLayout<pid_t>.size)
        guard getsockopt(conn, SOL_LOCAL, LOCAL_PEERPID, &pid, &len) == 0, pid > 0 else { return [] }
        var chain: [pid_t] = [pid]
        while chain.count < 12, let parent = parentPID(chain.last!), parent > 1, !chain.contains(parent) {
            chain.append(parent)
        }
        return chain
    }

    static func parentPID(_ pid: pid_t) -> pid_t? {
        var info = kinfo_proc()
        var size = MemoryLayout<kinfo_proc>.stride
        var mib: [Int32] = [CTL_KERN, KERN_PROC, KERN_PROC_PID, pid]
        guard sysctl(&mib, 4, &info, &size, nil, 0) == 0, size > 0 else { return nil }
        return info.kp_eproc.e_ppid
    }

    static func write(_ response: [String: Any], to conn: Int32) {
        guard var out = try? JSONSerialization.data(withJSONObject: response) else { return }
        out.append(0x0A)
        out.withUnsafeBytes { raw in
            var offset = 0
            while offset < raw.count {
                let n = Darwin.write(conn, raw.baseAddress!.advanced(by: offset), raw.count - offset)
                if n < 0, errno == EINTR { continue }
                if n <= 0 { break }
                offset += n
            }
        }
    }
}
