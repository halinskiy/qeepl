import AppKit

/// With the always-transparent background a click on the empty canvas
/// means "the thing I see under Qeepl": the app owning the window under the pointer comes to
/// the front (its windows rise above Qeepl), so Qeepl only takes over when a window on the
/// canvas is clicked. Two-finger pan and pinch stay with Qeepl everywhere (the backdrop keeps a
/// hint of alpha so scrolls land here). Holding Option, or the hand or text tool, keeps empty
/// clicks on the canvas. The click itself only switches apps: passing it on would need
/// Accessibility.
final class ClickThrough {
    private weak var window: NSWindow?
    private weak var canvas: CanvasViewController?
    private var monitor: Any?

    var isEnabled = false {
        didSet {
            guard isEnabled != oldValue else { return }
            if isEnabled { start() } else { stop() }
        }
    }

    /// Only the Empty background (level 0) hands clicks to the app below
    /// (29.11); Blur and Solid keep them on the canvas, as Option does.
    static func passesClicks(background level: Int) -> Bool { level == 0 }

    init(window: NSWindow, canvas: CanvasViewController) {
        self.window = window
        self.canvas = canvas
    }

    private func start() {
        monitor = NSEvent.addLocalMonitorForEvents(matching: [.leftMouseDown, .rightMouseDown]) { [weak self] event in
            guard let self, self.handOff(event) else { return event }
            return nil
        }
    }

    private func stop() {
        if let monitor { NSEvent.removeMonitor(monitor) }
        monitor = nil
    }

    /// True when the click was on the empty canvas and went to the app below.
    private func handOff(_ event: NSEvent) -> Bool {
        // With Settings open, a click on the canvas only closes Settings.
        guard let window, let canvas, event.window === window, !wantsCanvas(canvas),
              !anotherQeeplWindowIsKey(than: window), !MainActor.assumeIsolated({ canvas.settingsPanel.isOpen }),
              isEmptyCanvas(event, window: window, canvas: canvas) else { return false }
        let target = Self.appBelow(window: window, at: NSEvent.mouseLocation)
            ?? NSRunningApplication.runningApplications(withBundleIdentifier: "com.apple.finder").first
        guard let target else { return false }
        target.activate()
        Log.info("canvas", "empty click: switched to \(target.localizedName ?? "?")")
        return true
    }

    /// From any other Qeepl window in front a click on the canvas means "back
    /// to the canvas", not the app below (29.11: from the Settings window there
    /// was no way back to the canvas).
    static func otherKeyWindow(_ key: NSWindow?, canvas window: NSWindow) -> Bool {
        guard let key else { return false }
        return key !== window
    }

    private func anotherQeeplWindowIsKey(than window: NSWindow) -> Bool {
        Self.otherKeyWindow(NSApp.keyWindow, canvas: window)
    }

    private func wantsCanvas(_ canvas: CanvasViewController) -> Bool {
        NSEvent.modifierFlags.contains(.option) || canvas.tool == .hand || canvas.tool == .text
            || canvas.tool == .select
    }

    private func isEmptyCanvas(_ event: NSEvent, window: NSWindow, canvas: CanvasViewController) -> Bool {
        guard let content = window.contentView else { return false }
        let p = content.convert(event.locationInWindow, from: nil)
        guard let hit = content.hitTest(p) else { return false }
        // Only the canvas's own backdrop counts as empty; any other view (a window on the
        // canvas, canvas text, the toolbar, the minimap, a banner) is Qeepl's.
        let backdrop: [NSView] = [content, canvas.scrollView, canvas.scrollView.contentView,
                                  canvas.worldView, canvas.grid, canvas.textLayer]
        // linkLayer is not backdrop: it only hit-tests on a link knob, and
        // counting it sent the knob click to the app below (0.4.70).
        guard backdrop.contains(where: { $0 === hit }) else { return false }
        // A right-click on a locked window unlocks it (the canvas monitor),
        // whichever monitor runs first: this one was installed before it
        // when the transparent background was on at launch, and the click
        // went to the app below instead (0.4.68).
        if event.type == .rightMouseDown {
            let wp = canvas.worldView.convert(event.locationInWindow, from: nil)
            if canvas.canvasWindows.contains(where: { $0.isLocked && $0.frame.contains(wp) }) { return false }
        }
        return true
    }

    /// The app of the topmost normal window under `point` (screen, bottom-left origin) that lies
    /// below Qeepl's window.
    static func appBelow(window: NSWindow, at point: NSPoint) -> NSRunningApplication? {
        let options: CGWindowListOption = [.optionOnScreenBelowWindow, .excludeDesktopElements]
        guard let list = CGWindowListCopyWindowInfo(options, CGWindowID(window.windowNumber)) as? [[String: Any]],
              let screenHeight = NSScreen.screens.first?.frame.height else { return nil }
        // Window bounds are top-left based.
        let flipped = CGPoint(x: point.x, y: screenHeight - point.y)
        let me = ProcessInfo.processInfo.processIdentifier
        for info in list {
            guard (info[kCGWindowLayer as String] as? Int) == 0,
                  let pid = info[kCGWindowOwnerPID as String] as? pid_t, pid != me,
                  (info[kCGWindowAlpha as String] as? Double ?? 1) > 0.05,
                  let b = info[kCGWindowBounds as String] as? [String: CGFloat],
                  CGRect(x: b["X"] ?? 0, y: b["Y"] ?? 0, width: b["Width"] ?? 0, height: b["Height"] ?? 0)
                    .contains(flipped) else { continue }
            return NSRunningApplication(processIdentifier: pid)
        }
        return nil
    }
}
