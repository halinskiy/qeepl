import AppKit

/// Dev-only pan benchmark (QEEPL_DEV_BENCH=1): replays a two-finger pan
/// through the same path as the trackpad, at trackpad cadence and NOT in step
/// with the display, and reports main-thread frame gaps seen by a display link.
@MainActor
final class DevBench {
    static var enabled: Bool { ProcessInfo.processInfo.environment["QEEPL_DEV_BENCH"] == "1" }

    private weak var controller: CanvasViewController?
    private var source: DispatchSourceTimer?
    private var link: CADisplayLink?
    private var stamps: [CFTimeInterval] = []
    private var started: CFTimeInterval = 0
    private var duration: Double = 0
    private var speed: CGFloat = 0
    private var done: (([String: Any]) -> Void)?

    init(controller: CanvasViewController) { self.controller = controller }

    func runPan(seconds: Double, speed: CGFloat, hz: Double, completion: @escaping ([String: Any]) -> Void) {
        guard let c = controller, source == nil else { completion(["ok": false, "error": "busy"]); return }
        duration = seconds; self.speed = speed; done = completion
        stamps.removeAll(keepingCapacity: true)
        origins.removeAll(keepingCapacity: true)
        started = CACurrentMediaTime()
        let l = c.view.displayLink(target: self, selector: #selector(frame(_:)))
        l.add(to: .main, forMode: .common)
        link = l
        let t = DispatchSource.makeTimerSource(queue: .main)
        t.schedule(deadline: .now(), repeating: 1 / hz, leeway: .microseconds(500))
        t.setEventHandler { [weak self] in MainActor.assumeIsolated { self?.tick() } }
        t.resume()
        source = t
    }

    private func tick() {
        guard let c = controller else { return }
        let t = CACurrentMediaTime() - started
        if t >= duration { finish(); return }
        // Circle-ish path so the camera keeps moving in changing directions.
        let a = t * 1.3
        c.benchPan(dx: speed * CGFloat(cos(a)), dy: speed * CGFloat(sin(a * 0.7)))
    }

    private var origins: [CGPoint] = []

    @objc private func frame(_ l: CADisplayLink) {
        stamps.append(l.timestamp)
        if let c = controller {
            let o = c.scrollView.contentView.bounds.origin
            let z = c.scrollView.magnification
            origins.append(CGPoint(x: o.x * z, y: o.y * z))
        }
    }

    /// Frames whose on-screen step differs from the local median step by
    /// more than half: the camera visibly hesitates or lurches.
    private func judder() -> Int {
        var d: [CGFloat] = []
        for i in 1..<max(origins.count, 1) {
            d.append(hypot(origins[i].x - origins[i - 1].x, origins[i].y - origins[i - 1].y))
        }
        guard d.count > 8 else { return 0 }
        var n = 0
        for i in 3..<(d.count - 3) {
            let m = d[(i - 3)...(i + 3)].sorted()[3]
            if m > 1, abs(d[i] - m) > m * 0.5 { n += 1 }
        }
        return n
    }

    private func finish() {
        source?.cancel(); source = nil
        link?.invalidate(); link = nil
        var gaps: [Double] = []
        for i in 1..<max(stamps.count, 1) { gaps.append((stamps[i] - stamps[i - 1]) * 1000) }
        let sorted = gaps.sorted()
        let median = sorted.isEmpty ? 0 : sorted[sorted.count / 2]
        let long = gaps.filter { $0 > median * 1.5 }
        let report: [String: Any] = [
            "ok": true, "frames": stamps.count, "t0": started,
            "median_ms": (median * 100).rounded() / 100,
            "max_ms": ((sorted.last ?? 0) * 100).rounded() / 100,
            "long_frames": long.count,
            "judder_frames": judder(),
            "lost_ms": (long.reduce(0) { $0 + ($1 - median) } * 10).rounded() / 10,
            "long_at": gaps.indices.filter { gaps[$0] > median * 1.5 }.map {
                "\(((stamps[$0 + 1] - started) * 100).rounded() / 100)s:\(Int(gaps[$0]))ms"
            },
        ]
        done?(report); done = nil
    }
}
