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

        let src = DispatchSource.makeReadSource(fileDescriptor: listenFD, queue: .global(qos: .userInitiated))
        src.setEventHandler { [weak self] in self?.acceptOne() }
        source = src
        src.resume()
    }

    func stop() {
        worldWatch.stop()
        for stream in worldStreams.values { stream.close() }
        worldStreams.removeAll()
        worldBuilder.reset()
        source?.cancel()
        source = nil
        if listenFD >= 0 { close(listenFD); listenFD = -1 }
        unlink(Self.socketPath)
    }

    private func acceptOne() {
        let conn = accept(listenFD, nil, nil)
        guard conn >= 0 else { return }
        DispatchQueue.global(qos: .userInitiated).async { [weak self] in
            self?.serve(conn: conn)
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

    private func serve(conn: Int32) {
        var ownsConnection = true
        defer { if ownsConnection { close(conn) } }
        // A client that connects and never sends a newline must not park a
        // GCD worker thread in read() forever: a few stuck callers would
        // starve the global pool (~64 threads) for the whole app.
        var one: Int32 = 1
        _ = setsockopt(conn, SOL_SOCKET, SO_NOSIGPIPE, &one, socklen_t(MemoryLayout<Int32>.size))
        var tv = timeval(tv_sec: 5, tv_usec: 0)
        _ = setsockopt(conn, SOL_SOCKET, SO_RCVTIMEO, &tv, socklen_t(MemoryLayout<timeval>.size))
        _ = setsockopt(conn, SOL_SOCKET, SO_SNDTIMEO, &tv, socklen_t(MemoryLayout<timeval>.size))
        var buffer = Data()
        var chunk = [UInt8](repeating: 0, count: 8192)
        // Room for a whole note (`NoteSize.limit`, 1 MB since 0.4.160) in
        // one note-set, escaped, with room to spare.
        while buffer.count < 4 * NoteSize.limit {
            let n = read(conn, &chunk, chunk.count)
            if n <= 0 { break }
            buffer.append(contentsOf: chunk[0..<n])
            if chunk[0..<n].contains(0x0A) { break }
        }
        guard let lineEnd = buffer.firstIndex(of: 0x0A) else { return }
        let line = buffer.prefix(upTo: lineEnd)

        var response: [String: Any] = ["ok": false, "error": "bad request"]
        if var json = try? JSONSerialization.jsonObject(with: Data(line)) as? [String: Any] {
            // Who is asking (0.4.99): the caller's process chain, so a note
            // knows which agent terminal wrote it. Old qeeplctl builds still
            // running inside agents send nothing themselves.
            json["_peer_pids"] = Self.peerAncestry(conn).map { Int($0) }
            if json["cmd"] as? String == "world-watch" {
                DispatchQueue.main.sync { [weak self] in
                    guard let self, self.controller != nil else { return }
                    let stream = WorldWatchSocket(fd: conn)
                    let id = worldWatch.subscribe { [weak stream] in stream?.enqueue($0) }
                    stream.onClose = { [weak self] in
                        self?.worldWatch.unsubscribe(id)
                        self?.worldStreams.removeValue(forKey: id)
                        if self?.worldWatch.isRunning == false { self?.worldBuilder.reset() }
                    }
                    worldStreams[id] = stream
                    stream.start()
                    ownsConnection = false
                }
                if !ownsConnection { return }
            }
            var result: [String: Any] = [:]
            DispatchQueue.main.sync { [weak self] in
                if json["cmd"] as? String == "world-watch-status", let self {
                    result = ["ok": true, "subscribers": worldWatch.subscriberCount,
                              "running": worldWatch.isRunning, "snapshotCount": worldWatch.snapshotCount,
                              "sequence": worldWatch.sequence]
                } else {
                    result = self?.controller?.handleControl(json) ?? ["ok": false, "error": "not ready"]
                }
            }
            response = result
        }

        if var out = try? JSONSerialization.data(withJSONObject: response) {
            out.append(0x0A)
            out.withUnsafeBytes { raw in
                var offset = 0
                while offset < raw.count {
                    let n = write(conn, raw.baseAddress!.advanced(by: offset), raw.count - offset)
                    if n <= 0 { break }
                    offset += n
                }
            }
        }
    }
}
