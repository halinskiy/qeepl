import AppKit

/// Decoded without NSEvent so routing can be tested without synthesizing
/// keyboard input. Only reserved canvas commands leave the content pane.
enum CanvasShortcut: Equatable {
    case close, closeAll, newTerminal, newNote, findWindow
    case zoomIn, zoomOut, actualSize, overview
    case terminalFont(TerminalFontChange)
    case cycle(Int), cycleFromCanvas(Int), enterWindow
    case undo, redo, reopenClosed

    static func resolve(keyCode: UInt16, modifiers: NSEvent.ModifierFlags,
                        onCanvas: Bool) -> CanvasShortcut? {
        let flags = modifiers.intersection([.command, .option, .control, .shift])
        switch (keyCode, flags) {
        case (3, [.command]): return .findWindow
        case (13, [.command]): return .close
        case (6, [.command]): return .undo
        case (6, [.command, .shift]): return .redo
        case (17, [.command, .shift]): return .reopenClosed
        case (13, [.command, .option]): return .closeAll
        case (45, [.command]), (17, [.command]): return .newTerminal
        case (45, [.command, .option]): return .newNote
        case (24, [.command, .option]), (24, [.command, .option, .shift]): return .terminalFont(.step(1))
        case (27, [.command, .option]): return .terminalFont(.step(-1))
        case (29, [.command, .option]): return .terminalFont(.size(TerminalPane.defaultFontSize))
        case (24, [.command]), (24, [.command, .shift]): return .zoomIn
        case (27, [.command]): return .zoomOut
        case (29, [.command]): return .actualSize
        case (25, [.command]): return .overview
        case (50, [.command]): return .cycle(1)
        case (50, [.command, .shift]): return .cycle(-1)
        case (48, [.control]): return .cycle(-1)
        case (48, [.control, .shift]): return .cycle(1)
        case (48, []) where onCanvas: return .cycleFromCanvas(1)
        case (48, [.shift]) where onCanvas: return .cycleFromCanvas(-1)
        case (36, []) where onCanvas: return .enterWindow
        default: return nil
        }
    }
}
