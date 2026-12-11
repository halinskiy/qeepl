import AppKit
import ObjectiveC

/// Panning near windows was a slideshow on macOS 26 (0.4.295): on every frame
/// AppKit tells each layer whose visible part changed (a window at the edge
/// of the screen) to draw again (`NS_viewVisibleRectDidChange`), and the text
/// of that whole layer is rasterized anew on the main thread. With a dozen
/// windows of text around, a frame cost more than a frame. On a test copy
/// with eight notes or eight terminals the main thread was 71–74% busy
/// panning at zoom 0.6, 11–12% with no such calls at all.
///
/// The calls cannot simply go: a window coming in from the edge stays blank
/// until it gets one. So while the camera moves they wait, a few layers a
/// frame catch up, and every waiting layer gets its call as soon as the
/// camera rests.
///
/// Off since 0.4.297 (Kostya 30.11): windows coming in from the edge filled
/// in by chunks, black first, and he waited on every one of them. A patch
/// over the camera, not a fix; on only with QEEPL_VISIBLE_RECT_THROTTLE=1,
/// to measure.
enum VisibleRectThrottle {
    private typealias Call = @convention(c) (AnyObject, Selector) -> Void
    private static var original: Call?
    private static let selector = NSSelectorFromString("NS_viewVisibleRectDidChange")
    private(set) static var moving = false
    /// Layers waiting for their call, oldest first.
    private static var waiting: [Weak] = []
    private static var waitingIDs = Set<ObjectIdentifier>()
    private static var restWork: DispatchWorkItem?
    /// Layers that get their call on each frame of a pan.
    static let perFrame = 3
    /// How long the camera keeps still before every layer catches up.
    static let rest: TimeInterval = 0.12

    private final class Weak {
        weak var layer: AnyObject?
        init(_ layer: AnyObject) { self.layer = layer }
    }

    static var installed: Bool { original != nil }

    static func install() {
        guard original == nil,
              ProcessInfo.processInfo.environment["QEEPL_VISIBLE_RECT_THROTTLE"] == "1",
              let cls = NSClassFromString("NSViewBackingLayer"),
              let method = class_getInstanceMethod(cls, selector) else { return }
        original = unsafeBitCast(method_getImplementation(method), to: Call.self)
        let replacement: @convention(block) (AnyObject) -> Void = { layer in
            guard moving else { call(layer); return }
            let id = ObjectIdentifier(layer)
            guard !waitingIDs.contains(id) else { return }
            waitingIDs.insert(id)
            waiting.append(Weak(layer))
        }
        method_setImplementation(method, imp_implementationWithBlock(replacement))
    }

    private static func call(_ layer: AnyObject) {
        original?(layer, selector)
    }

    /// The camera moved this frame: a few waiting layers catch up, and
    /// all of them once it rests.
    static func cameraMoved() {
        guard original != nil else { return }
        moving = true
        release(perFrame)
        restWork?.cancel()
        let work = DispatchWorkItem {
            moving = false
            release(Int.max)
        }
        restWork = work
        DispatchQueue.main.asyncAfter(deadline: .now() + rest, execute: work)
    }

    private static func release(_ count: Int) {
        var done = 0
        while done < count, !waiting.isEmpty {
            let next = waiting.removeFirst()
            guard let layer = next.layer else { continue }
            waitingIDs.remove(ObjectIdentifier(layer))
            call(layer)
            done += 1
        }
        if waiting.isEmpty { waitingIDs.removeAll() }
    }
}
