import AppKit

/// Every framed canvas pane supplies its focus targets. Mouse interaction,
/// selection, geometry and lifecycle belong to CanvasWindowView/controller.
protocol CanvasPane: AnyObject {
    var focusTarget: NSView { get }
    var creationFocusTarget: NSView { get }
}

extension CanvasPane {
    var creationFocusTarget: NSView { focusTarget }
}

extension TerminalPane: CanvasPane {
    /// The preset picker while it is open in this new terminal (0.4.162).
    var focusTarget: NSView { openPresetPicker ?? terminal }

    var openPresetPicker: TerminalPresetPicker? {
        subviews.lazy.compactMap { $0 as? TerminalPresetPicker }.first { $0.isOpen }
    }
}

extension RemoteTerminalPane: CanvasPane {
    var focusTarget: NSView { terminal }
}

extension NotePane: CanvasPane {
    /// The new-note picker while it is open in this note (0.4.160).
    var focusTarget: NSView {
        subviews.lazy.compactMap { $0 as? NoteArchivePicker }.first { $0.isOpen }?.field ?? textView
    }
}
