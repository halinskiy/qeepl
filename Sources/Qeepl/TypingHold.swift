import Foundation

/// Output of a terminal the person types in here, held back from the other
/// Mac until they pause ("on the Air I will see the prompt I
/// sent, not the one I type; the live echo is no use and makes typing
/// lag"). Every key redraws a Claude prompt; the other Mac gets the bytes
/// in one piece once typing stops. Nothing is dropped, only held, in order,
/// so the copy there stays exact (0.4.167).
final class TypingHold {
    /// How long after a key the output keeps waiting for the next one.
    let hold: TimeInterval
    /// Past this many held bytes they go out anyway (a paste, a burst).
    let cap: Int
    private let emit: (String, Data) -> Void

    private var held: [String: Data] = [:]
    private var timers: [String: Timer] = [:]
    private var lastKey: [String: Date] = [:]

    init(hold: TimeInterval = 1.2, cap: Int = 1_048_576, emit: @escaping (String, Data) -> Void) {
        self.hold = hold
        self.cap = cap
        self.emit = emit
    }

    func isHolding(_ id: String) -> Bool { held[id] != nil }

    /// True when the bytes were held. False: the caller sends them, after
    /// whatever was held for this terminal went out first.
    func take(_ id: String, _ data: Data, typedAt: Date?, now: Date = Date()) -> Bool {
        if let typedAt, now.timeIntervalSince(typedAt) < hold {
            held[id, default: Data()].append(data)
            lastKey[id] = max(lastKey[id] ?? .distantPast, typedAt)
            if held[id]!.count >= cap {
                release(id)
            } else {
                schedule(id, after: hold - now.timeIntervalSince(lastKey[id]!))
            }
            return true
        }
        if held[id] != nil { release(id) }
        return false
    }

    private func schedule(_ id: String, after delay: TimeInterval) {
        guard timers[id] == nil else { return }
        timers[id] = Timer.scheduledTimer(withTimeInterval: max(0.05, delay), repeats: false) { [weak self] _ in
            guard let self else { return }
            self.timers[id] = nil
            let left = self.hold - Date().timeIntervalSince(self.lastKey[id] ?? .distantPast)
            if left > 0.02 { self.schedule(id, after: left) } else { self.release(id) }
        }
    }

    /// What was held goes out now.
    func release(_ id: String) {
        timers.removeValue(forKey: id)?.invalidate()
        lastKey[id] = nil
        guard let data = held.removeValue(forKey: id), !data.isEmpty else { return }
        emit(id, data)
    }

    func releaseAll() { for id in Array(held.keys) { release(id) } }

    /// Dropped: a fresh snapshot (the output ring) carries it already.
    func discard(_ id: String? = nil) {
        for i in id.map({ [$0] }) ?? Array(Set(held.keys).union(timers.keys)) {
            timers.removeValue(forKey: i)?.invalidate()
            held[i] = nil
            lastKey[i] = nil
        }
    }
}
