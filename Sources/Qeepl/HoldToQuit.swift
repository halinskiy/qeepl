import AppKit

@MainActor
final class HoldToQuitController {
    private let now: () -> TimeInterval
    private let automaticTimer: Bool
    private let keysStillDown: () -> Bool
    private let onProgress: (CGFloat?) -> Void
    private let onQuit: () -> Void
    private var startedAt: TimeInterval?
    private var completed = false
    private var timer: Timer?
    private var inactiveObserver: NSObjectProtocol?

    init(now: @escaping () -> TimeInterval = { CACurrentMediaTime() },
         automaticTimer: Bool = true,
         keysStillDown: @escaping () -> Bool = {
             CGEventSource.keyState(.combinedSessionState, key: 12)
                 && CGEventSource.flagsState(.combinedSessionState)
                     .intersection([.maskCommand, .maskControl, .maskAlternate, .maskShift]) == .maskCommand
         },
         onProgress: @escaping (CGFloat?) -> Void,
         onQuit: @escaping () -> Void) {
        self.now = now
        self.automaticTimer = automaticTimer
        self.keysStillDown = keysStillDown
        self.onProgress = onProgress
        self.onQuit = onQuit
        inactiveObserver = NotificationCenter.default.addObserver(
            forName: NSApplication.didResignActiveNotification, object: nil, queue: .main
        ) { [weak self] _ in
            MainActor.assumeIsolated { self?.cancel() }
        }
    }

    deinit {
        timer?.invalidate()
        if let inactiveObserver { NotificationCenter.default.removeObserver(inactiveObserver) }
    }

    /// Called before AppKit dispatches key equivalents to menus or WebKit.
    /// Key codes work on Russian layouts too; no global event tap is installed.
    func handle(_ event: NSEvent) -> Bool {
        switch event.type {
        case .keyDown:
            let flags = event.modifierFlags.intersection([.command, .control, .option, .shift])
            guard event.keyCode == 12, flags == .command else {
                cancel()
                return false
            }
            // Repeats belong to the initial press, including after cancellation.
            // Never let a repeat fall through to the menu's immediate Quit action.
            if !event.isARepeat, startedAt == nil, !completed {
                startedAt = now()
                Log.info("life", "hold ⌘Q started")
                onProgress(0)
                if automaticTimer {
                    let t = Timer(timeInterval: 1.0 / 60, repeats: true) { [weak self] _ in
                        MainActor.assumeIsolated { self?.tick() }
                    }
                    timer = t
                    RunLoop.main.add(t, forMode: .common)
                }
            }
            return true
        case .keyUp:
            guard event.keyCode == 12 else { return false }
            let consumed = startedAt != nil || completed
            cancel()
            return consumed
        case .flagsChanged:
            if event.modifierFlags.intersection([.command, .control, .option, .shift]) != .command {
                cancel()
            }
            return false
        default:
            return false
        }
    }

    func tick() {
        guard let startedAt, !completed else { return }
        // A busy main loop can run the timer before an already queued keyUp.
        // Read the current chord too, so a delay never turns a tap into Quit.
        guard keysStillDown() else { cancel(); return }
        let progress = min(1, max(0, (now() - startedAt) / 2))
        onProgress(CGFloat(progress))
        if progress >= 1 {
            completed = true
            Log.info("life", "hold ⌘Q completed: quitting")
            timer?.invalidate()
            timer = nil
            onQuit()
        }
    }

    func cancel() {
        guard startedAt != nil || completed else { return }
        if let startedAt, !completed {
            Log.info("life", String(format: "hold ⌘Q released after %.1fs, no quit", now() - startedAt))
        }
        timer?.invalidate()
        timer = nil
        startedAt = nil
        completed = false
        onProgress(nil)
    }
}

/// Only the filled white segment is drawn. No track, label or hit target.
final class QuitProgressView: NSView {
    var progress: CGFloat? {
        didSet {
            isHidden = progress == nil
            needsDisplay = true
        }
    }

    override init(frame: NSRect) {
        super.init(frame: frame)
        isHidden = true
        setAccessibilityElement(false)
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) is not supported") }
    override func hitTest(_ point: NSPoint) -> NSView? { nil }

    override func draw(_ dirtyRect: NSRect) {
        guard let progress, progress.isFinite else { return }
        Palette.ink.setFill()
        NSRect(x: 0, y: 0, width: bounds.width * min(1, max(0, progress)),
               height: bounds.height).fill()
    }
}
