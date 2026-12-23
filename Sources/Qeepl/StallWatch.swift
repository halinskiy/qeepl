import Foundation

/// Where the main thread went when a pinch came late (0.4.502). 23.12 on
/// the Pro 7 of 11 pinches still waited about 110 ms, just after their
/// start, with `RestWork` in place: a guess from the code was not enough.
/// A run loop pass longer than `limit` within a second and a half of a
/// gesture writes one `[zoom] busy` line: the marked pieces that ran in it
/// and how long, the rest is layout, drawing and the commit of the frame.
@MainActor
enum StallWatch {
    nonisolated static let limit: TimeInterval = 0.05
    /// Set by the canvas on each pinch or scroll event.
    static var gestureAt: TimeInterval = 0

    private static var passStart: TimeInterval = 0
    private static var pieces: [String: (time: TimeInterval, count: Int)] = [:]
    /// Pieces run inside others (a pinch moves the camera, the camera starts
    /// the pictures): only the outer ones are taken from the pass.
    private static var depth = 0
    private static var outer: TimeInterval = 0
    private static var lastLog: TimeInterval = 0
    private static var observer: CFRunLoopObserver?

    static func install() {
        guard observer == nil else { return }
        let activities = CFRunLoopActivity.afterWaiting.rawValue | CFRunLoopActivity.beforeWaiting.rawValue
        let o = CFRunLoopObserverCreateWithHandler(nil, activities, true, 0) { _, activity in
            MainActor.assumeIsolated {
                if activity == .afterWaiting { StallWatch.began() } else { StallWatch.ended() }
            }
        }
        CFRunLoopAddObserver(CFRunLoopGetMain(), o, .commonModes)
        observer = o
    }

    /// A marked piece of main thread work: `let m = StallWatch.begin("x"); defer { StallWatch.end(m) }`.
    static func begin(_ name: String) -> (String, TimeInterval, Int) {
        depth += 1
        return (name, ProcessInfo.processInfo.systemUptime, depth - 1)
    }

    static func end(_ mark: (String, TimeInterval, Int)) {
        depth = mark.2
        guard observer != nil else { return }
        let took = ProcessInfo.processInfo.systemUptime - mark.1
        let old = pieces[mark.0] ?? (0, 0)
        pieces[mark.0] = (old.time + took, old.count + 1)
        if mark.2 == 0 { outer += took }
    }

    private static func began() {
        passStart = ProcessInfo.processInfo.systemUptime
        pieces.removeAll(keepingCapacity: true)
        outer = 0
    }

    private static func ended() {
        let now = ProcessInfo.processInfo.systemUptime
        defer { pieces.removeAll(keepingCapacity: true); outer = 0 }
        guard passStart > 0 else { return }
        let took = now - passStart
        guard let line = line(took: took, pieces: pieces, outer: outer, sinceGesture: now - gestureAt, sinceLog: now - lastLog) else { return }
        lastLog = now
        Log.info("zoom", line)
    }

    /// The line for a pass (pure, tested): nil when it was short, far from a
    /// gesture, or another line went less than half a second ago.
    nonisolated static func line(took: TimeInterval, pieces: [String: (time: TimeInterval, count: Int)], outer: TimeInterval,
                     sinceGesture: TimeInterval, sinceLog: TimeInterval) -> String? {
        guard took >= limit, sinceGesture < 1.5, sinceLog >= 0.5 else { return nil }
        let parts = pieces.sorted { $0.value.time > $1.value.time }.map { name, p in
            "\(name) \(Int(p.time * 1000)) ms" + (p.count > 1 ? " ×\(p.count)" : "")
        }
        let rest = max(0, took - outer)
        return "busy \(Int(took * 1000)) ms: " + (parts + ["rest \(Int(rest * 1000)) ms"]).joined(separator: ", ")
    }
}
