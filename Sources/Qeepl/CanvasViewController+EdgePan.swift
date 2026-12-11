import AppKit

/// A window carried to the edge of the screen takes the canvas along
/// ("with this many windows I cannot reach a free cell; I zoom
/// in and out to hit a title bar"). Within `edgePanZone` of an edge the camera
/// moves that way, faster the closer the pointer is (and beyond the edge,
/// full speed); the window stays under the pointer, so the drop lands where
/// it is let go. It stops on the drop or when the pointer leaves the edge.
extension CanvasViewController {
    static let edgePanZone: CGFloat = 40        // screen points from the edge of the canvas
    static let edgePanSpeed: CGFloat = 1500     // screen points a second at the edge

    func edgePan(windowPoint p: NSPoint, carrying w: CanvasWindowView) {
        let area = scrollView.convert(scrollView.bounds, to: nil)
        func speed(_ distance: CGFloat) -> CGFloat {
            distance >= Self.edgePanZone ? 0 : Self.edgePanSpeed * min(1, (Self.edgePanZone - distance) / Self.edgePanZone)
        }
        // Right and up on the screen are positive.
        let v = CGVector(dx: speed(area.maxX - p.x) - speed(p.x - area.minX),
                         dy: speed(area.maxY - p.y) - speed(p.y - area.minY))
        edgePanVelocity = v
        edgePanWindow = w
        guard v != .zero else { stopEdgePan(); return }
        guard edgePanTimer == nil else { return }
        let t = Timer(timeInterval: 1.0 / 60, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated { self?.tickEdgePan(dt: 1.0 / 60) }
        }
        RunLoop.main.add(t, forMode: .common)
        edgePanTimer = t
    }

    /// One step of the pan: the camera moves, the window in the hand follows the pointer.
    func tickEdgePan(dt: CGFloat) {
        guard let w = edgePanWindow, w.isBeingDragged, edgePanVelocity != .zero else { stopEdgePan(); return }
        let zoom = max(scrollView.magnification, 0.01)
        var origin = cameraOrigin()
        origin.x += edgePanVelocity.dx * dt / zoom
        origin.y -= edgePanVelocity.dy * dt / zoom     // the world is flipped: up on screen is a smaller y
        applyOrigin(origin)
        w.followPointerAfterPan()
    }

    func stopEdgePan() {
        edgePanTimer?.invalidate()
        edgePanTimer = nil
        edgePanVelocity = .zero
        edgePanWindow = nil
    }
}
