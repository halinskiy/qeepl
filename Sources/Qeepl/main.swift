import AppKit
import PtyKeep

/// NSApplication that records the exception AppKit is about to die on.
/// macOS 26+ deliberately crashes the app on an NSException thrown inside
/// the display cycle (`_crashOnException:`); the system crash report keeps
/// the backtrace but drops the reason string, and the uncaught-exception
/// handler never fires because AppKit catches the exception itself. AppKit
/// funnels it through `reportException(_:)` first, so this override writes
/// name, reason and the throw-site stack into the telemetry crash sentinel —
/// the next launch ships it as part of the crash event.
final class QeeplApplication: NSApplication {
    override func sendEvent(_ event: NSEvent) {
        if MainActor.assumeIsolated({ (delegate as? AppDelegate)?.handleQuitHold(event) == true }) { return }
        MainActor.assumeIsolated { CanvasViewController.commitLensBefore(event) }
        // ⌘C over an open picture copies the picture, whoever has the keyboard.
        if MainActor.assumeIsolated({ ImageLightbox.takeKey(event) }) { return }
        super.sendEvent(event)
        MainActor.assumeIsolated { CanvasViewController.settleCursor(after: event) }
    }

    /// ⌘C and ⌘X in a field AppKit copies from itself: the same toast.
    override func sendAction(_ action: Selector, to target: Any?, from sender: Any?) -> Bool {
        guard action == #selector(NSText.copy(_:)) || action == #selector(NSText.cut(_:)) else {
            return super.sendAction(action, to: target, from: sender)
        }
        return MainActor.assumeIsolated { CopyTarget.watching(cut: action == #selector(NSText.cut(_:))) { super.sendAction(action, to: target, from: sender) } }
    }

    override func reportException(_ exception: NSException) {
        Telemetry.shared.noteException(exception)
        super.reportException(exception)
    }
}

// The terminal keeper is this same executable run by launchd: its shells get
// Qeepl's file permissions, yet no Qeepl process owns them (see PtyKeep).
if CommandLine.arguments.count > 1, CommandLine.arguments[1] == "pty-keeper" {
    PtyKeeperServer.runMain(arguments: Array(CommandLine.arguments.dropFirst(2)))
}

// A test copy's settings live in its own folder; this goes before anything
// reads one.
CopyDefaults.isolateIfTestCopy()
// One Qeepl per folder; a stray copy of the app hands over to /Applications.
OnlyOne.claimOrLeave()

// No AutoFill (contacts, passwords) in context menus or on text fields:
// nothing on the canvas is a form. AutoFillStripper backs this up.
UserDefaults.standard.register(defaults: ["NSAutoFillHeuristicControllerEnabled": false,
                                          "NSFullScreenMenuItemEverywhere": false])
let app = QeeplApplication.shared
LayoutLoopHunter.installIfRequested()
let delegate = AppDelegate()
app.delegate = delegate
app.setActivationPolicy(.regular)
app.run()
