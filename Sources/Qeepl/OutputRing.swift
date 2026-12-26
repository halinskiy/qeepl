import Foundation
import SwiftTerm

/// Hand-off between a terminal's parse thread (SwiftTerm direct delivery)
/// and the main thread: bytes accumulate under a lock, and main drains them
/// in one batch per run-loop turn. Main lagging past `backpressure` makes
/// the parse thread wait until main drained (`waitForDrain`), the old
/// delivery behaviour, without blocking on main itself: main may be the one
/// waiting for the read queue (`PtyProcess.detach` on quit, 26.12).
final class OutputTap: @unchecked Sendable {
    enum Wake { case none, async, sync }

    /// Parse thread feeds this view directly; `feed` is nonisolated.
    nonisolated(unsafe) weak var terminal: TerminalView?

    private let lock = NSCondition()
    private var pending = Data()
    private var drainScheduled = false
    static let backpressure = 1_048_576
    private var mutedFlag = false
    private var releasedFlag = false

    /// Main, before it waits for the read queue: no read waits for a drain
    /// from now on, a waiting one goes on at once.
    var released: Bool {
        get { lock.lock(); defer { lock.unlock() }; return releasedFlag }
        set { lock.lock(); releasedFlag = newValue; lock.broadcast(); lock.unlock() }
    }

    /// A terminal being frozen drops what the dying session still prints
    /// (zsh's "warning: 1 jobs SIGHUPed", the agent's exit output): the
    /// locked window keeps the screen it had.
    var muted: Bool {
        get { lock.lock(); defer { lock.unlock() }; return mutedFlag }
        set { lock.lock(); mutedFlag = newValue; lock.unlock() }
    }

    /// Parse thread: queue bytes, say how main must be woken.
    func add(_ slice: ArraySlice<UInt8>) -> Wake {
        lock.lock()
        defer { lock.unlock() }
        pending.append(contentsOf: slice)
        if pending.count > Self.backpressure, !releasedFlag { return .sync }
        if drainScheduled { return .none }
        drainScheduled = true
        return .async
    }

    /// Parse thread, after `.sync` and a drain asked of main: wait until
    /// main took the backlog, or let go (`released`).
    func waitForDrain() {
        lock.lock()
        waiters += 1
        while pending.count > Self.backpressure, !releasedFlag { lock.wait() }
        waiters -= 1
        lock.unlock()
    }
    private var waiters = 0
    /// A read waits in `waitForDrain` now (tests).
    var waiting: Bool { lock.lock(); defer { lock.unlock() }; return waiters > 0 }

    /// Main thread: everything queued so far.
    func take() -> Data {
        lock.lock()
        defer { lock.unlock() }
        let out = pending
        pending = Data()
        drainScheduled = false
        lock.broadcast()
        return out
    }
}

/// Recent raw output of a terminal, kept as the chunks it arrived in. The
/// old contiguous ring re-copied ~192 KB every time it overflowed by 64 KB
/// (three bytes of memcpy on the main thread per byte printed); here
/// overflow just drops whole chunks from the front, and the contiguous copy
/// is built only when someone needs it (mirror attach, scrollback save).
struct OutputRing {
    let cap: Int
    private var chunks: [Data] = []
    private var head = 0
    private(set) var count = 0
    private var trimmed = false

    init(cap: Int) { self.cap = cap }

    mutating func append(_ data: Data) {
        guard !data.isEmpty else { return }
        chunks.append(data)
        count += data.count
        // Keep at least `cap` bytes: drop a head chunk only while the rest
        // still covers the cap.
        while head < chunks.count - 1, count - chunks[head].count >= cap {
            count -= chunks[head].count
            head += 1
            trimmed = true
        }
        if head > 256 {
            chunks.removeFirst(head)
            head = 0
        }
    }

    /// The last `n` bytes (fewer when the ring holds less), zero-based.
    func suffix(_ n: Int) -> Data {
        var out = Data()
        var need = min(n, count)
        var parts: [Data] = []
        var i = chunks.count - 1
        while need > 0, i >= head {
            let c = chunks[i]
            if c.count <= need { parts.append(c); need -= c.count }
            else { parts.append(Data(c.suffix(need))); need = 0 }
            i -= 1
        }
        for c in parts.reversed() { out.append(c) }
        return out
    }

    /// Contiguous, zero-based copy of the last `cap` bytes. After a trim the
    /// copy starts after the first line break (within the first 64 KB), so a
    /// replay does not begin mid escape sequence: the old trimRing rule.
    func data() -> Data {
        var out = Data(capacity: count)
        for c in chunks[head...] { out.append(c) }
        var cutNeeded = trimmed
        if out.count > cap {
            // suffix keeps the parent's indices; Data() re-bases them to zero
            // (the 0.3.9 trimRing crash was exactly a non-zero startIndex).
            out = Data(out.suffix(cap))
            cutNeeded = true
        }
        if cutNeeded, let nl = out.prefix(65_536).firstIndex(of: 0x0A) {
            out = Data(out[(nl + 1)...])
        }
        return out
    }
}
