import AppKit

/// Trackpad scroll events arrive at the digitizer's own cadence (roughly
/// 90-100 Hz), not in step with a 120 Hz display. Applied one by one, some
/// frames get two steps and some none, which reads as judder even when no
/// frame is dropped. The smoother keeps the cumulative input path with its
/// event timestamps and, once per display frame, moves the camera to where
/// that path was about one and a half input intervals ago (linear interpolation between the
/// bracketing events). Cost: that much extra latency (~15 ms).
final class PanSmoother {
    private struct Sample { var t: CFTimeInterval; var x: CGFloat; var y: CGFloat }

    /// Screen-space (unzoomed) delta to apply to the camera.
    var apply: ((CGFloat, CGFloat) -> Void)?
    private weak var host: NSView?
    private var link: CADisplayLink?
    private var samples: [Sample] = []
    private var total = Sample(t: 0, x: 0, y: 0)
    private var applied = CGPoint.zero
    private var interval: CFTimeInterval = 1.0 / 90
    private var lastInput: CFTimeInterval = 0
    private var running = false

    init(host: NSView) { self.host = host }

    var isActive: Bool { running }

    func feed(dx: CGFloat, dy: CGFloat, at t: CFTimeInterval) {
        if !running { begin(at: t - interval) }
        let gap = t - lastInput
        if gap > 0.002, gap < 0.05 { interval += (gap - interval) * 0.2 }
        lastInput = t
        total = Sample(t: t, x: total.x + dx, y: total.y + dy)
        samples.append(total)
        if samples.count > 32 { samples.removeFirst(samples.count - 32) }
    }

    /// Drops whatever is still in flight (a fly-to took over the camera).
    func cancel() {
        running = false
        link?.invalidate()
        link = nil
        samples.removeAll()
    }

    private func begin(at t: CFTimeInterval) {
        total = Sample(t: t, x: 0, y: 0)
        applied = .zero
        samples = [total]
        running = true
        guard let host else { return }
        let l = host.displayLink(target: self, selector: #selector(frame(_:)))
        l.preferredFrameRateRange = CAFrameRateRange(minimum: 80, maximum: 120, preferred: 120)
        l.add(to: .main, forMode: .common)
        link = l
    }

    @objc private func frame(_ l: CADisplayLink) {
        let now = CACurrentMediaTime()
        // Input went quiet: land exactly on the last position and stop.
        if now - lastInput > max(0.05, interval * 3) {
            step(to: CGPoint(x: total.x, y: total.y))
            cancel()
            return
        }
        // Sample behind the newest event so the frame almost always lands
        // between two real events, on the vsync grid (uniform spacing).
        let delay = min(max(interval * 1.5, 1.0 / 240), 1.0 / 40)
        step(to: position(at: l.timestamp - delay))
    }

    func position(at t: CFTimeInterval) -> CGPoint {
        guard let last = samples.last else { return applied }
        if t >= last.t { return CGPoint(x: last.x, y: last.y) }
        var i = samples.count - 1
        while i > 0, samples[i - 1].t > t { i -= 1 }
        if i == 0 { return CGPoint(x: samples[0].x, y: samples[0].y) }
        let a = samples[i - 1], b = samples[i]
        let f = CGFloat((t - a.t) / max(b.t - a.t, 1e-6))
        return CGPoint(x: a.x + (b.x - a.x) * f, y: a.y + (b.y - a.y) * f)
    }

    private func step(to p: CGPoint) {
        let dx = p.x - applied.x, dy = p.y - applied.y
        guard dx != 0 || dy != 0 else { return }
        applied = p
        apply?(dx, dy)
    }
}
