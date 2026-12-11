import AppKit

/// Reserve canvas commands before WKWebView, PDF plug-ins or text views
/// handle key equivalents. The local keyDown monitor uses the same router.
final class CanvasAppWindow: NSWindow {
    /// A key nobody takes (Esc over the canvas, an arrow in a note at its
    /// end, a command with nothing to undo) passes in silence: AppKit's beep
    /// said nothing and came at random moments.
    override func noResponder(for eventSelector: Selector) {}

    override func performKeyEquivalent(with event: NSEvent) -> Bool {
        // Ctrl+Return goes to the focused terminal, not to macOS's
        // "show context menu" shortcut.
        if PaneTerminalView.isControlReturn(event), let term = firstResponder as? PaneTerminalView {
            term.keyDown(with: event)
            return true
        }
        if let canvas = contentViewController as? CanvasViewController,
           canvas.handleCanvasShortcut(event) { return true }
        return super.performKeyEquivalent(with: event)
    }
}
