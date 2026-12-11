import AppKit

/// Critically damped spring that drives the scroll view's camera
/// (world center + log-zoom) on a display link for buttery fly-to moves.
final class CameraAnimator {
    weak var controller: CanvasViewController?

    private var link: CADisplayLink?
    private(set) var isRunning = false

    // State in world coordinates; zoom animated in log space so that
    // zooming in and out feels symmetric.
    private var cx = 0.0, cy = 0.0, lz = 0.0
    private var vx = 0.0, vy = 0.0, vz = 0.0
    private var tx = 0.0, ty = 0.0, tlz = 0.0

    /// Angular frequency of the spring; higher is snappier.
    private let omega = 9.5

    func fly(toCenter center: CGPoint, zoom: CGFloat) {
        guard let controller else { return }
        controller.panSmoother.cancel()
        let cam = controller.camera()
        if !isRunning {
            cx = cam.center.x; cy = cam.center.y; lz = log(Double(cam.zoom))
            vx = 0; vy = 0; vz = 0
        }
        tx = center.x; ty = center.y
        tlz = log(Double(max(0.02, zoom)))

        if link == nil {
            link = controller.view.displayLink(target: self, selector: #selector(tick(_:)))
            // Ask for the panel's full rate explicitly: by default the system
            // may settle an adaptive display below 120 even mid-flight.
            link?.preferredFrameRateRange = CAFrameRateRange(minimum: 80, maximum: 120,
                                                             preferred: 120)
            link?.add(to: .main, forMode: .common)
        }
        if !isRunning { lastTarget = 0 }
        link?.isPaused = false
        isRunning = true
    }

    func cancel() {
        guard isRunning else { return }
        isRunning = false
        link?.isPaused = true
        vx = 0; vy = 0; vz = 0
    }

    func invalidate() {
        link?.invalidate()
        link = nil
        isRunning = false
    }

    private var lastTarget: CFTimeInterval = 0

    @objc private func tick(_ link: CADisplayLink) {
        guard isRunning, let controller else { link.isPaused = true; return }
        // Real elapsed time between rendered frames: a dropped frame must
        // advance the spring by two frames, not slow the whole flight down
        // exactly when the main thread is busiest.
        let now = link.targetTimestamp
        let dt = lastTarget == 0
            ? max(0.001, min(0.05, link.targetTimestamp - link.timestamp))
            : max(0.001, min(0.05, now - lastTarget))
        lastTarget = now

        // Exact critically damped step: x(t) = T + (d + c·t)·e^(−ωt) with
        // c = v + ω·d. Stable at any dt, never overshoots: the explicit
        // Euler it replaces oscillated on clamped 1/20 s steps.
        func spring(_ x: inout Double, _ v: inout Double, _ target: Double) {
            let d = x - target
            let c = v + omega * d
            let e = exp(-omega * dt)
            x = target + (d + c * dt) * e
            v = (c - omega * (d + c * dt)) * e
        }
        spring(&cx, &vx, tx)
        spring(&cy, &vy, ty)
        spring(&lz, &vz, tlz)

        let zoom = CGFloat(exp(lz))
        controller.setCamera(center: CGPoint(x: cx, y: cy), zoom: zoom, fromAnimator: true)

        // Converge when the remaining error is visually imperceptible.
        let screenErr = (abs(cx - tx) + abs(cy - ty)) * Double(zoom)
        let zoomErr = abs(lz - tlz)
        let still = abs(vx) + abs(vy) < 2 && abs(vz) < 0.02
        if screenErr < 0.3, zoomErr < 0.0015, still {
            controller.setCamera(center: CGPoint(x: tx, y: ty), zoom: CGFloat(exp(tlz)), fromAnimator: true)
            cancel()
        }
    }
}
