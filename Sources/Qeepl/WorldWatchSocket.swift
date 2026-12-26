import Foundation

/// Owns a subscribed socket. Encoding and bounded writes never run on main.
/// Slow readers are disconnected rather than losing an incremental frame.
final class WorldWatchSocket {
    private let fd: Int32
    private let queue = DispatchQueue(label: "qeepl.world-watch.writer", qos: .utility)
    private let lock = NSLock()
    private var pending: [WorldFrame] = []
    private var draining = false
    private var closed = false
    private var source: DispatchSourceRead?
    var onClose: (() -> Void)?

    init(fd: Int32) {
        self.fd = fd
        var one: Int32 = 1
        _ = setsockopt(fd, SOL_SOCKET, SO_NOSIGPIPE, &one, socklen_t(MemoryLayout<Int32>.size))
    }

    func start() {
        var timeout = timeval(tv_sec: 1, tv_usec: 0)
        _ = setsockopt(fd, SOL_SOCKET, SO_SNDTIMEO, &timeout, socklen_t(MemoryLayout<timeval>.size))
        let source = DispatchSource.makeReadSource(fileDescriptor: fd, queue: queue)
        source.setEventHandler { [weak self] in
            guard let self else { return }
            var byte: UInt8 = 0
            let n = recv(self.fd, &byte, 1, MSG_PEEK | MSG_DONTWAIT)
            if n == 0 || (n < 0 && errno != EAGAIN && errno != EWOULDBLOCK) { self.close() }
            // This is a one-request stream; further input is not a command.
            if n > 0 { self.close() }
        }
        // The descriptor is closed only once the source let go of it: closed
        // right after cancel() it could be reused by the next socket while
        // the source still watched it (26.12).
        let fd = self.fd
        source.setCancelHandler { Darwin.close(fd) }
        self.source = source
        source.resume()
    }

    func enqueue(_ frame: WorldFrame) {
        lock.lock()
        guard !closed else { lock.unlock(); return }
        guard pending.count < 8 else { lock.unlock(); close(); return }
        pending.append(frame)
        let startDrain = !draining
        draining = true
        lock.unlock()
        if startDrain { queue.async { [weak self] in self?.drain() } }
    }

    private func drain() {
        while true {
            lock.lock()
            guard !closed, !pending.isEmpty else { draining = false; lock.unlock(); return }
            let frame = pending.removeFirst()
            lock.unlock()
            guard var data = try? JSONEncoder().encode(frame), data.count <= 8 * 1024 * 1024 else { close(); return }
            data.append(0x0A)
            let sent = data.withUnsafeBytes { raw -> Bool in
                var offset = 0
                let deadline = DispatchTime.now().uptimeNanoseconds + 1_000_000_000
                while offset < raw.count {
                    let now = DispatchTime.now().uptimeNanoseconds
                    guard now < deadline else { return false }
                    let count = send(fd, raw.baseAddress!.advanced(by: offset), raw.count - offset, MSG_DONTWAIT)
                    if count < 0, errno == EINTR { continue }
                    if count < 0, errno == EAGAIN || errno == EWOULDBLOCK {
                        var writable = pollfd(fd: fd, events: Int16(POLLOUT), revents: 0)
                        let remaining = Int32(max(1, (deadline - now) / 1_000_000))
                        let ready = poll(&writable, 1, remaining)
                        if ready < 0, errno == EINTR { continue }
                        guard ready > 0, writable.revents & Int16(POLLOUT) != 0 else { return false }
                        continue
                    }
                    guard count > 0 else { return false }
                    offset += count
                }
                return true
            }
            if !sent { close(); return }
        }
    }

    func close() {
        lock.lock()
        guard !closed else { lock.unlock(); return }
        closed = true
        pending.removeAll()
        lock.unlock()
        // Interrupt an outstanding write before scheduling final descriptor
        // release; it must not be reused while the writer still holds it.
        shutdown(fd, SHUT_RDWR)
        queue.async { [self] in
            if let source { source.cancel() } else { Darwin.close(fd) }
            source = nil
        }
        DispatchQueue.main.async { [weak self] in self?.onClose?() }
    }
}
