import AppKit
import SwiftTerm

/// Windows as pictures while the camera moves (01.12, Kostya: "свой рендер
/// окон на видеокарте"). macOS 26 rasterizes a view's text again whenever the
/// scale or the part in sight changes, and draws nothing past the window's
/// edge: every frame of a pan or zoom redrew the title bars, the simple view
/// and the rest of every window in sight on the main thread, and a lens that
/// moved the picture on the GPU brought windows in black.
///
/// So each window is drawn once while the canvas rests, everything but its
/// live Metal terminal (see-through where the terminal shows), into a
/// picture in the screen's colours. While the camera moves, the picture sits
/// on top and the window's views drawn on the CPU are hidden: AppKit has
/// nothing to rasterize, and the picture and the Metal terminal exist whole,
/// so a window coming in from past the edge is never empty. Once the camera
/// rests, the live views come back two windows a frame, the nearest first.
/// A window whose title bar, simple view or note changed since its picture
/// stays live; the terminal's output does not count, the terminal is not in
/// the picture. A sleeping window's still stays live under the picture the
/// same way: it is an image on a layer, the GPU moves it as it is, and a
/// still retaken after the picture shows at once (01.12: drawn into the
/// picture, a still taken right after a restart, before the terminal had its
/// text back, stayed in it, and every sleeping window was empty while the
/// camera moved).
extension CanvasWindowView {
    /// The terminal drawn live on the GPU in this window now.
    var metalTerminal: TerminalView? {
        guard sleepView == nil, let t = liveTerminal, t.isUsingMetalRenderer, !t.isHiddenOrHasHiddenAncestor else { return nil }
        return t
    }

    /// What stays live under the picture: the Metal terminal, or the still of
    /// a sleeping one. Neither is drawn on the CPU, both exist whole.
    var liveUnderPicture: NSView? {
        if let still = sleepView, !still.isHiddenOrHasHiddenAncestor { return still }
        return metalTerminal
    }

    /// The picture is of the content as it is now, at about this scale.
    func motionPictureFresh(scale: CGFloat) -> Bool {
        guard let p = motionPicture,
              (contentPane as? NotePane)?.hasMotionAnimation != true else { return false }
        // Drawn sharper than needed is fine (zoomed out, the GPU scales it
        // down); much blurrier is not (01.12: a picture from zoom 1 was thrown
        // away at 0.3, every window stayed live and the lens gave up).
        return p.at > pictureStaleAt && p.size == bounds.size && p.scale >= scale * 0.7
    }

    /// The picture may stand in for the window now: fresh at this scale; or,
    /// zoomed out far (`far`), any picture of its size sharp enough, however
    /// old, a working note's too: the words are too small to tell, and the
    /// live window is back the moment the camera rests (24.12: zoomed out far,
    /// some working window was always at the edge without a picture and every
    /// frame of the pinch drew all the windows again).
    func motionPictureUsable(scale: CGFloat, far: Bool) -> Bool {
        if motionPictureFresh(scale: scale) { return true }
        guard far, let p = motionPicture else { return false }
        return p.size == bounds.size && p.scale >= scale * 0.7
    }

    /// The capture queue and capture itself must agree: an animated or
    /// keyboard-owning window cannot keep starving the next static window.
    /// Zoomed out far an animated note is drawn too (`far`), now and then.
    func canMakeMotionPicture(far: Bool = false) -> Bool {
        motionStill == nil && panStill == nil && !isClosing && !isParked
            && bounds.width > 0 && bounds.height > 0 && !holdsKeyboard
            && (far || (contentPane as? NotePane)?.hasMotionAnimation != true)
    }

    /// Draws the picture (the canvas rests): the frame's inside, put back
    /// into the frame while the camera moves, and what stands over the frame.
    /// The frame itself (background, border, corners) stays live: a layer the
    /// GPU draws as it is. Laid over the live frame from outside it, the
    /// picture faded a dimmed window twice where they overlap: its title bar
    /// went darker while the camera moved (01.12, 0.4.316, Kostya's screens:
    /// 50 against 54).
    @discardableResult
    func makeMotionPicture(scale: CGFloat, far: Bool = false) -> Bool {
        guard canMakeMotionPicture(far: far) else { return false }
        // Nothing is hidden for the drawing: a hidden view loses the keyboard
        // (01.12, 0.4.312: the terminal typed in lost it every second, keys
        // went nowhere with the system's beep). What stays live (a Metal
        // terminal, a sleeping one's still) gets its place cleared below.
        let box = chrome
        let terminal = liveUnderPicture
        // The frame stays live: its border over the picture, its fading over
        // all of it. Drawn into the picture too, the border's edge came out
        // twice as bright and a dimmed window's title twice as faint
        // (`cacheDisplay` fades a view with its own alpha).
        let border = box.layer?.borderWidth ?? 0, fade = box.alphaValue
        // A sleeping window's still is cleared out of the picture below (it
        // stays live under it): drawn first, it cost a pass over every pixel
        // of the window for nothing (23.12).
        let stillLayer = (terminal as? TerminalSleepView)?.layer
        let stillImage = stillLayer?.contents
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        box.layer?.borderWidth = 0
        box.alphaValue = 1
        stillLayer?.contents = nil
        defer {
            box.layer?.borderWidth = border
            box.alphaValue = fade
            stillLayer?.contents = stillImage
            CATransaction.commit()
        }
        guard let rep = Self.pictureRep(of: box, scale: scale, colorSpace: window?.colorSpace) else { return false }
        if let terminal, terminal.isDescendant(of: box), let host = terminal.superview, let ctx = NSGraphicsContext(bitmapImageRep: rep) {
            NSGraphicsContext.saveGraphicsState()
            NSGraphicsContext.current = ctx
            // The terminal's place goes see-through; what lies over it there
            // (the simple view, the ticks, the covers) is drawn on it again,
            // faded as its parents fade it (its own fading is in its drawing).
            var hole = box.convert(terminal.bounds, from: terminal).intersection(box.bounds)
            if box.isFlipped { hole.origin.y = box.bounds.height - hole.maxY }
            ctx.cgContext.clear(hole)
            let index = host.subviews.firstIndex(of: terminal) ?? 0
            for overlay in host.subviews[(index + 1)...] where !overlay.isHidden && overlay.frame.intersects(terminal.frame) {
                guard let part = Self.pictureRep(of: overlay, scale: scale, colorSpace: window?.colorSpace) else { continue }
                var r = box.convert(overlay.bounds, from: overlay)
                if box.isFlipped { r.origin.y = box.bounds.height - r.maxY }
                part.draw(in: r, from: .zero, operation: .sourceOver, fraction: host.alpha(within: box),
                          respectFlipped: true, hints: nil)
            }
            NSGraphicsContext.restoreGraphicsState()
        }
        guard let inner = rep.cgImage else { return false }
        motionPicture = (inner, outerPicture(scale: scale), scale, bounds.size, Date())
        return true
    }

    /// What stands over the frame, each as faded as it shows; nil when
    /// nothing does.
    private func outerPicture(scale: CGFloat) -> CGImage? {
        let over = subviews.filter { $0 !== chrome && $0 !== statusChip && !$0.isHidden && $0.bounds.width > 0 && $0.bounds.height > 0 }
        guard !over.isEmpty, let rep = Self.blankPicture(size: bounds.size, scale: scale, colorSpace: window?.colorSpace),
              let ctx = NSGraphicsContext(bitmapImageRep: rep) else { return nil }
        NSGraphicsContext.saveGraphicsState()
        defer { NSGraphicsContext.restoreGraphicsState() }
        NSGraphicsContext.current = ctx
        for v in over {
            guard let part = Self.pictureRep(of: v, scale: scale, colorSpace: window?.colorSpace) else { continue }
            var r = convert(v.bounds, from: v)
            if isFlipped { r.origin.y = bounds.height - r.maxY }
            // Its own fading is in its drawing.
            part.draw(in: r, from: .zero, operation: .sourceOver, fraction: 1, respectFlipped: true, hints: nil)
        }
        return rep.cgImage
    }

    /// An empty picture in the screen's colours.
    static func blankPicture(size: NSSize, scale: CGFloat, colorSpace: NSColorSpace?) -> NSBitmapImageRep? {
        let width = Int(ceil(size.width * scale)), height = Int(ceil(size.height * scale))
        guard width > 0, height > 0, width * height <= 16_000_000,
              var rep = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: width, pixelsHigh: height,
                                         bitsPerSample: 8, samplesPerPixel: 4, hasAlpha: true, isPlanar: false,
                                         colorSpaceName: .calibratedRGB, bytesPerRow: 0, bitsPerPixel: 0) else { return nil }
        if let colorSpace, let tagged = rep.retagging(with: colorSpace) { rep = tagged }
        rep.size = size
        return rep
    }

    /// Why the camera moves past this window live (for the `[zoom]` log).
    func whyNoMotionPicture(scale: CGFloat, far: Bool = false) -> String {
        if holdsKeyboard { return "keyboard" }
        if !far, (contentPane as? NotePane)?.hasMotionAnimation == true { return "animating" }
        if isParked { return "parked" }
        guard let p = motionPicture else { return "no picture" }
        if p.size != bounds.size { return "picture of another size" }
        if p.scale < scale * 0.7 { return String(format: "picture at %.1fx", p.scale) }
        if p.at <= pictureStaleAt { return String(format: "changed %.1fs ago", Date().timeIntervalSince(pictureStaleAt)) }
        return "picture not shown"
    }

    /// The keyboard is somewhere in this window.
    var holdsKeyboard: Bool {
        guard let responder = window?.firstResponder as? NSView else { return false }
        return responder.isDescendant(of: self)
    }

    /// The picture in the frame and over it, the CPU-drawn views hidden (the
    /// camera moves). Never in the window that holds the keyboard: hiding the
    /// view that has it hands the keyboard to nobody.
    func showMotionPicture(far: Bool = false) {
        guard motionStill == nil, let p = motionPicture, !holdsKeyboard,
              motionPictureUsable(scale: p.scale, far: far) else { return }
        let box = chrome
        let still = PanStillView(frame: box.bounds)
        still.autoresizingMask = [.width, .height]
        still.scale = p.scale
        still.layer?.contents = p.image
        let terminal = liveUnderPicture
        var hid: [NSView] = []
        for v in box.subviews where !v.isHidden {
            if let terminal, terminal.isDescendant(of: v) {
                // Inside the terminal's branch only its siblings go.
                var branch: NSView? = terminal
                while let b = branch, b !== box, let parent = b.superview {
                    for s in parent.subviews where s !== b && !s.isHidden { s.isHidden = true; hid.append(s) }
                    branch = parent
                    if parent === v { break }
                }
            } else {
                v.isHidden = true
                hid.append(v)
            }
        }
        // In the frame: faded with it as one, as at rest.
        box.addSubview(still)
        motionStill = still
        if let outer = p.outer {
            let over = PanStillView(frame: bounds)
            over.autoresizingMask = [.width, .height]
            over.scale = p.scale
            over.layer?.contents = outer
            for v in subviews where v !== box && v !== statusChip && !v.isHidden { v.isHidden = true; hid.append(v) }
            addSubview(over, positioned: .below, relativeTo: statusChip)
            motionOuterStill = over
        }
        motionHid = hid
    }

    /// Its owner hid `view` while the picture stands in for the window: the
    /// picture's end must not show it again (26.12: a simple view that went
    /// away during a pan came back with the live views for a tick).
    func keepHiddenAfterMotion(_ view: NSView) {
        motionHid.removeAll { $0 === view }
    }

    func dropMotionPicture() {
        guard let still = motionStill else { return }
        motionStill = nil
        for v in motionHid { v.isHidden = false }
        motionHid = []
        still.removeFromSuperview()
        motionOuterStill?.removeFromSuperview()
        motionOuterStill = nil
    }
}

extension CanvasViewController {
    /// On unless QEEPL_MOTION_PICTURES=0 (to compare on a test copy).
    static var motionPicturesEnabled: Bool = ProcessInfo.processInfo.environment["QEEPL_MOTION_PICTURES"] != "0" && !PtyKeeper.underTests

    /// What the camera reaches soon: the screen and half a screen around it.
    var motionReach: NSRect {
        let seen = scrollView.contentView.bounds
        return seen.insetBy(dx: -seen.width * 0.5, dy: -seen.height * 0.5)
    }

    /// The scale pictures are drawn at for the zoom now: the screen's pixels,
    /// as sharp as the live window, never more than at actual size.
    var motionScale: CGFloat { motionScale(at: scrollView.magnification) }

    /// The scale a picture needs to look sharp at `zoom`. A zoom out through
    /// the lens needs less than AppKit's zoom: a picture drawn closer is
    /// only sharper (24.12: it was judged at AppKit's zoom, "picture at 1.0x").
    func motionScale(at zoom: CGFloat) -> CGFloat { max(0.5, (view.window?.backingScaleFactor ?? 2) * min(1, zoom)) }

    /// Zoomed out this far, a window's words are too small to read.
    static let farZoom: CGFloat = 0.5
    /// Zoomed out far, a picture of a window that keeps changing (an animated
    /// note) is drawn again after this long, so it is never much behind.
    static let farPictureAge: TimeInterval = 5
    /// The camera the person sees is zoomed out far (`farZoom`).
    var motionFar: Bool { seenZoom <= Self.farZoom }

    /// Every move of the camera (AppKit's or the lens's): pictures on, and
    /// the live views back a quarter second after the last move.
    func cameraMovesNow() {
        CardMenu.current?.follow()
        motionStarted()
        guard Self.motionPicturesEnabled else { return }
        motionDropWork?.cancel()
        let work = DispatchWorkItem { [weak self] in self?.motionRested() }
        motionDropWork = work
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.25, execute: work)
    }

    /// A press lands on a window: it must be live to take it.
    func dropMotionPicture(atWindowPoint p: NSPoint) {
        guard let w = canvasWindow(atWindowPoint: p), w.motionStill != nil else { return }
        w.dropMotionPicture()
    }

    /// The camera moves: windows with a fresh picture show it; zoomed out far
    /// (or zooming there, `zoom`), any picture that may stand in.
    func motionStarted(zoom: CGFloat? = nil, force: Bool = false) {
        let stallMark = StallWatch.begin("motion-start"); defer { StallWatch.end(stallMark) }
        guard Self.motionPicturesEnabled, !isPersonDragging else { return }
        // While the Mac keeps up the camera moves the live windows (24.12).
        guard force || cameraStepOnPictures(zoom == nil ? .pan : .zoom) else { return }
        motionDropWork?.cancel()
        motionDropWork = nil
        motionActive = true
        motionDropQueue.removeAll()
        // Every move: windows that came into reach since show theirs too.
        let reach = motionReach
        // Never sharper than AppKit's own zoom asks: closer than that only the
        // lens zooms, over what AppKit drew.
        let at = zoom ?? seenZoom
        let scale = motionScale(at: min(at, scrollView.magnification))
        let far = at <= Self.farZoom
        // The window typed in stays live: hiding any of its views could take
        // the keyboard from it.
        let typing = (view.window?.firstResponder as? NSView)?.enclosingCanvasWindow
        var shown = 0
        for w in canvasWindows where w.motionStill == nil && !w.isParked && !w.isClosing && w !== typing
            && w.frame.intersects(reach) && w.motionPictureUsable(scale: scale, far: far) {
            w.showMotionPicture(far: far)
            shown += 1
        }
        if Self.traceMotion, shown > 0 {
            Log.info("motion", "\(shown) more as pictures, \(canvasWindows.filter { $0.motionStill != nil }.count) of \(canvasWindows.count)")
        }
    }

    /// The pictures of all windows together stay under this many bytes.
    static let motionMemory = 320 * 1024 * 1024

    /// QEEPL_TRACE_MOTION=1: which windows go to pictures, in the log.
    static let traceMotion = ProcessInfo.processInfo.environment["QEEPL_TRACE_MOTION"] == "1"

    /// The camera rests: the live views come back, two windows a frame, the
    /// nearest to the screen's middle first.
    func motionRested() {
        let stallMark = StallWatch.begin("motion-rest"); defer { StallWatch.end(stallMark) }
        // The lens still leads: AppKit takes the camera first, or the live
        // views would come back where it never drew.
        if lens != nil {
            commitLens()
            return
        }
        motionActive = false
        let seen = scrollView.contentView.bounds
        let middle = NSPoint(x: seen.midX, y: seen.midY)
        motionDropQueue = canvasWindows.filter { $0.motionStill != nil }
            .sorted { hypot($0.frame.midX - middle.x, $0.frame.midY - middle.y) < hypot($1.frame.midX - middle.x, $1.frame.midY - middle.y) }
            .map { Weak($0) }
        dropNextMotionPictures()
    }

    private func dropNextMotionPictures() {
        guard !motionActive else { return }
        var n = 0
        while n < 2, !motionDropQueue.isEmpty {
            if let w = motionDropQueue.removeFirst().value { w.dropMotionPicture(); n += 1 }
        }
        guard !motionDropQueue.isEmpty else { return }
        DispatchQueue.main.asyncAfter(deadline: .now() + 1.0 / 60) { [weak self] in self?.dropNextMotionPictures() }
    }

    func motionPictureCandidates(scale: CGFloat, now: Date, far: Bool = false) -> [CanvasWindowView] {
        let reach = motionReach
        return canvasWindows.filter { w in
            guard w.canMakeMotionPicture(far: far), w.frame.intersects(reach) else { return false }
            let old = w.motionPicture.map { now.timeIntervalSince($0.at) > Self.farPictureAge } ?? true
            if (w.contentPane as? NotePane)?.hasMotionAnimation == true {
                // Its spinner and bars move on their own, it is never fresh:
                // drawn only zoomed out far, where it may stand in, and again
                // once its picture is some seconds behind.
                return far && (old || !w.motionPictureUsable(scale: scale, far: true))
            }
            if w.motionPictureFresh(scale: scale) { return false }
            // Zoomed out far a window that never stops changing is drawn
            // again too, once its picture is some seconds behind.
            return now.timeIntervalSince(w.pictureStaleAt) > 0.3 || (far && old)
        }
    }

    /// While the canvas rests, windows near the screen get fresh pictures,
    /// one at a time, those that stopped changing half a second ago; after
    /// each, the main thread stays free twice as long as it took (`RestWork`).
    func motionPicturesTick() {
        let stallMark = StallWatch.begin("motion-pictures"); defer { StallWatch.end(stallMark) }
        guard Self.motionPicturesEnabled, !motionActive, motionDropQueue.isEmpty, let window = view.window, window.isVisible,
              Date().timeIntervalSince(cameraMovedAt) > 0.4, !isPersonDragging, RestWork.mayRun() else { return }
        let scale = motionScale
        let seen = scrollView.contentView.bounds
        let middle = NSPoint(x: seen.midX, y: seen.midY)
        let now = Date()
        let far = scrollView.magnification <= Self.farZoom
        let due = motionPictureCandidates(scale: scale, now: now, far: far)
        // All pictures stay under `motionMemory`, the farthest go first. A
        // picture far from the screen is kept while there is room: thrown away
        // at once (till 23.12), every zoom out drew all the windows again,
        // dozens of them right after the gesture, unchanged since.
        func size(_ p: (image: CGImage, outer: CGImage?, scale: CGFloat, size: NSSize, at: Date)?) -> Int {
            guard let p else { return 0 }
            return p.image.bytesPerRow * p.image.height + (p.outer.map { $0.bytesPerRow * $0.height } ?? 0)
        }
        var bytes = canvasWindows.reduce(0) { $0 + size($1.motionPicture) }
        if bytes > Self.motionMemory {
            let byDistance = canvasWindows.filter { $0.motionPicture != nil && $0.motionStill == nil }
                .sorted { hypot($0.frame.midX - middle.x, $0.frame.midY - middle.y) > hypot($1.frame.midX - middle.x, $1.frame.midY - middle.y) }
            for w in byDistance where bytes > Self.motionMemory {
                bytes -= size(w.motionPicture)
                w.motionPicture = nil
            }
        }
        guard let w = due.min(by: { hypot($0.frame.midX - middle.x, $0.frame.midY - middle.y) < hypot($1.frame.midX - middle.x, $1.frame.midY - middle.y) }) else { return }
        RestWork.run { w.makeMotionPicture(scale: scale, far: far) }
    }

    func startMotionPictures() {
        guard Self.motionPicturesEnabled else { return }
        let timer = Timer(timeInterval: 0.1, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated { self?.motionPicturesTick() }
        }
        RunLoop.main.add(timer, forMode: .common)
        motionTimer = timer
    }
}

/// A weak reference in a list.
final class Weak<T: AnyObject> {
    weak var value: T?
    init(_ value: T) { self.value = value }
}

extension NSView {
    /// How faded this view shows inside `root`: its alpha and its ancestors'
    /// up to `root`, not `root`'s own.
    func alpha(within root: NSView) -> CGFloat {
        var a: CGFloat = 1
        var v: NSView? = self
        while let view = v, view !== root {
            a *= view.alphaValue
            v = view.superview
        }
        return a
    }
}
