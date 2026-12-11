import AppKit

/// The hand over Qeepl's buttons while another app is in front (
/// no pointer over What's New, Restart to Update). The canvas is a clear
/// window over the desktop: the person clicks through it into other apps and
/// keeps hovering Qeepl's controls while Qeepl is not active, and macOS
/// ignores `NSCursor.set()` from an app in the background. WindowServer has a
/// per-connection switch for that, the one cursor and window utilities use;
/// it is private, so it is looked up at run time and skipped if it is gone.
enum BackgroundCursor {
    private typealias DefaultConnection = @convention(c) () -> Int32
    private typealias SetProperty = @convention(c) (Int32, Int32, CFString, CFTypeRef) -> Int32

    @discardableResult
    static func enable() -> Bool {
        let any = UnsafeMutableRawPointer(bitPattern: -2)   // RTLD_DEFAULT
        guard let c = dlsym(any, "_CGSDefaultConnection"), let s = dlsym(any, "CGSSetConnectionProperty") else {
            Log.warn("cursor", "background cursor switch not found")
            return false
        }
        let cid = unsafeBitCast(c, to: DefaultConnection.self)()
        let err = unsafeBitCast(s, to: SetProperty.self)(cid, cid, "SetsCursorInBackground" as CFString, kCFBooleanTrue)
        if err != 0 { Log.warn("cursor", "background cursor switch failed: \(err)") }
        return err == 0
    }
}
