import AppKit
import SwiftTerm

/// Terminals nobody is reading closely stop drawing (0.4.67). A locked
/// window, or any window but the active one while zoomed far out, hides
/// its live TerminalView and shows a still of it instead, re-rendered at
/// most once a second and only after new output. The program keeps running
/// and its output keeps parsing; only the per-frame drawing stops. Measured
/// on a 29-window canvas with four agents working: their spinners alone
/// made ~32 Core Animation commits a second, each one a full composite of
/// the big window in WindowServer.
final class TerminalSleepView: NSView {
    override var isFlipped: Bool { true }
    override func hitTest(_ point: NSPoint) -> NSView? { nil }

    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        wantsLayer = true
        layer?.contentsGravity = .resize
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) is not supported") }
}

enum TerminalStill {
    /// The terminal drawn into a bitmap, background included (SwiftTerm
    /// clears the rows it draws to transparent).
    /// On the GPU SwiftTerm's `draw` draws nothing: the terminal goes back to
    /// the CPU for the picture, and to the GPU again after it unless
    /// `stayOnCPU` (a sleeping window's terminal, hidden till it wakes).
    static func bitmap(_ terminal: TerminalView, scale: CGFloat, stayOnCPU: Bool = false) -> NSBitmapImageRep? {
        let gpu = terminal.isUsingMetalRenderer
        if gpu { try? terminal.setUseMetal(false) }
        defer {
            if gpu, !stayOnCPU {
                try? terminal.setUseMetal(true)
                (terminal as? PaneTerminalView)?.matchCanvasZoom()
            }
        }
        return cpuBitmap(terminal, scale: scale)
    }

    private static func cpuBitmap(_ terminal: TerminalView, scale: CGFloat) -> NSBitmapImageRep? {
        // SwiftTerm refreshes its cached render buffer during the caret
        // update in setFrameSize. An identical size preserves the PTY grid
        // while making hidden output available to draw synchronously.
        terminal.setFrameSize(terminal.frame.size)
        let bounds = terminal.bounds
        let width = Int(ceil(bounds.width * scale))
        let height = Int(ceil(bounds.height * scale))
        guard width > 0, height > 0, width * height <= 16_000_000,
              let bitmap = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: width, pixelsHigh: height,
                                            bitsPerSample: 8, samplesPerPixel: 4, hasAlpha: true,
                                            isPlanar: false, colorSpaceName: .deviceRGB,
                                            bytesPerRow: 0, bitsPerPixel: 0),
              let context = NSGraphicsContext(bitmapImageRep: bitmap) else { return nil }
        NSGraphicsContext.saveGraphicsState()
        defer { NSGraphicsContext.restoreGraphicsState() }
        NSGraphicsContext.current = context
        context.cgContext.scaleBy(x: scale, y: scale)
        context.cgContext.translateBy(x: -bounds.minX, y: -bounds.minY)
        terminal.draw(bounds)
        terminal.nativeBackgroundColor.setFill()
        bounds.fill(using: .destinationOver)
        // SwiftTerm's cursor is a view of its own that draws as its layer's
        // delegate, which neither `draw` nor `cacheDisplay` reaches: a
        // sleeping terminal lost its cursor (01.12).
        for caret in terminal.subviews where !caret.isHidden && caret.alphaValue > 0
            && String(describing: type(of: caret)).contains("Caret") && caret.bounds.width > 0 && caret.bounds.height > 0 {
            guard let layer = caret.layer,
                  let cg = CGContext(data: nil, width: Int(ceil(caret.bounds.width * scale)), height: Int(ceil(caret.bounds.height * scale)),
                                     bitsPerComponent: 8, bytesPerRow: 0, space: CGColorSpaceCreateDeviceRGB(),
                                     bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else { continue }
            cg.scaleBy(x: scale, y: scale)
            // Its own drawing, as its layer would ask for it: `render(in:)`
            // gives the backing store, which a software render leaves empty.
            layer.delegate?.draw?(layer, in: cg)
            guard let image = cg.makeImage() else { continue }
            context.cgContext.draw(image, in: caret.frame)
        }
        return bitmap
    }
}

extension CanvasWindowView {
    /// The live terminal of a local or mirrored terminal window.
    var liveTerminal: TerminalView? {
        (contentPane as? TerminalPane)?.terminal ?? (contentPane as? RemoteTerminalPane)?.terminal
    }

    /// When the terminal last printed: a newer stamp than the still's means redraw it.
    var outputStamp: Date {
        (contentPane as? TerminalPane)?.lastOutputAt ?? (contentPane as? RemoteTerminalPane)?.lastOutputAt ?? .distantPast
    }

    /// Whether this window's terminal should draw live right now.
    func refreshRenderSleep() {
        let asleep = liveTerminal != nil && !isClosing && (isLocked || (lowDetail && !isActiveWindow))
        guard asleep != (sleepView != nil) else { return }
        if asleep { fallAsleep() } else { wakeUp() }
    }

    private func fallAsleep() {
        markPictureStale()
        guard let terminal = liveTerminal, let host = terminal.superview else { return }
        let still = TerminalSleepView(frame: terminal.frame)
        still.autoresizingMask = terminal.autoresizingMask
        host.addSubview(still, positioned: .above, relativeTo: terminal)
        sleepView = still
        redrawStill()
        terminal.isHidden = true
        RenderSleepClock.shared.add(self)
        // What lies over the terminal (the simple view with the conversation,
        // prompt ticks, Codex's line) joins the still a moment later, once the
        // camera rests, a window at a time: it costs tens of milliseconds a
        // window, and a zoom past 0.5 puts every window to sleep at once
        // (30.11: drawn at once, it froze every zoom). Till then it stays live.
        StillComposer.shared.add(self)
    }

    private func wakeUp() {
        markPictureStale()
        RenderSleepClock.shared.remove(self)
        StillComposer.shared.remove(self)
        if let terminal = liveTerminal {
            terminal.isHidden = false
            if PaneTerminalView.gpu, !terminal.isUsingMetalRenderer {
                try? terminal.setUseMetal(true)
                (terminal as? PaneTerminalView)?.matchCanvasZoom()
            }
            // SwiftTerm draws from a cached render buffer that only took the
            // rows changed while hidden; a same-size setFrameSize rebuilds it
            // whole. Without it a woken terminal showed just its spinner row
            // and timer, the rest blank (0.4.69).
            terminal.setFrameSize(terminal.frame.size)
            terminal.needsDisplay = true
        }
        for v in sleepHid { v.isHidden = false }
        sleepHid = []
        sleepView?.removeFromSuperview()
        sleepView = nil
    }

    /// The still was taken in the old colors: retake it after a light/dark switch.
    func refreshStillAfterLookChange() {
        guard sleepView != nil else { return }
        retakeStill()
    }

    /// The terminal printed or changed size since its still.
    var stillIsStale: Bool {
        guard sleepView != nil, let terminal = liveTerminal else { return false }
        return outputStamp > stillStamp || stillTerminalSize != terminal.frame.size
    }

    /// Re-renders the still if the terminal printed or changed size since.
    func redrawStillIfStale() {
        if stillIsStale { retakeStill() }
    }

    /// A still with the views over the terminal in it is retaken whole by
    /// the composer; a bare one at once.
    private func retakeStill() {
        if sleepHid.isEmpty { redrawStill() }
        StillComposer.shared.add(self)
    }

    /// The views over the terminal that are shown now.
    private var shownOverTerminal: [NSView] {
        guard let terminal = liveTerminal, let host = terminal.superview,
              let index = host.subviews.firstIndex(of: terminal) else { return [] }
        return host.subviews[(index + 1)...].filter { $0 !== sleepView && !$0.isHidden && !($0 is LoadingView) }
    }

    /// The still with everything over the terminal drawn into it; those
    /// views then sleep too, till the window wakes. False when there was
    /// nothing over the terminal.
    /// A view that came over the terminal after the still was drawn (the
    /// simple view, once the window found its conversation) joins it.
    @discardableResult
    func composeStill() -> Bool {
        guard sleepView != nil else { return false }
        let came = shownOverTerminal
        let overlays = sleepHid + came
        guard !overlays.isEmpty, !came.contains(where: { ($0 as? SimpleClaudeView)?.isReading == true }) else { return false }
        redrawStill(with: overlays)
        sleepHid = overlays
        for v in came { v.isHidden = true }
        return true
    }

    private func redrawStill(with overlays: [NSView] = []) {
        guard let still = sleepView, let terminal = liveTerminal else { return }
        still.frame = terminal.frame
        // Half resolution is still sharp: a sleeping window is either seen
        // through (locked) or zoomed out below 0.5.
        let scale = (window?.backingScaleFactor ?? 2) * (lowDetail ? CanvasViewController.lowDetailZoom : 1)
        stillStamp = Date()
        stillTerminalSize = terminal.frame.size
        guard var rep = TerminalStill.bitmap(terminal, scale: scale, stayOnCPU: true) else {
            still.layer?.contents = nil
            return
        }
        // In the terminal's points: the still reaches as far as what is drawn
        // into it. The simple view covers the pane up to its top while Claude's
        // terminal stands lower by the rows under its box: a still of the
        // terminal alone left that top empty (01.12, Kostya's screen 339: a
        // third of the window blank while zoomed out).
        var area = terminal.bounds
        if let host = terminal.superview {
            let room = terminal.convert(host.bounds, from: host)
            for v in overlays where v.bounds.width > 0 && v.bounds.height > 0 {
                area = area.union(terminal.convert(v.bounds, from: v).intersection(room))
            }
            if area != terminal.bounds, let wide = Self.widen(rep, from: terminal.bounds, to: area, scale: scale,
                                                              background: terminal.nativeBackgroundColor) {
                rep = wide
                still.frame = host.convert(area, from: terminal)
            }
        }
        if !overlays.isEmpty, let ctx = NSGraphicsContext(bitmapImageRep: rep) {
            let hidden = overlays.filter(\.isHidden)
            for v in hidden { v.isHidden = false }
            NSGraphicsContext.saveGraphicsState()
            NSGraphicsContext.current = ctx
            for v in overlays where v.bounds.width > 0 && v.bounds.height > 0 {
                // Drawn right at the still's scale: no resampling afterwards.
                let r = terminal.convert(v.bounds, from: v).offsetBy(dx: -area.minX, dy: -area.minY)
                let target = NSRect(x: (r.minX * scale).rounded(), y: (r.minY * scale).rounded(),
                                    width: (r.width * scale).rounded(), height: (r.height * scale).rounded())
                guard target.width >= 1, target.height >= 1,
                      let part = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: Int(target.width), pixelsHigh: Int(target.height),
                                                  bitsPerSample: 8, samplesPerPixel: 4, hasAlpha: true, isPlanar: false,
                                                  colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0) else { continue }
                part.size = v.bounds.size
                v.cacheDisplay(in: v.bounds, to: part)
                part.draw(in: target, from: .zero, operation: .sourceOver, fraction: 1, respectFlipped: true,
                          hints: [.interpolation: NSNumber(value: NSImageInterpolation.none.rawValue)])
            }
            NSGraphicsContext.restoreGraphicsState()
            for v in hidden { v.isHidden = true }
        }
        still.layer?.contents = rep.cgImage
    }

    /// The simple view's driver of a terminal window.
    var simpleDriver: SimpleViewDriver? {
        (contentPane as? TerminalPane)?.simple ?? (contentPane as? RemoteTerminalPane)?.simple
    }

    /// The simple view is up in this window, also while a picture stands in
    /// for it (sleep, motion).
    var showsSimpleView: Bool { simpleDriver?.isShown == true }

    /// The terminal's panel as the window shows it, at a fixed scale whatever
    /// the zoom and wherever the window stands: the terminal's own buffer, then
    /// every view over it (the simple view, the Codex line, the covers, the
    /// ticks) in its place, cut to the panel. Views hidden only for a picture
    /// (sleep, motion) are shown for the drawing and hidden again; nothing is
    /// moved, resized or put elsewhere, so the PTY grid stays as it is.
    func shownTerminalPicture(scale: CGFloat) -> NSBitmapImageRep? {
        guard let terminal = liveTerminal, let host = terminal.superview,
              let index = host.subviews.firstIndex(of: terminal),
              let rep = Self.blankPicture(size: host.bounds.size, scale: scale, colorSpace: window?.colorSpace),
              let ctx = NSGraphicsContext(bitmapImageRep: rep) else { return nil }
        let cached = sleepHid + motionHid
        let over = host.subviews[(index + 1)...].filter { v in
            v !== sleepView && !(v is PanStillView) && v.bounds.width > 0 && v.bounds.height > 0
                && (!v.isHidden || cached.contains { $0 === v })
        }
        func placed(_ v: NSView) -> NSRect {
            var r = host.convert(v.bounds, from: v)
            if host.isFlipped { r.origin.y = host.bounds.height - r.maxY }
            return r
        }
        let buffer = TerminalStill.bitmap(terminal, scale: scale, stayOnCPU: sleepView != nil)
        let hidden = over.filter(\.isHidden)
        for v in hidden { v.isHidden = false }
        defer { for v in hidden { v.isHidden = true } }
        NSGraphicsContext.saveGraphicsState()
        defer { NSGraphicsContext.restoreGraphicsState() }
        NSGraphicsContext.current = ctx
        terminal.nativeBackgroundColor.setFill()
        NSRect(origin: .zero, size: host.bounds.size).fill()
        buffer?.draw(in: placed(terminal), from: .zero, operation: .sourceOver, fraction: 1, respectFlipped: true, hints: nil)
        let panel = NSRect(origin: .zero, size: host.bounds.size)
        for v in over where placed(v).intersects(panel) {
            // Each drawn on its own at the picture's scale, its scrolled text
            // and picture tiles in place.
            guard let part = Self.pictureRep(of: v, scale: scale, colorSpace: window?.colorSpace) else { continue }
            part.draw(in: placed(v), from: .zero, operation: .sourceOver, fraction: 1, respectFlipped: true, hints: nil)
        }
        return rep
    }

    /// The terminal's still on a larger ground (`area`, in the terminal's
    /// points), the rest in the terminal's background.
    private static func widen(_ rep: NSBitmapImageRep, from bounds: NSRect, to area: NSRect, scale: CGFloat,
                              background: NSColor) -> NSBitmapImageRep? {
        let width = Int(ceil(area.width * scale)), height = Int(ceil(area.height * scale))
        guard width > 0, height > 0, width * height <= 16_000_000,
              let wide = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: width, pixelsHigh: height, bitsPerSample: 8,
                                          samplesPerPixel: 4, hasAlpha: true, isPlanar: false, colorSpaceName: .deviceRGB,
                                          bytesPerRow: 0, bitsPerPixel: 0),
              let ctx = NSGraphicsContext(bitmapImageRep: wide) else { return nil }
        NSGraphicsContext.saveGraphicsState()
        defer { NSGraphicsContext.restoreGraphicsState() }
        NSGraphicsContext.current = ctx
        background.setFill()
        NSRect(x: 0, y: 0, width: width, height: height).fill()
        let at = NSRect(x: ((bounds.minX - area.minX) * scale).rounded(), y: ((bounds.minY - area.minY) * scale).rounded(),
                        width: CGFloat(rep.pixelsWide), height: CGFloat(rep.pixelsHigh))
        rep.draw(in: at, from: .zero, operation: .copy, fraction: 1, respectFlipped: false, hints: nil)
        return wide
    }
}

/// Draws the views over sleeping terminals into their stills, one window at
/// a time and only while the camera rests and the person's hands do (no
/// button, pinch, scroll or key, `RestWork`): each costs tens of milliseconds
/// of the main thread, and the next waits twice as long as the last took.
@MainActor
final class StillComposer {
    static let shared = StillComposer()
    private var queue: [Weak] = []
    private var scheduled = false
    private struct Weak { weak var window: CanvasWindowView? }
    /// Quiet before the first one, and between two.
    static let rest: TimeInterval = 0.4
    static let gap: TimeInterval = 0.08

    func add(_ w: CanvasWindowView) {
        queue.removeAll { $0.window == nil }
        if !queue.contains(where: { $0.window === w }) { queue.append(Weak(window: w)) }
        schedule(after: Self.rest)
    }

    func remove(_ w: CanvasWindowView) {
        queue.removeAll { $0.window == nil || $0.window === w }
    }

    private func schedule(after delay: TimeInterval) {
        guard !scheduled, !queue.isEmpty else { return }
        scheduled = true
        DispatchQueue.main.asyncAfter(deadline: .now() + delay) { [weak self] in
            MainActor.assumeIsolated { self?.step() }
        }
    }

    private func step() {
        scheduled = false
        queue.removeAll { $0.window?.sleepView == nil }
        guard let w = queue.first?.window else { return }
        let quiet = Date().timeIntervalSince(w.controller?.cameraMovedAt ?? .distantPast) >= Self.rest
        guard quiet else { return schedule(after: Self.rest) }
        guard RestWork.mayRun() else { return schedule(after: RestWork.wait(floor: Self.gap)) }
        queue.removeFirst()
        RestWork.run { w.composeStill() }
        schedule(after: Self.gap)
    }

    /// Everything waiting, at once (tests).
    func drainForTesting() {
        while let w = queue.first?.window {
            queue.removeFirst()
            w.composeStill()
        }
        queue.removeAll()
    }
}

/// One 1 Hz timer for every sleeping window, running only while any sleeps.
final class RenderSleepClock {
    static let shared = RenderSleepClock()
    private let windows = NSHashTable<CanvasWindowView>.weakObjects()
    private var timer: Timer?

    func add(_ w: CanvasWindowView) {
        windows.add(w)
        guard timer == nil else { return }
        let t = Timer(timeInterval: 1, repeats: true) { [weak self] _ in self?.tick() }
        t.tolerance = 0.3
        RunLoop.main.add(t, forMode: .common)
        timer = t
    }

    func remove(_ w: CanvasWindowView) {
        windows.remove(w)
        if windows.count == 0 { timer?.invalidate(); timer = nil }
    }

    /// Stills of windows that printed since, taken again: not while the
    /// person pinches or scrolls, oldest first and only for `budget`; what is
    /// left goes next second. Typing does not hold them: one tick is short.
    /// (23.12: every sleeping window that printed was drawn in the same tick,
    /// also in the middle of a pinch.)
    private func tick() {
        defer { if windows.count == 0 { timer?.invalidate(); timer = nil } }
        let due = windows.allObjects.filter { !$0.isParked && $0.stillIsStale }.sorted { $0.stillStamp < $1.stillStamp }
        guard !due.isEmpty, RestWork.mayRun(keys: false) else { return }
        RestWork.run {
            let start = CACurrentMediaTime()
            for w in due {
                w.redrawStillIfStale()
                if CACurrentMediaTime() - start > Self.budget { break }
            }
        }
    }

    /// Main-thread time the stills may take in one tick before the rest wait.
    static let budget: CFTimeInterval = 0.012
}

// MARK: Pictures of resting windows

/// A window that rests becomes a picture of itself (0.4.299, Kostya 30.11:
/// "comfortable work with dozens of terminals"). On macOS 26 AppKit draws a
/// window's text again on the CPU whenever the part of it on the screen
/// changes, and on a pan that is every window at the edge on every frame.
/// A picture is a finished image: the GPU moves it and AppKit draws nothing.
/// Made while the canvas rests and kept across pans (0.4.292 made them at
/// the start of each pan and dropped them a quarter second after it, which
/// was worse than nothing); the live window comes back the moment anything
/// in it changes or the person reaches for it.
final class PanStillView: NSView {
    /// Pixels a point it was drawn at: a zoom far from it draws it again.
    var scale: CGFloat = 1

    override func hitTest(_ point: NSPoint) -> NSView? { nil }
    // The image is set straight on the layer: AppKit has nothing to draw,
    // and a pan that changes the visible part asks it for nothing.
    override var wantsUpdateLayer: Bool { true }
    override func updateLayer() {}

    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        wantsLayer = true
        layerContentsRedrawPolicy = .never
        layer?.contentsGravity = .resize
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) is not supported") }
}

extension CanvasWindowView {
    /// The content becomes its picture, `scale` pixels a point. False when it
    /// could not be drawn.
    /// The whole window, its title bar and chips too: live, they were drawn
    /// again on every frame of a pan like the content.
    @discardableResult
    func showPanStill(scale: CGFloat) -> Bool {
        guard panStill == nil, !isClosing, !isParked, !contentPane.isHidden, bounds.width > 0, bounds.height > 0,
              let image = Self.picture(of: self, scale: scale, colorSpace: window?.colorSpace) else { return false }
        let still = PanStillView(frame: bounds)
        still.autoresizingMask = [.width, .height]
        still.scale = scale
        still.layer?.contents = image
        panStillHid = subviews.filter { !$0.isHidden }
        for v in panStillHid { v.isHidden = true }
        addSubview(still)
        panStill = still
        return true
    }

    /// Draws the picture again at another scale, the old one shown meanwhile.
    func redrawPanStill(scale: CGFloat) {
        guard let still = panStill else { return }
        still.isHidden = true
        for v in panStillHid { v.isHidden = false }
        let image = Self.picture(of: self, scale: scale, colorSpace: window?.colorSpace)
        for v in panStillHid { v.isHidden = true }
        still.isHidden = false
        guard let image else { dropPanStill(); return }
        still.frame = bounds
        still.scale = scale
        still.layer?.contents = image
    }

    private static func picture(of pane: NSView, scale: CGFloat, colorSpace: NSColorSpace?) -> CGImage? {
        pictureRep(of: pane, scale: scale, colorSpace: colorSpace)?.cgImage
    }

    static func pictureRep(of pane: NSView, scale: CGFloat, colorSpace: NSColorSpace?) -> NSBitmapImageRep? {
        let size = pane.bounds.size
        let width = Int(ceil(size.width * scale)), height = Int(ceil(size.height * scale))
        guard width > 0, height > 0, width * height <= 16_000_000,
              var rep = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: width, pixelsHigh: height,
                                         bitsPerSample: 8, samplesPerPixel: 4, hasAlpha: true, isPlanar: false,
                                         colorSpaceName: .calibratedRGB, bytesPerRow: 0, bitsPerPixel: 0) else { return nil }
        // In the screen's colors: the picture goes to the screen as it is,
        // not converted on its way there.
        if let colorSpace, let tagged = rep.retagging(with: colorSpace) { rep = tagged }
        rep.size = size
        // Scroll views' content is drawn in place afterwards: drawn with the
        // rest, a short note's text came out higher than its view shows it.
        let scrolls = scrollViews(in: pane)
        let docs = scrolls.compactMap { $0.documentView }.filter { !$0.isHidden }
        for d in docs { d.isHidden = true }
        pane.cacheDisplay(in: pane.bounds, to: rep)
        for d in docs { d.isHidden = false }
        redrawScrolledContent(scrolls, of: pane, into: rep)
        drawTiles(of: pane, into: rep)
        return rep
    }

    /// A scroll view's content as it sits on the screen: the drawn picture put
    /// a short note's text higher than its view shows it (its clip origin is
    /// negative), so each scroll view's visible part is drawn again in place.
    private static func scrollViews(in root: NSView) -> [NSScrollView] {
        var scrolls: [NSScrollView] = []
        func collect(_ v: NSView) {
            // A view made clear (a note's text under its board) shows nothing,
            // so nothing of it is drawn again over the picture.
            for s in v.subviews where !s.isHidden && s.alphaValue > 0 {
                if let sv = s as? NSScrollView { scrolls.append(sv) } else { collect(s) }
            }
        }
        collect(root)
        return scrolls
    }

    private static func redrawScrolledContent(_ scrolls: [NSScrollView], of root: NSView, into rep: NSBitmapImageRep) {
        guard !scrolls.isEmpty, let ctx = NSGraphicsContext(bitmapImageRep: rep) else { return }
        let scale = CGFloat(rep.pixelsWide) / max(1, root.bounds.width)
        for sv in scrolls {
            guard let doc = sv.documentView else { continue }
            let clip = sv.contentView
            let visible = clip.bounds.intersection(doc.frame)
            guard visible.width > 0, visible.height > 0 else { continue }
            let docRect = doc.convert(visible, from: clip)
            let pw = Int(ceil(docRect.width * scale)), ph = Int(ceil(docRect.height * scale))
            guard let part = doc.bitmapImageRepForCachingDisplay(in: docRect) ?? NSBitmapImageRep(
                bitmapDataPlanes: nil, pixelsWide: pw, pixelsHigh: ph, bitsPerSample: 8, samplesPerPixel: 4,
                hasAlpha: true, isPlanar: false, colorSpaceName: .calibratedRGB, bytesPerRow: 0, bitsPerPixel: 0) else { continue }
            doc.cacheDisplay(in: docRect, to: part)
            var target = root.convert(visible, from: clip)
            if root.isFlipped { target.origin.y = root.bounds.height - target.maxY }
            NSGraphicsContext.saveGraphicsState()
            NSGraphicsContext.current = ctx
            // As faded as the window shows it: `cacheDisplay` fades the rest
            // with the views' alpha (the root's too), this part is drawn on its own.
            part.draw(in: target, from: .zero, operation: .sourceOver, fraction: clip.alpha(within: root) * root.alphaValue,
                      respectFlipped: true, hints: nil)
            NSGraphicsContext.restoreGraphicsState()
        }
    }

    /// Picture tiles of a conversation live only in layers, which a drawn
    /// picture leaves out: they are drawn into it here as they look.
    private static func drawTiles(of pane: NSView, into rep: NSBitmapImageRep) {
        var tiles: [PictureTileView] = []
        func collect(_ v: NSView) {
            for s in v.subviews where !s.isHidden {
                if let t = s as? PictureTileView { tiles.append(t) } else { collect(s) }
            }
        }
        collect(pane)
        guard !tiles.isEmpty, let ctx = NSGraphicsContext(bitmapImageRep: rep) else { return }
        NSGraphicsContext.saveGraphicsState()
        defer { NSGraphicsContext.restoreGraphicsState() }
        NSGraphicsContext.current = ctx
        let cg = ctx.cgContext
        for t in tiles {
            guard let image = t.thumbnailImage else { continue }
            // Only what shows of it: a tile scrolled past the conversation's
            // edge stood whole over the title bar while the camera moved
            // (01.12, Kostya's screen 338).
            let visible = t.visibleRect
            guard !visible.isEmpty else { continue }
            var shown = pane.convert(visible, from: t)
            if pane.isFlipped { shown.origin.y = pane.bounds.height - shown.maxY }
            var r = pane.convert(t.bounds, from: t)
            if pane.isFlipped { r.origin.y = pane.bounds.height - r.maxY }
            let radius = t.layer?.cornerRadius ?? 6
            cg.saveGState()
            defer { cg.restoreGState() }
            cg.clip(to: shown)
            cg.saveGState()
            cg.setAlpha(t.alpha(within: pane) * pane.alphaValue)
            cg.addPath(CGPath(roundedRect: r, cornerWidth: radius, cornerHeight: radius, transform: nil))
            cg.clip()
            let fill = max(r.width / CGFloat(image.width), r.height / CGFloat(image.height))
            let w = CGFloat(image.width) * fill, h = CGFloat(image.height) * fill
            cg.draw(image, in: CGRect(x: r.midX - w / 2, y: r.midY - h / 2, width: w, height: h))
            cg.restoreGState()
            if let edge = t.layer?.borderColor {
                cg.setStrokeColor(edge.copy(alpha: edge.alpha * t.alpha(within: pane) * pane.alphaValue) ?? edge)
                cg.setLineWidth(1)
                cg.addPath(CGPath(roundedRect: r.insetBy(dx: 0.5, dy: 0.5), cornerWidth: radius, cornerHeight: radius, transform: nil))
                cg.strokePath()
            }
        }
    }

    /// The live content again, drawn whole.
    func dropPanStill() {
        guard let still = panStill else { return }
        panStill = nil
        for v in panStillHid { v.isHidden = false }
        panStillHid = []
        contentPane.isHidden = isParked
        if !isParked, let terminal = liveTerminal, sleepView == nil {
            // As after a sleep: SwiftTerm took only the rows that changed while hidden.
            terminal.setFrameSize(terminal.frame.size)
            terminal.needsDisplay = true
        }
        still.removeFromSuperview()
    }

    /// Something in the window changed (output, an edit): it is live again,
    /// and becomes a picture once it rests.
    func contentChanged() {
        contentChangedAt = Date()
        // CPU-rendered content is baked into the motion picture. A live
        // Metal terminal (or sleep image) stays underneath and updates itself.
        if liveUnderPicture == nil { markPictureStale() }
        if panStill != nil {
            dropPanStill()
            if CanvasViewController.traceResting {
                Log.info("resting", "\(id.prefix(8)) woke: \(Thread.callStackSymbols.dropFirst(1).prefix(4).map { $0.split(separator: " ").dropFirst(3).prefix(1).joined() }.joined(separator: " < "))")
            }
        }
    }
}
