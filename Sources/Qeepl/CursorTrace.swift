import AppKit

/// For the bench: who sets which cursor while the pointer moves (`bench-hover`).
/// Swaps `-[NSCursor set]` once, records nothing unless `on`.
enum CursorTrace {
    static var on = false
    static var sets: [String] = []
    private static var installed = false

    static func install() {
        guard !installed,
              let mine = class_getInstanceMethod(NSCursor.self, #selector(NSCursor.qeeplTracedSet)),
              let theirs = class_getInstanceMethod(NSCursor.self, #selector(NSCursor.set)) else { return }
        method_exchangeImplementations(theirs, mine)
        installed = true
    }

    static func name(_ c: NSCursor?) -> String {
        guard let c else { return "none" }
        let known: [(NSCursor, String)] = [(.arrow, "arrow"), (.openHand, "openHand"), (.closedHand, "closedHand"),
                                           (.pointingHand, "pointingHand"), (.iBeam, "iBeam"), (.crosshair, "crosshair"),
                                           (.resizeUpDown, "resizeUpDown"), (.resizeLeftRight, "resizeLeftRight")]
        return known.first { $0.0 === c }?.1 ?? "other"
    }
}

extension NSCursor {
    @objc func qeeplTracedSet() {
        if CursorTrace.on {
            let caller = Thread.callStackSymbols.dropFirst(1).prefix(5).map {
                $0.split(separator: " ", omittingEmptySubsequences: true).dropFirst(3).joined(separator: " ")
            }.joined(separator: " < ")
            CursorTrace.sets.append("\(CursorTrace.name(self)) <- \(caller)")
            if CursorTrace.sets.count > 400 { CursorTrace.sets.removeFirst(100) }
        }
        qeeplTracedSet()
    }
}
