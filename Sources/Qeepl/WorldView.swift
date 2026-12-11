import AppKit

/// The huge document view that hosts every canvas window (transparent: the
/// dot grid is GridBackdropView underneath).
final class WorldView: NSView {
    override var isFlipped: Bool { true }
    override var isOpaque: Bool { false }

    weak var controller: CanvasViewController?

    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) is not supported") }

    // The controller caches its canvasWindows list; these two hooks are the
    // one place that catches every add/remove path (attach, mirrors, close,
    // profile switch), so the cache can never go stale.
    override func didAddSubview(_ subview: NSView) {
        super.didAddSubview(subview)
        controller?.invalidateWindowsCache()
    }

    override func willRemoveSubview(_ subview: NSView) {
        super.willRemoveSubview(subview)
        controller?.invalidateWindowsCache()
    }

    // No draw(_:): the background and dot grid are GridBackdropView, a GPU
    // layer under the scroll view. A drawing document view this size meant a
    // full-screen tile re-rasterization on every zoom frame.

    // Empty-canvas interactions: drag to pan, click to park keyboard focus,
    // The select tool rubber-bands; Option+drag keeps transparent-background
    // clicks here and pans instead of handing them to the application below.
    private var panGrabPoint: NSPoint?
    private var marqueeStart: NSPoint?
    /// A sleeping (locked) window moved with Option held (0.4.149): a plain
    /// click still goes through it, Option+drag carries it, still asleep.
    private weak var lockedDrag: CanvasWindowView?

    override func mouseDown(with event: NSEvent) {
        if event.modifierFlags.intersection([.command, .option, .control, .shift]) == .option,
           let w = controller?.lockedWindow(at: convert(event.locationInWindow, from: nil)) {
            // Option on a sleeping window: its close dot closes it, an edge
            // resizes it, the rest carries it, still asleep.
            if w.optionPressWhileAsleep(with: event) {
                lockedDrag = w
                NSCursor.closedHand.push()
            }
            return
        }
        window?.makeFirstResponder(self)
        // Nothing on the canvas yet: no Option pan away from the plus.
        if controller?.cameraLockedOnEmptyCanvas == true { return }
        // A click on empty canvas clears the selection, Figma-style: no
        // window stays highlighted, so two-finger scroll pans everywhere.
        controller?.deselectAll()
        // Rubber-band with the select tool (M). Option+LMB on the background
        // is the user's canvas-pan gesture.
        if controller?.tool == .select {
            marqueeStart = convert(event.locationInWindow, from: nil)
            return
        }
        panGrabPoint = event.locationInWindow
        NSCursor.closedHand.push()
    }

    override func mouseDragged(with event: NSEvent) {
        if let w = lockedDrag { w.mouseDragged(with: event); return }
        if let start = marqueeStart {
            let p = convert(event.locationInWindow, from: nil)
            let rect = NSRect(x: min(start.x, p.x), y: min(start.y, p.y),
                              width: abs(p.x - start.x), height: abs(p.y - start.y))
            controller?.updateMarquee(rect)
            return
        }
        guard panGrabPoint != nil, let scroll = enclosingScrollView else { return }
        let dx = event.deltaX / scroll.magnification
        let dy = event.deltaY / scroll.magnification
        if let controller {
            var origin = controller.cameraOrigin()
            origin.x -= dx
            origin.y -= dy
            controller.applyOrigin(origin)
        } else {
            let clip = scroll.contentView
            clip.setBoundsOrigin(NSPoint(x: clip.bounds.origin.x - dx, y: clip.bounds.origin.y - dy))
            scroll.reflectScrolledClipView(clip)
        }
        controller?.userMovedCamera()
    }

    override func mouseUp(with event: NSEvent) {
        if let w = lockedDrag {
            lockedDrag = nil
            w.mouseUp(with: event)
            NSCursor.pop()
            return
        }
        if marqueeStart != nil {
            marqueeStart = nil
            controller?.endMarquee()
        }
        if panGrabPoint != nil { NSCursor.pop() }
        panGrabPoint = nil
    }

    override var acceptsFirstResponder: Bool { true }

    // Right-click on empty canvas: a card at the pointer with a new terminal
    // or note right there, and Overview and Actual Size. The
    // other Mac's terminal stays in Remote, Close All in File.
    override func menu(for event: NSEvent) -> NSMenu? {
        controller?.showCanvasCard(for: event)
        return nil
    }

    override func resetCursorRects() {
        // Keep the default arrow; the hand only appears while dragging.
    }
}
