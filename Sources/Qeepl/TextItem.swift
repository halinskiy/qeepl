import AppKit

/// The layer that keeps canvas text above every window. It spans the whole
/// world; empty areas pass clicks through to whatever is below.
final class TextLayerView: NSView {
    override var isFlipped: Bool { true }

    override func hitTest(_ point: NSPoint) -> NSView? {
        let v = super.hitTest(point)
        return v === self ? nil : v
    }
}

/// Free-standing text placed right on the canvas (tool T): no window chrome,
/// just type. Lives in the text layer, always above windows; drags around
/// with the mouse. A click selects it (outline; Delete removes it, Esc lets
/// go), a double click, Return or a second click edits. Empty text deletes
/// itself when editing ends.
final class CanvasTextItem: NSView, NSTextViewDelegate {
    let id: String
    let textView = NSTextView()
    var onChanged: (() -> Void)?
    var onFinished: ((CanvasTextItem) -> Void)?
    /// Editing ended for any reason (Esc, click elsewhere): the controller
    /// drops the text tool back to the cursor, Figma-style.
    var onEditEnded: (() -> Void)?

    static let fontSize: CGFloat = 28
    static func font() -> NSFont {
        NSFont(name: "Helvetica Neue", size: fontSize)
            ?? NSFont.systemFont(ofSize: fontSize)
    }
    private static let padding: CGFloat = 6

    var text: String { textView.string }

    /// Canvas text of the other Mac (0.4.140): never saved here, edits and
    /// moves go to that Mac.
    var isMirror = false

    /// Text changed elsewhere (the other Mac): no undo step, no callbacks.
    func setText(_ text: String) {
        guard text != textView.string else { return }
        textView.string = text
        fitToText()
    }

    /// Top-down, like the text layer: an NSTextView that grows keeps its top edge, and in a
    /// bottom-up view that pushed the text below the item (clipped under the outline).
    override var isFlipped: Bool { true }

    init(text: String, origin: NSPoint, id: String = UUID().uuidString) {
        self.id = id
        super.init(frame: NSRect(origin: origin, size: NSSize(width: 40, height: 40)))
        wantsLayer = true

        textView.drawsBackground = false
        textView.allowsUndo = true
        textView.isRichText = false
        textView.isAutomaticQuoteSubstitutionEnabled = false
        textView.isAutomaticDashSubstitutionEnabled = false
        textView.isAutomaticSpellingCorrectionEnabled = false
        textView.font = Self.font()
        textView.textContainerInset = .zero
        textView.isVerticallyResizable = true
        textView.isHorizontallyResizable = true
        textView.textContainer?.widthTracksTextView = false
        textView.textContainer?.size = NSSize(width: 100_000, height: 100_000)
        takeInk()
        textView.delegate = self
        textView.string = text
        textView.frame = NSRect(x: Self.padding, y: Self.padding, width: 10, height: 10)
        addSubview(textView)
        fitToText()
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) is not supported") }

    /// Light words on a dark canvas, dark ones on a light ground (Wallpaper).
    func takeInk() {
        let ink = Wallpaper.isLight ? Palette.lightInk : Theme.terminalForeground
        textView.textColor = ink
        textView.insertionPointColor = Wallpaper.isLight ? ink : Theme.accent
        textView.typingAttributes = [.font: Self.font(), .foregroundColor: ink]
    }

    /// Capped undo, same as notes: unlimited is the NSTextView default.
    private let itemUndoManager: UndoManager = {
        let m = UndoManager()
        m.levelsOfUndo = 200
        return m
    }()

    func undoManager(for view: NSTextView) -> UndoManager? { itemUndoManager }

    func beginEditing() {
        window?.makeFirstResponder(textView)
    }

    private func fitToText() {
        guard let lm = textView.layoutManager, let tc = textView.textContainer else { return }
        lm.ensureLayout(for: tc)
        var used = lm.usedRect(for: tc).size
        used.width = max(used.width, 12)
        used.height = max(used.height, Self.fontSize * 1.2)
        textView.frame = NSRect(origin: NSPoint(x: Self.padding, y: Self.padding), size: used)
        setFrameSize(NSSize(width: used.width + Self.padding * 2,
                            height: used.height + Self.padding * 2))
    }

    func textDidChange(_ notification: Notification) {
        fitToText()
        onChanged?()
    }

    func textDidEndEditing(_ notification: Notification) {
        if text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            onFinished?(self)
        } else {
            onChanged?()
        }
        onEditEnded?()
    }

    func textView(_ textView: NSTextView, doCommandBy selector: Selector) -> Bool {
        if selector == #selector(NSResponder.cancelOperation(_:)) {
            window?.makeFirstResponder(superview)
            return true
        }
        return false
    }

    // MARK: - Selection (click selects, Delete removes, double click edits)

    override var acceptsFirstResponder: Bool { true }

    private(set) var isSelected = false {
        didSet {
            guard isSelected != oldValue else { return }
            layer?.borderWidth = isSelected ? 1.5 : 0
            layer?.borderColor = Theme.accent.cgColor
            layer?.cornerRadius = 6
        }
    }

    override func becomeFirstResponder() -> Bool {
        isSelected = true
        return true
    }

    override func resignFirstResponder() -> Bool {
        isSelected = false
        return true
    }

    override func keyDown(with event: NSEvent) {
        switch event.keyCode {
        case 51, 117: // Delete, Forward Delete: the text goes
            isSelected = false
            onFinished?(self)
        case 36, 76: // Return, Enter: edit
            beginEditing()
        case 53: // Esc: let go
            window?.makeFirstResponder(superview)
        default:
            super.keyDown(with: event)
        }
    }

    // MARK: - Moving (drag when not editing; a click selects)

    private var dragGrab: NSPoint?
    private var dragged = false

    override func hitTest(_ point: NSPoint) -> NSView? {
        // While not editing, the whole item is a drag handle.
        if window?.firstResponder !== textView, let superview {
            let local = convert(point, from: superview)
            if bounds.contains(local) { return self }
        }
        return super.hitTest(point)
    }

    override func mouseDown(with event: NSEvent) {
        guard let superview else { return }
        let p = superview.convert(event.locationInWindow, from: nil)
        dragGrab = NSPoint(x: p.x - frame.minX, y: p.y - frame.minY)
        dragged = false
    }

    override func mouseDragged(with event: NSEvent) {
        guard let grab = dragGrab, let superview else { return }
        dragged = true
        let p = superview.convert(event.locationInWindow, from: nil)
        setFrameOrigin(NSPoint(x: (p.x - grab.x).rounded(), y: (p.y - grab.y).rounded()))
    }

    override func mouseUp(with event: NSEvent) {
        if dragGrab != nil, !dragged {
            if event.clickCount >= 2 || isSelected {
                beginEditing()
            } else {
                window?.makeFirstResponder(self)
            }
        } else if dragged {
            onChanged?()
        }
        dragGrab = nil
        dragged = false
    }
}
