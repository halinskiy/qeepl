import Foundation

/// Main-thread subscription state. No subscribers means no timer and no reads.
final class WorldWatch {
    private let snapshot: () -> WorldSnapshot
    private struct Subscription {
        var previous: WorldSnapshot
        var receive: (WorldFrame) -> Void
    }
    private var subscribers: [UUID: Subscription] = [:]
    private var timer: Timer?
    private(set) var sequence: UInt64 = 0
    private(set) var snapshotCount: UInt64 = 0
    var subscriberCount: Int { subscribers.count }
    var isRunning: Bool { timer != nil }

    init(snapshot: @escaping () -> WorldSnapshot) { self.snapshot = snapshot }
    deinit { timer?.invalidate() }

    @discardableResult
    func subscribe(_ receive: @escaping (WorldFrame) -> Void) -> UUID {
        let id = UUID()
        // Each observer keeps its initial baseline: joining during a drag
        // must neither force an early update nor miss a change that reverts
        // before the next timer tick.
        snapshotCount += 1
        let current = snapshot()
        if sequence == 0 { sequence = 1 }
        receive(current.frame(after: nil, sequence: sequence)!)
        subscribers[id] = Subscription(previous: current, receive: receive)
        if timer == nil {
            let t = Timer(timeInterval: 0.25, repeats: true) { [weak self] _ in self?.publish() }
            RunLoop.main.add(t, forMode: .common)
            timer = t
        }
        return id
    }

    func unsubscribe(_ id: UUID) {
        subscribers.removeValue(forKey: id)
        if subscribers.isEmpty {
            timer?.invalidate(); timer = nil
        }
    }

    func stop() {
        subscribers.removeAll()
        timer?.invalidate(); timer = nil
    }

    func publish() {
        guard !subscribers.isEmpty else { return }
        snapshotCount += 1
        let current = snapshot()
        guard subscribers.values.contains(where: { $0.previous != current }) else { return }
        sequence += 1
        for (id, subscription) in subscribers {
            // A no-op delta keeps revisions contiguous for an observer whose
            // initial snapshot already included this tick's world state.
            let frame = current.frame(after: subscription.previous, sequence: sequence)
                ?? WorldFrame(type: "delta", sequence: sequence, profile: current.profile,
                              upsert: [], removed: [], taskEvents: [])
            subscribers[id]?.previous = current
            subscription.receive(frame)
        }
    }
}
