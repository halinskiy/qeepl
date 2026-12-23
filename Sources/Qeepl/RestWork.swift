import AppKit
import CoreGraphics
import QuartzCore

/// The drawing the canvas does on its own once the camera rests: motion
/// pictures, the stills of sleeping windows, sleep and waking at the
/// low-detail threshold. Each piece costs tens of milliseconds of the main
/// thread, up to a hundred and more for a big window.
///
/// 23.12 on the Pro (58 windows, 47 of them asleep), zooming out: pinch
/// events came 100-160 ms late (19 logged over 41 gestures), almost all from
/// the middle of one. The workers waited for the camera to rest (`cameraMovedAt`,
/// 0.4 s), but fingers held still mid-pinch send nothing, so the camera
/// looked at rest; then the workers ran back to back (a picture every 0.1 s,
/// 44% of the main thread, a still every 0.08 s, another 21-24%) and the next
/// event waited for the piece in progress.
///
/// So a piece waits for the end of a gesture the canvas saw begin, and asks
/// the system whether the person's hands are on the wheel, the trackpad or
/// the keys (the HID state counts every event, also those still waiting for
/// us). And the pieces take turns: after one that took `d`, nothing heavy
/// runs for `2 d`, two thirds of the main thread stay free.
/// Main thread only.
enum RestWork {
    /// Quiet after the person's last scroll, pinch or key before a piece runs.
    static let handsRest: TimeInterval = 0.4
    /// Free time after a piece, as a multiple of what it took.
    static let breather: Double = 2

    /// When the next heavy piece may start (`CACurrentMediaTime`).
    private(set) static var nextAt: CFTimeInterval = 0

    /// Tests say how long ago the hands moved; nil asks the system.
    static var handsForTesting: (() -> TimeInterval)?

    /// Scroll wheel 22, magnify 30, smart magnify 32: what moves the camera.
    private static let camera: [CGEventType] = [22, 30, 32].compactMap { CGEventType(rawValue: $0) }
    private static let key = CGEventType.keyDown

    /// Seconds since the person last scrolled, pinched, smart-zoomed (and,
    /// with `keys`, typed), as the system saw it. Pressed buttons count as now.
    static func sinceHands(keys: Bool = true) -> TimeInterval {
        if let t = handsForTesting { return t() }
        // Tests do not wait for whoever works at this Mac meanwhile.
        if PtyKeeper.underTests { return .greatestFiniteMagnitude }
        return systemSinceHands(keys: keys)
    }

    /// The same, from the system itself.
    static func systemSinceHands(keys: Bool) -> TimeInterval {
        if NSEvent.pressedMouseButtons != 0 { return 0 }
        let types = keys ? camera + [key] : camera
        return types.reduce(TimeInterval.greatestFiniteMagnitude) {
            min($0, CGEventSource.secondsSinceLastEventType(.hidSystemState, eventType: $1))
        }
    }

    /// A pinch or a two-finger scroll begun and not ended yet, and when its
    /// last event came (`systemUptime`). Fingers held still send nothing: the
    /// camera rests, but a piece started then is in the way once they move on
    /// (23.12 log: the pinch events that came 100-160 ms late were from the
    /// middle of a gesture).
    private static var gestureEventAt: TimeInterval?
    /// A gesture whose end never came stops holding the work after this.
    static let gestureHold: TimeInterval = 3

    /// The canvas saw a pinch or a scroll event.
    static func note(_ event: NSEvent) {
        let phase = event.phase
        if phase.contains(.ended) || phase.contains(.cancelled) {
            gestureEventAt = nil
        } else if !phase.isEmpty {
            gestureEventAt = ProcessInfo.processInfo.systemUptime
        }
    }

    /// Tests: a gesture begun (true) or ended (false).
    static func noteGestureForTesting(open: Bool) {
        gestureEventAt = open ? ProcessInfo.processInfo.systemUptime : nil
    }

    static var gestureOpen: Bool {
        guard let at = gestureEventAt else { return false }
        return ProcessInfo.processInfo.systemUptime - at < gestureHold
    }

    /// A heavy piece may start now: no gesture open, the hands rest and the
    /// last piece's breather is over. Without `keys`, typing does not hold it
    /// (a piece short enough not to be felt between two keys).
    static func mayRun(keys: Bool = true, now: CFTimeInterval = CACurrentMediaTime()) -> Bool {
        now >= nextAt && !gestureOpen && sinceHands(keys: keys) >= handsRest
    }

    /// How long until `mayRun` can be true, at least `floor`.
    static func wait(floor: TimeInterval, now: CFTimeInterval = CACurrentMediaTime()) -> TimeInterval {
        max(floor, nextAt - now, handsRest - sinceHands())
    }

    /// Runs a piece and keeps the breather after it.
    @discardableResult
    static func run<T>(_ piece: () -> T) -> T {
        let start = CACurrentMediaTime()
        let result = piece()
        let end = CACurrentMediaTime()
        nextAt = end + (end - start) * breather
        return result
    }

    /// Tests: as if nothing ran before.
    static func resetForTesting() {
        nextAt = 0
        handsForTesting = nil
        gestureEventAt = nil
    }
}
