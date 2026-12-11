import AppKit

/// Windows that rest become pictures of themselves while the canvas rests
/// (0.4.299, see `PanStillView`). Twice a second, never while the camera
/// moves: up to two windows near the screen that changed nothing for two
/// seconds, are not under the pointer, not the active window and not being
/// typed in. A window wakes the moment its content changes
/// (`CanvasWindowView.contentChanged`), the pointer comes over it, or it is
/// clicked; out of reach (parked) its picture goes.
extension CanvasViewController {
    /// Off: a short note's picture came out shifted against the live note.
    /// On with QEEPL_RESTING_PICTURES=1, to work on it.
    static let restingPictures = ProcessInfo.processInfo.environment["QEEPL_RESTING_PICTURES"] == "1"
    static let restAfter: TimeInterval = 2
    /// Logs why windows stay live and what wakes them (QEEPL_TRACE_RESTING=1).
    static let traceResting = ProcessInfo.processInfo.environment["QEEPL_TRACE_RESTING"] == "1"

    func startRestingPictures() {
        guard Self.restingPictures else { return }
        let timer = Timer(timeInterval: 0.5, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated { self?.restingPicturesTick() }
        }
        RunLoop.main.add(timer, forMode: .common)
        restingTimer = timer
    }

    /// The pixels a point a picture is drawn at for the current zoom.
    var restingScale: CGFloat {
        max(0.5, (view.window?.backingScaleFactor ?? 2) * min(1, scrollView.magnification))
    }

    func restingPicturesTick() {
        guard let window = view.window, window.isVisible, window.occlusionState.contains(.visible),
              Date().timeIntervalSince(cameraMovedAt) > 0.4, !isPersonDragging else { return }
        let seen = scrollView.contentView.bounds
        let reach = seen.insetBy(dx: -seen.width * 0.5, dy: -seen.height * 0.5)
        let scale = restingScale
        let typing = (window.firstResponder as? NSView)?.enclosingCanvasWindow
        let pointer = canvasWindow(atWindowPoint: window.mouseLocationOutsideOfEventStream)
        let now = Date()
        var drawn = 0
        for w in canvasWindows where drawn < 2 {
            if let still = w.panStill {
                // Stretched by a resize, or drawn for a zoom far from this one.
                if still.frame.size != w.bounds.size {
                    w.contentChanged()
                } else if abs(still.scale - scale) / scale > 0.3, w.frame.intersects(reach) {
                    w.redrawPanStill(scale: scale)
                    drawn += 1
                }
                continue
            }
            guard !w.isParked, !w.isClosing, !w.isBeingDragged, w.frame.intersects(reach),
                  w !== typing, w !== pointer, w !== activeWindow,
                  now.timeIntervalSince(w.contentChangedAt) >= Self.restAfter,
                  (w.contentPane as? NotePane)?.isAnimating != true else {
                if CanvasViewController.traceResting {
                    Log.info("resting", "\(w.id.prefix(8)) stays live: parked \(w.isParked) typing \(w === typing) pointer \(w === pointer) active \(w === activeWindow) rest \(Int(now.timeIntervalSince(w.contentChangedAt)))s")
                }
                continue
            }
            if w.showPanStill(scale: scale) { drawn += 1 }
        }
        if drawn > 0 || CanvasViewController.traceResting {
            let pictures = canvasWindows.filter { $0.panStill != nil }.count
            Log.info("resting", "\(drawn) drawn, \(pictures) of \(canvasWindows.count) windows are pictures")
        }
    }

    /// The pointer came over a window, or a click is about to land in it:
    /// it must be live to take it.
    func wakeRestingWindow(atWindowPoint point: NSPoint) {
        guard let w = canvasWindow(atWindowPoint: point), w.panStill != nil else { return }
        w.contentChanged()
    }

    func canvasWindow(atWindowPoint point: NSPoint) -> CanvasWindowView? {
        let world = worldView.convert(point, from: nil)
        return canvasWindows.reversed().first { !$0.isClosing && $0.frame.contains(world) }
    }
}
