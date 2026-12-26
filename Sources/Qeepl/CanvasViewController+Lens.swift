import AppKit

/// The camera's lens (01.12). Zoomed through NSScrollView's magnification,
/// macOS draws the text of every window in sight again at every step of a
/// pinch: on the Pro two thirds of the main thread while zooming. While the
/// person zooms in now, only a transform on the clip's layer changes, on the
/// GPU: the windows are the pictures AppKit already drew, scaled. AppKit gets
/// the real camera when the pinch rests (`lensRest`), past 2.4× (the text
/// would blur), on a press and on a new scroll gesture, and draws once.
///
/// Only zooming in, and only while all the lens shows lies inside what
/// AppKit drew. macOS 26 keeps each window's text as a recording and
/// rasterizes only the part in sight: whatever comes in from past AppKit's
/// edge was never rasterized and shows black until AppKit draws it. Neither a
/// forced display nor `prepareContent(in:)` nor a clip larger than the window
/// made it draw (tried 01.12), and 0.4.310, which zoomed out and panned
/// through the lens, showed windows black for a moment (Kostya: "не годится",
/// as with the throttle of 0.4.295). Zooming out and panning stay AppKit's.
///
/// AppKit keeps magnification in the clip layer's own `transform` and leaves
/// its `sublayerTransform` alone; the lens lives there, inside the clip's
/// bounds, in world units from the clip's top left corner. A world point P
/// (from the clip's origin O, AppKit zoom m) shows where the camera
/// (origin O', zoom m') would put it under P' = k·P + k·(O − O'), k = m'/m.
extension CanvasViewController {
    static var lensEnabled: Bool = ProcessInfo.processInfo.environment["QEEPL_LENS"] != "0" && !PtyKeeper.underTests
    /// How long the camera rests before AppKit takes it (`QEEPL_LENS_REST` for checking pictures by hand).
    static let lensRest: TimeInterval = ProcessInfo.processInfo.environment["QEEPL_LENS_REST"].flatMap(Double.init) ?? 0.15
    /// Past this much closer than AppKit drew, the pictures blur: AppKit draws.
    static let lensMaxScale: CGFloat = 2.4
    /// Past this much farther, AppKit takes the camera (the reach of the pictures).
    static let lensMinScale: CGFloat = 0.6

    /// A pan: through the lens while it shows nothing undrawn, else AppKit's.
    func panThroughLens(to origin: NSPoint) -> Bool {
        guard lensAllowed, Self.motionPicturesEnabled, cameraStepOnPictures() else { return false }
        motionStarted()
        guard lensShowsOnlyDrawn(origin: origin, zoom: seenZoom) else { return false }
        showThroughLens(origin: origin, zoom: seenZoom)
        return true
    }

    /// The camera may lead AppKit's now: not while a window is carried (the
    /// carried window follows the pointer through AppKit's geometry).
    var lensAllowed: Bool { Self.lensEnabled && view.window != nil && scrollView.contentView.layer != nil && !isPersonDragging }

    /// The zoom the person sees.
    var seenZoom: CGFloat { lens?.zoom ?? scrollView.magnification }

    /// The part of the world the person sees: the lens's while it shows,
    /// else AppKit's (the minimap's frame follows a zoom in through the lens).
    var seenVisibleRect: NSRect {
        guard let lens else { return scrollView.documentVisibleRect }
        let clip = scrollView.contentView
        return NSRect(x: lens.origin.x, y: lens.origin.y, width: clip.frame.width / lens.zoom, height: clip.frame.height / lens.zoom)
    }

    /// The world point under a window point, as the person sees it.
    func seenWorldPoint(fromWindow p: NSPoint) -> NSPoint {
        let w = worldView.convert(p, from: nil)
        guard let lens else { return w }
        let o = scrollView.contentView.bounds.origin, m = scrollView.magnification
        return NSPoint(x: lens.origin.x + (w.x - o.x) * m / lens.zoom, y: lens.origin.y + (w.y - o.y) * m / lens.zoom)
    }

    /// The window point a world point is seen at (the inverse of `seenWorldPoint`).
    func seenWindowPoint(fromWorld p: NSPoint) -> NSPoint {
        guard let lens else { return worldView.convert(p, to: nil) }
        let o = scrollView.contentView.bounds.origin, m = scrollView.magnification
        let w = NSPoint(x: o.x + (p.x - lens.origin.x) * lens.zoom / m, y: o.y + (p.y - lens.origin.y) * lens.zoom / m)
        return worldView.convert(w, to: nil)
    }

    /// Zooms to `zoom` keeping the world point under a window point where it
    /// is: through the lens while that shows only what AppKit drew, else AppKit.
    func zoomCamera(to zoom: CGFloat, atWindowPoint p: NSPoint) {
        let z = max(scrollView.minMagnification, min(scrollView.maxMagnification, zoom))
        if lensAllowed, !Self.motionPicturesEnabled || cameraStepOnPictures(.zoom) {
            motionStarted(zoom: z)
            let anchor = seenWorldPoint(fromWindow: p)
            let origin = cameraOrigin()
            let s = seenZoom
            // The anchor's place on the screen stays: (anchor − origin)·s = (anchor − next)·z.
            let next = NSPoint(x: anchor.x - (anchor.x - origin.x) * s / z, y: anchor.y - (anchor.y - origin.y) * s / z)
            guard let refusal = lensRefusal(origin: next, zoom: z) else { return showThroughLens(origin: next, zoom: z) }
            logLensRefusal(refusal, zoom: z)
        }
        commitLens()
        scrollView.setMagnification(z, centeredAt: worldView.convert(p, from: nil))
    }

    /// The camera at `origin` and `zoom` would show nothing undrawn: inside
    /// what AppKit drew, or past it only windows shown as their pictures (a
    /// picture and a Metal terminal exist whole); and not so much closer, or
    /// farther, that the pictures blur or the next screen is far from ready.
    func lensShowsOnlyDrawn(origin: NSPoint, zoom: CGFloat) -> Bool {
        lensRefusal(origin: origin, zoom: zoom) == nil
    }

    /// Why the lens cannot show the camera at `origin` and `zoom`, nil when it
    /// can: `kind` for the log's throttle, `detail` for the person reading it.
    func lensRefusal(origin: NSPoint, zoom: CGFloat) -> (kind: String, detail: String)? {
        let clip = scrollView.contentView
        let m = scrollView.magnification
        guard zoom >= m * Self.lensMinScale, zoom <= m * Self.lensMaxScale else {
            return ("scale", String(format: "%.2f of AppKit's zoom", zoom / m))
        }
        let seen = NSRect(x: origin.x, y: origin.y, width: clip.frame.width / zoom, height: clip.frame.height / zoom)
        // Half a screen pixel of slack: rounding, not new ground.
        let slack = 0.5 / (m * (view.window?.backingScaleFactor ?? 2))
        let drawn = clip.bounds.insetBy(dx: -slack, dy: -slack)
        if drawn.contains(seen) { return zoom >= m ? nil : ("drawn", "zoom out inside what AppKit drew") }
        guard Self.motionPicturesEnabled else { return ("pictures", "motion pictures are off") }
        guard motionReach.contains(seen) else { return ("reach", "past the pictures' reach") }
        let bare = canvasWindows.filter { w in
            !w.isClosing && !w.isHidden && w.frame.intersects(seen) && !drawn.contains(w.frame) && w.motionStill == nil
        }
        guard !bare.isEmpty else { return nil }
        let scale = motionScale(at: min(zoom, m)), far = zoom <= Self.farZoom
        let named = bare.prefix(4).map { "\($0.title.prefix(24)) (\($0.whyNoMotionPicture(scale: scale, far: far)))" }
        return ("windows", "\(bare.count) at the edge without a picture: " + named.joined(separator: ", "))
    }

    /// The lens gave the camera back to AppKit: one line per kind of reason
    /// every 2 s, so a slow zoom out names the window that holds it.
    func logLensRefusal(_ refusal: (kind: String, detail: String), zoom: CGFloat) {
        let now = ProcessInfo.processInfo.systemUptime
        let key = "lens-" + refusal.kind
        guard now - (zoomDiagnosticTimes[key] ?? -.infinity) >= 2 else { return }
        zoomDiagnosticTimes[key] = now
        Log.info("zoom", "lens refused \(zoom < scrollView.magnification ? "out" : "in"): \(refusal.detail)")
    }

    /// The person sees the camera at `origin` (top left, world) and `zoom`.
    func showThroughLens(origin: NSPoint, zoom: CGFloat) {
        let clip = scrollView.contentView
        guard let layer = clip.layer else { return }
        lens = (origin, zoom)
        let o = clip.bounds.origin, m = scrollView.magnification
        let k = zoom / m
        var t = CATransform3DMakeTranslation(k * (o.x - origin.x), k * (o.y - origin.y), 0)
        t = CATransform3DScale(t, k, k, 1)
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        Self.setLensTransform(t, on: layer)
        CATransaction.commit()
        cameraMovedAt = Date()
        SimpleClock.cameraMovedAt = cameraMovedAt
        cameraMovesNow()
        grid.update(origin: origin, zoom: zoom)
        // The map follows the lens too: it showed a zoom in only once the
        // pinch rested and AppKit took the camera (11.12).
        if Date() > minimapQuietUntil { minimap.bump() }
        lensWork?.cancel()
        let work = DispatchWorkItem { [weak self] in self?.commitLens() }
        lensWork = work
        DispatchQueue.main.asyncAfter(deadline: .now() + Self.lensRest, execute: work)
    }

    /// AppKit takes the camera the lens shows: the transform goes, the clip
    /// moves and zooms there, the windows in sight draw once.
    func commitLens() {
        let stallMark = StallWatch.begin("commit-lens"); defer { StallWatch.end(stallMark) }
        lensWork?.cancel()
        lensWork = nil
        guard let target = lens else { return }
        lens = nil
        let clip = scrollView.contentView
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        if let layer = clip.layer { Self.setLensTransform(CATransform3DIdentity, on: layer) }
        if abs(scrollView.magnification - target.zoom) > 0.00001 { scrollView.magnification = target.zoom }
        exactOrigin = target.origin
        clip.setBoundsOrigin(pixelSnapped(target.origin))
        scrollView.reflectScrolledClipView(clip)
        CATransaction.commit()
    }

    /// CALayer's own setter. AppKit's layers override it to work out every
    /// window's drawing scale anew (`_NSInvalidateSuggestedContentsScaleBelow`),
    /// and each window drew its text again at the lens's scale on every frame
    /// of a pinch: the very cost the lens is for. Set past the override, the
    /// windows keep the pictures they have and the GPU scales them; AppKit's
    /// own zoom at the commit has them drawn at the new scale once.
    private static let caSetSublayerTransform: @convention(c) (AnyObject, Selector, CATransform3D) -> Void = {
        let sel = #selector(setter: CALayer.sublayerTransform)
        let method = class_getInstanceMethod(CALayer.self, sel)!
        return unsafeBitCast(method_getImplementation(method), to: (@convention(c) (AnyObject, Selector, CATransform3D) -> Void).self)
    }()

    static func setLensTransform(_ t: CATransform3D, on layer: CALayer) {
        caSetSublayerTransform(layer, #selector(setter: CALayer.sublayerTransform), t)
    }

    /// A press, a new scroll gesture: what is under the pointer must be where
    /// AppKit thinks it is.
    static func commitLensBefore(_ event: NSEvent) {
        if [.leftMouseDown, .rightMouseDown, .otherMouseDown].contains(event.type) {
            lensOwner?.dropMotionPicture(atWindowPoint: event.locationInWindow)
        }
        guard let owner = lensOwner, owner.lens != nil else { return }
        switch event.type {
        case .leftMouseDown, .rightMouseDown, .otherMouseDown:
            owner.commitLens()
        case .scrollWheel where event.phase.contains(.began) || event.phase.contains(.mayBegin)
            || (event.phase.isEmpty && event.momentumPhase.isEmpty):
            owner.commitLens()
        default:
            break
        }
    }
}
