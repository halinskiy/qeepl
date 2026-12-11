import AppKit
import ObjectiveC

/// Who asks views and layers to draw again (QEEPL_TRACE_DISPLAY=1, test
/// copies only): every call is counted by the few frames above it, and
/// the busiest callers go to the log every two seconds.
enum DisplayTrace {
    static var counts: [String: Int] = [:]
    static var installed = false

    static func install() {
        guard !installed, ProcessInfo.processInfo.environment["QEEPL_TRACE_DISPLAY"] == "1" else { return }
        installed = true
        swap(NSView.self, #selector(NSView.setNeedsDisplay(_:)), #selector(NSView.qeeplTraceSetNeedsDisplay(_:)))
        swap(NSView.self, #selector(setter: NSView.needsDisplay), #selector(NSView.qeeplTraceSetNeedsDisplayFlag(_:)))
        swap(CALayer.self, #selector(CALayer.setNeedsDisplay as (CALayer) -> () -> Void), #selector(CALayer.qeeplTraceSetNeedsDisplay))
        swap(CALayer.self, #selector(CALayer.setNeedsDisplay(_:)), #selector(CALayer.qeeplTraceSetNeedsDisplayIn(_:)))
        swap(NSView.self, #selector(setter: NSView.needsLayout), #selector(NSView.qeeplTraceSetNeedsLayout(_:)))
        Timer.scheduledTimer(withTimeInterval: 2, repeats: true) { _ in
            let top = counts.sorted { $0.value > $1.value }.prefix(12)
            if !top.isEmpty {
                Log.info("trace", "display calls in 2 s:\n" + top.map { "\($0.value)  \($0.key)" }.joined(separator: "\n"))
            }
            counts = [:]
        }
    }

    private static func swap(_ cls: AnyClass, _ a: Selector, _ b: Selector) {
        guard let m1 = class_getInstanceMethod(cls, a), let m2 = class_getInstanceMethod(cls, b) else { return }
        method_exchangeImplementations(m1, m2)
    }

    static func note(_ what: String) {
        let frames = Thread.callStackSymbols.dropFirst(3).prefix(7).map { line -> String in
            let parts = line.split(separator: " ", omittingEmptySubsequences: true)
            return parts.count > 3 ? parts[3...].joined(separator: " ").prefix(70).description : line
        }
        counts[what + " ← " + frames.joined(separator: " ← "), default: 0] += 1
    }
}

extension NSView {
    @objc func qeeplTraceSetNeedsDisplay(_ rect: NSRect) {
        DisplayTrace.note("\(type(of: self)).setNeedsDisplay(rect)")
        qeeplTraceSetNeedsDisplay(rect)
    }
    @objc func qeeplTraceSetNeedsLayout(_ flag: Bool) {
        if flag { DisplayTrace.note("\(type(of: self)).needsLayout=true") }
        qeeplTraceSetNeedsLayout(flag)
    }
    @objc func qeeplTraceSetNeedsDisplayFlag(_ flag: Bool) {
        if flag { DisplayTrace.note("\(type(of: self)).needsDisplay=true") }
        qeeplTraceSetNeedsDisplayFlag(flag)
    }
}

extension CALayer {
    @objc func qeeplTraceSetNeedsDisplay() {
        DisplayTrace.note("\(type(of: self)) \((delegate as? NSView).map { "\(type(of: $0))" } ?? "").setNeedsDisplay")
        qeeplTraceSetNeedsDisplay()
    }
    @objc func qeeplTraceSetNeedsDisplayIn(_ rect: CGRect) {
        DisplayTrace.note("\(type(of: self)) \((delegate as? NSView).map { "\(type(of: $0))" } ?? "").setNeedsDisplayIn")
        qeeplTraceSetNeedsDisplayIn(rect)
    }
}
