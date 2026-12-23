import AppKit

/// How many requests this Mac sent to its Cloudflare workers today (0.4.471).
/// The free plan gives the whole account 100 000 a day: on 18.12.2026 Qeepl
/// alone asked more, and every other site there could have stopped answering.
/// Past the ceiling nothing goes by itself until the next UTC day; what the
/// person does (share, stop, send) always goes.
@MainActor
enum WorkerBudget {
    static let ceiling = 5000
    static var defaults: UserDefaults = .standard
    private static let dayKey = "workers.day", countKey = "workers.count"
    private static var saidOn = ""

    static func day(_ now: Date) -> String { String(ISO8601DateFormatter.shared.string(from: now).prefix(10)) }

    static func count(now: Date = Date()) -> Int {
        defaults.string(forKey: dayKey) == day(now) ? defaults.integer(forKey: countKey) : 0
    }

    /// A request Qeepl makes by itself: false means it must not go now.
    static func spend(now: Date = Date()) -> Bool {
        guard count(now: now) < ceiling else {
            if saidOn != day(now) {
                saidOn = day(now)
                Log.error("workers", "\(ceiling) requests to the workers today: nothing more goes by itself until 00:00 UTC")
            }
            return false
        }
        person(now: now)
        return true
    }

    /// A request the person asked for: counted, never held back.
    static func person(now: Date = Date()) {
        let n = count(now: now) + 1
        defaults.set(day(now), forKey: dayKey)
        defaults.set(n, forKey: countKey)
    }

    /// Seconds to the next UTC day and a little more, so the Macs do not all start at once.
    static func untilTomorrow(now: Date = Date()) -> TimeInterval {
        let t = now.timeIntervalSince1970
        return 86400 - t.truncatingRemainder(dividingBy: 86400) + .random(in: 60...900)
    }
}

/// One line to a worker's room, open while needed (0.4.471): the room says
/// when there is something, nobody asks by the clock. It sleeps there and
/// costs one request per connection. A lost line comes back after longer and
/// longer pauses with a spread, so an outage or a spent limit makes no storm.
@MainActor
final class WorkerLink {
    static let pingEvery: TimeInterval = 60
    static let longestWait: TimeInterval = 300
    /// A line that held this long was a good one: the next loss starts over.
    static let heldFor: TimeInterval = 60

    var makeSocket: (URLRequest) -> CanvasShareSocket = { WebCanvasShareSocket($0) }
    /// Every message but the first of a connection, which only says it is up.
    var onMessage: (([String: Any]) -> Void)?
    var onUp: (([String: Any]) -> Void)?
    /// The worker has no such room: an older one on someone's own account.
    var onMissing: (() -> Void)?
    private let name: String
    private let request: () -> URLRequest?
    private(set) var running = false
    private(set) var upSince: Date?
    private(set) var tries = 0
    private var socket: CanvasShareSocket?
    private var retry: Timer?
    private var pinger: Timer?
    private var waking: NSObjectProtocol?

    init(_ name: String, request: @escaping () -> URLRequest?) {
        self.name = name
        self.request = request
    }

    func start() {
        guard !running else { return }
        running = true
        tries = 0
        waking = NSWorkspace.shared.notificationCenter.addObserver(forName: NSWorkspace.didWakeNotification, object: nil, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated { self?.woke() }
        }
        connect()
    }

    func stop() {
        guard running else { return }
        running = false
        if let waking { NSWorkspace.shared.notificationCenter.removeObserver(waking) }
        waking = nil
        drop()
    }

    private func drop() {
        retry?.invalidate()
        retry = nil
        pinger?.invalidate()
        pinger = nil
        let s = socket
        socket = nil
        upSince = nil
        s?.close()
    }

    private func woke() {
        // The network needs a moment after sleep.
        if socket == nil { tries = 0; again(in: .random(in: 3...8)) } else { socket?.ping() }
    }

    private func connect() {
        drop()
        guard running else { return }
        guard WorkerBudget.spend() else { return again(in: WorkerBudget.untilTomorrow()) }
        guard let req = request() else { return again(in: Self.longestWait) }
        let s = makeSocket(req)
        socket = s
        s.onText = { [weak self, weak s] text in
            guard let self, let s, self.socket === s,
                  let m = try? JSONSerialization.jsonObject(with: Data(text.utf8)) as? [String: Any] else { return }
            if self.upSince == nil {
                self.upSince = Date()
                self.keepAlive()
                Log.info("workers", "\(self.name): line open")
                self.onUp?(m)
            } else {
                self.onMessage?(m)
            }
        }
        s.onClosed = { [weak self, weak s] why in
            guard let self, let s, self.socket === s else { return }
            self.lost(why, status: s.status)
        }
        s.open()
    }

    private func keepAlive() {
        let t = Timer(timeInterval: Self.pingEvery, repeats: true) { [weak self] _ in MainActor.assumeIsolated { self?.socket?.ping() } }
        t.tolerance = 10
        RunLoop.main.add(t, forMode: .common)
        pinger = t
    }

    private func lost(_ why: String, status: Int?) {
        let held = upSince.map { Date().timeIntervalSince($0) } ?? 0
        if upSince != nil { Log.info("workers", "\(name): line lost after \(Int(held)) s: \(why)") }
        else if tries == 0 { Log.warn("workers", "\(name): no line (\(status.map(String.init) ?? why))") }
        drop()
        guard running else { return }
        if held >= Self.heldFor { tries = 0 }
        if status == 404 {
            onMissing?()
            return again(in: 3600)
        }
        let wait = Self.wait(tries: tries, status: status)
        tries += 1
        again(in: wait)
    }

    /// 1-2 s, then twice as long each time up to five minutes. A refusal
    /// (the limit is spent, the key is wrong) waits the longest at once.
    static func wait(tries: Int, status: Int?, spread: Double = .random(in: 0.5...1)) -> TimeInterval {
        if let status, status >= 400 { return longestWait * (1 + spread) }
        return min(longestWait, 2 * pow(2, Double(min(tries, 20)))) * spread
    }

    private func again(in wait: TimeInterval) {
        retry?.invalidate()
        let t = Timer(timeInterval: wait, repeats: false) { [weak self] _ in MainActor.assumeIsolated { self?.connect() } }
        RunLoop.main.add(t, forMode: .common)
        retry = t
    }
}
