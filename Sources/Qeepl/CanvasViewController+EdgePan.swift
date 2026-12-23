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

    /// A line's end in the hand at the edge: the canvas goes the same way,
    /// and `follow` redraws the line to the pointer after each step.
    func edgePan(windowPoint p: NSPoint, follow: @escaping () -> Void) {
        edgePanFollow = follow
        startEdgePan(windowPoint: p)
    }

    func edgePan(windowPoint p: NSPoint, carrying w: CanvasWindowView) {
        edgePanWindow = w
        startEdgePan(windowPoint: p)
    }

    private func startEdgePan(windowPoint p: NSPoint) {
        let area = scrollView.convert(scrollView.bounds, to: nil)
        func speed(_ distance: CGFloat) -> CGFloat {
            distance >= Self.edgePanZone ? 0 : Self.edgePanSpeed * min(1, (Self.edgePanZone - distance) / Self.edgePanZone)
        }
        // Right and up on the screen are positive.
        let v = CGVector(dx: speed(area.maxX - p.x) - speed(p.x - area.minX),
                         dy: speed(area.maxY - p.y) - speed(p.y - area.minY))
        edgePanVelocity = v
        guard v != .zero else { stopEdgePan(); return }
        guard edgePanTimer == nil else { return }
        if edgePanStart == nil { edgePanStart = cameraOrigin() }
        let t = Timer(timeInterval: 1.0 / 60, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated { self?.tickEdgePan(dt: 1.0 / 60) }
        }
        RunLoop.main.add(t, forMode: .common)
        edgePanTimer = t
    }

    /// One step of the pan: the camera moves, the window in the hand follows the pointer.
    func tickEdgePan(dt: CGFloat) {
        if let follow = edgePanFollow {
            guard edgePanVelocity != .zero, Self.buttonIsDown() else { stopEdgePan(); return }
            let zoom = max(scrollView.magnification, 0.01)
            var origin = cameraOrigin()
            origin.x += edgePanVelocity.dx * dt / zoom
            origin.y -= edgePanVelocity.dy * dt / zoom
            applyOrigin(origin)
            follow()
            return
        }
        guard let w = edgePanWindow, w.isBeingDragged, edgePanVelocity != .zero else { stopEdgePan(); return }
        // The canvas goes only while the button is down: on a Mac out of
        // breath the mouse-up came late or never, and a docked group ran on
        // and on away from the rest (14.12).
        guard Self.buttonIsDown() else { stopEdgePan(); checkDrag(); return }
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
        edgePanFollow = nil
    }

    // MARK: - A drag without its mouse-up

    /// The button as it is now, not as the events told: tests have none.
    static var buttonIsDown: () -> Bool = { PtyKeeper.underTests || NSEvent.pressedMouseButtons & 1 != 0 }
    /// The mouse-up may still be on its way; after so long it is lost.
    static let lostDropAfter: TimeInterval = 0.5

    /// From the press that moves or resizes a window until its drop.
    func watchDrag(_ w: CanvasWindowView) {
        watchedDrag = w
        buttonUpSince = nil
        edgePanStart = nil
        dragWatch?.invalidate()
        let t = Timer(timeInterval: 0.2, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated { self?.checkDrag() }
        }
        RunLoop.main.add(t, forMode: .common)
        dragWatch = t
    }

    func endDragWatch() {
        dragWatch?.invalidate()
        dragWatch = nil
        watchedDrag = nil
        buttonUpSince = nil
        edgePanStart = nil
    }

    /// The button is up and the drop never came: the windows go back where
    /// they were taken, and nothing stays stuck to the pointer.
    func checkDrag(now: Date = Date()) {
        guard let w = watchedDrag, w.isBeingDragged else { endDragWatch(); return }
        guard !Self.buttonIsDown() else { buttonUpSince = nil; return }
        guard let since = buttonUpSince else {
            buttonUpSince = now
            stopEdgePan()
            return
        }
        guard now.timeIntervalSince(since) >= Self.lostDropAfter else { return }
        Log.warn("canvas", "a window's drag lost its mouse-up: put back")
        w.putBackDrag()
    }

    /// Every window the drag took, and the camera its edge pan moved, as before it.
    func putBackWindows(of w: CanvasWindowView) {
        let camera = edgePanStart
        stopEdgePan()
        let carried = Set([w.id] + dragGroup.map(\.window.id) + dragSelection.map(\.id))
        dragGroup = []
        dragSelection = []
        if let before = layoutStepStart { applyFrames(before.filter { carried.contains($0.key) }) }
        if let camera { applyOrigin(camera) }
    }

    /// Esc with a window in the hand puts it back.
    func escapeDrag(_ event: NSEvent) -> Bool {
        guard event.type == .keyDown, event.keyCode == 53, let w = watchedDrag, w.isBeingDragged else { return false }
        w.putBackDrag()
        return true
    }
}
