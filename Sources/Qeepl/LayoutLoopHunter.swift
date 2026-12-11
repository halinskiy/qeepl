import AppKit
import ObjectiveC

/// Dev-only tracer for macOS 26/27 layout-feedback-loop crashes
/// (`NSGenericException: window marked as needing another Layout Window
/// pass after exceeding the limit`). The throw-site backtrace is all AppKit
/// frames, so it never names the view that keeps invalidating itself; this
/// hooks `-[NSView setNeedsLayout:]`, counts calls per view class and dumps
/// the first hot call site's stack. Enable with QEEPL_LAYOUT_HUNT=1.
enum LayoutLoopHunter {
    private static var counts: [String: Int] = [:]
    private static var dumped: Set<String> = []

    static func installIfRequested() {
        guard ProcessInfo.processInfo.environment["QEEPL_LAYOUT_HUNT"] != nil else { return }
        let sel = NSSelectorFromString("setNeedsLayout:")
        guard let m = class_getInstanceMethod(NSView.self, sel) else { return }
        typealias Setter = @convention(c) (NSView, Selector, ObjCBool) -> Void
        let orig = unsafeBitCast(method_getImplementation(m), to: Setter.self)
        let hook: @convention(block) (NSView, ObjCBool) -> Void = { view, flag in
            if flag.boolValue, Thread.isMainThread {
                let key = String(describing: type(of: view))
                let n = (counts[key] ?? 0) + 1
                counts[key] = n
                // A view invalidating itself hundreds of times in a couple of
                // seconds IS the loop; one stack from inside it names the driver.
                if n == 100, !dumped.contains(key) {
                    dumped.insert(key)
                    var chain = "", v: NSView? = view
                    while let vv = v {
                        chain += " <- \(type(of: vv))\(NSStringFromRect(vv.frame))"
                        v = vv.superview
                    }
                    let stack = Thread.callStackSymbols.joined(separator: "\n")
                    print("LAYOUT-HUNT hot \(key) chain:\(chain)\n\(stack)")
                    Log.error("layouthunt", "hot \(key) chain:\(chain)")
                }
            }
            orig(view, sel, flag)
        }
        method_setImplementation(m, imp_implementationWithBlock(hook))
        Timer.scheduledTimer(withTimeInterval: 1.0, repeats: true) { _ in
            guard !counts.isEmpty else { return }
            let top = counts.sorted { $0.value > $1.value }.prefix(8)
                .map { "\($0.key)=\($0.value)" }.joined(separator: " ")
            print("LAYOUT-HUNT 1s: \(top)")
            Log.info("layouthunt", top)
            counts.removeAll()
            // A fresh stack per second: a steady-state invalidation loop
            // would otherwise hide behind the init-burst dump of its class.
            dumped.removeAll()
        }
        Log.info("layouthunt", "installed")
    }
}
