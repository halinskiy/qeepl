import AppKit

/// The camera moves the live windows while the Mac keeps up (24.12, Kostya:
/// windows turning into their pictures on every move of the canvas look odd
/// at times; pictures only once the frames drop). A display link watches
/// the frames of each move: two late ones among the last eight send the
/// windows to their pictures, and the lens on, for the rest of that move.
/// The moves of that kind (a zoom costs AppKit far more than a pan) after it
/// that start with as many windows in sight, or more, start on pictures at
/// once, for some minutes; then the live camera is tried again.
@MainActor
final class CameraLoad: NSObject {
    static var enabled: Bool = ProcessInfo.processInfo.environment["QEEPL_ADAPTIVE_MOTION"] != "0" && !PtyKeeper.underTests
    /// A move ends this long after its last step.
    static let moveEnd: CFTimeInterval = 0.3
    /// A frame that took this many times its due length is late.
    static let lateFactor = 1.7
    /// Late frames among the last `watched` that send a move to pictures.
    static let lateToSwitch = 2
    static let watched = 8
    /// The first frames of a move are not judged: the display wakes up to
    /// its full rate then.
    static let settling = 2
    /// How long a move that dropped frames sends the next ones to pictures.
    static let heavyFor: TimeInterval = 300

    enum Kind { case pan, zoom }

    private weak var controller: CanvasViewController?
    private var link: CADisplayLink?
    private(set) var moving = false
    /// This move goes on pictures.
    private(set) var pictures = false
    private var lastStep: CFTimeInterval = 0
    private var lastFrame: CFTimeInterval = 0
    private var frames = 0
    private var late: [Bool] = []
    private var kind = Kind.pan
    /// The fewest windows in sight a live move of each kind dropped frames
    /// with, and when.
    private var heavyBy: [Kind: (count: Int, at: Date)] = [:]
    func heavy(_ kind: Kind) -> (count: Int, at: Date)? { heavyBy[kind] }

    init(controller: CanvasViewController?) {
        self.controller = controller
        super.init()
    }

    /// A step of the camera: whether this move goes on pictures.
    @discardableResult
    func step(_ kind: Kind = .pan, inSight count: () -> Int, now: CFTimeInterval = CACurrentMediaTime(), date: Date = Date()) -> Bool {
        guard Self.enabled else { return true }
        lastStep = now
        guard !moving else { return pictures }
        moving = true
        frames = 0
        lastFrame = 0
        late.removeAll()
        self.kind = kind
        if let h = heavyBy[kind], date.timeIntervalSince(h.at) > Self.heavyFor { heavyBy[kind] = nil }
        pictures = heavyBy[kind].map { count() >= $0.count } ?? false
        startLink()
        return pictures
    }

    /// A frame shown while the camera moves (`due`: how long a frame lasts).
    func frame(at t: CFTimeInterval, due: CFTimeInterval, date: Date = Date()) {
        guard moving else { return }
        if t - lastStep > Self.moveEnd { end(); return }
        defer { lastFrame = t }
        frames += 1
        guard lastFrame > 0, frames > Self.settling, due > 0 else { return }
        late.append(t - lastFrame > due * Self.lateFactor)
        if late.count > Self.watched { late.removeFirst(late.count - Self.watched) }
        guard !pictures, late.filter({ $0 }).count >= Self.lateToSwitch else { return }
        pictures = true
        let count = controller?.windowsInSight ?? 0
        heavyBy[kind] = (min(count, heavyBy[kind]?.count ?? .max), date)
        Log.info("motion", "the live \(kind == .zoom ? "zoom" : "pan") dropped frames with \(count) windows in sight: pictures till it rests")
        // As any move: pictures now, live again once the camera rests.
        controller?.cameraMovesNow()
    }

    func end() {
        moving = false
        link?.invalidate()
        link = nil
    }

    private func startLink() {
        guard link == nil, let host = controller?.view, host.window != nil else { return }
        let l = host.displayLink(target: self, selector: #selector(tick(_:)))
        l.preferredFrameRateRange = CAFrameRateRange(minimum: 80, maximum: 120, preferred: 120)
        l.add(to: .main, forMode: .common)
        link = l
    }

    @objc private func tick(_ l: CADisplayLink) {
        frame(at: l.timestamp, due: l.targetTimestamp - l.timestamp)
    }
}

extension CanvasViewController {
    /// Windows the person sees now.
    var windowsInSight: Int {
        let seen = seenVisibleRect
        return canvasWindows.reduce(0) { $0 + (!$1.isParked && !$1.isClosing && $1.frame.intersects(seen) ? 1 : 0) }
    }

    /// A step of the camera: whether it goes on pictures (and the lens).
    func cameraStepOnPictures(_ kind: CameraLoad.Kind = .pan) -> Bool {
        cameraLoad.step(kind, inSight: { windowsInSight })
    }
}
