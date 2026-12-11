import Foundation
import QuartzCore

/// Per-key batching on the main queue. Values submitted for a key merge
/// (`merge`) until the key flushes; each key flushes at most once per
/// `interval`. With `leadingEdge` a key that has been quiet for a whole
/// interval flushes at the end of the current run-loop turn instead of
/// waiting: a keystroke's echo goes out at once, only bursts are batched.
/// `flushWhen` forces an immediate flush (size caps).
///
/// Used for host terminal output (append, leading edge) and for frame
/// events on both sides of Remote (last write wins, trailing edge).
/// Main thread only.
final class Coalescer<Key: Hashable, Value> {
    let interval: CFTimeInterval
    let leadingEdge: Bool
    private let merge: (inout Value, Value) -> Void
    private let flushWhen: ((Value) -> Bool)?
    private let emit: (Key, Value) -> Void

    private var pending: [Key: Value] = [:]
    private var armed: Set<Key> = []
    private var lastFlush: [Key: CFTimeInterval] = [:]

    init(interval: CFTimeInterval, leadingEdge: Bool = false,
         merge: @escaping (inout Value, Value) -> Void = { $0 = $1 },
         flushWhen: ((Value) -> Bool)? = nil,
         emit: @escaping (Key, Value) -> Void) {
        self.interval = interval
        self.leadingEdge = leadingEdge
        self.merge = merge
        self.flushWhen = flushWhen
        self.emit = emit
    }

    func submit(_ key: Key, _ value: Value) {
        // In place (no `if var`): a copied Data would be duplicated on append.
        if pending[key] != nil {
            merge(&pending[key]!, value)
        } else {
            pending[key] = value
        }
        if let flushWhen, flushWhen(pending[key]!) {
            flush(key)
            return
        }
        guard !armed.contains(key) else { return }
        armed.insert(key)
        var delay = interval
        if leadingEdge {
            let since = CACurrentMediaTime() - (lastFlush[key] ?? 0)
            delay = since >= interval ? 0 : interval - since
        }
        let fire: () -> Void = { [weak self] in
            guard let self else { return }
            self.armed.remove(key)
            self.flush(key)
        }
        if delay == 0 {
            DispatchQueue.main.async(execute: fire)
        } else {
            DispatchQueue.main.asyncAfter(deadline: .now() + delay, execute: fire)
        }
    }

    /// Sends what is pending for `key` now (ordering barrier before an event
    /// that must follow the bytes). A timer still armed for the key fires
    /// later and flushes whatever arrived meanwhile.
    func flush(_ key: Key) {
        guard let value = pending.removeValue(forKey: key) else { return }
        lastFlush[key] = CACurrentMediaTime()
        emit(key, value)
    }

    func flushAll() {
        for key in Array(pending.keys) { flush(key) }
    }

    /// Drops pending data for `key` (it is already covered by a snapshot,
    /// or its window is gone).
    func discard(_ key: Key) {
        pending.removeValue(forKey: key)
        lastFlush.removeValue(forKey: key)
    }

    func discardAll() {
        pending = [:]
        lastFlush = [:]
    }
}
