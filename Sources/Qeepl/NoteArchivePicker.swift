import AppKit

/// What the picker shows and picks, kept apart from drawing so it is testable.
struct NotePickerModel {
    enum Choice: Equatable {
        /// A new note; a typed query becomes its first line.
        case blank(title: String?)
        case restore(ArchivedNote)
        case cancel
    }

    private(set) var all: [ArchivedNote]
    private(set) var query = ""
    private(set) var matches: [ArchivedNote]
    /// Row 0 is "New note", row i ≥ 1 is matches[i - 1].
    private(set) var selection = 0

    init(notes: [ArchivedNote]) {
        all = notes
        matches = notes
    }

    var rowCount: Int { matches.count + 1 }

    /// Typing jumps to the best match, so Enter restores what was searched
    /// for; with nothing typed (or nothing found) Enter makes a new note.
    mutating func setQuery(_ text: String) {
        query = text
        matches = NoteArchive.search(all, query: text)
        let typed = !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
        selection = typed && !matches.isEmpty ? 1 : 0
    }

    mutating func step(_ delta: Int) { select(selection + delta) }

    mutating func select(_ row: Int) { selection = min(max(0, row), rowCount - 1) }

    /// Enter picks the selected row; Cmd+Enter (`forceBlank`) a new note.
    func choice(forceBlank: Bool = false) -> Choice {
        if forceBlank || selection == 0 {
            let title = query.trimmingCharacters(in: .whitespacesAndNewlines)
            return .blank(title: title.isEmpty ? nil : title)
        }
        return .restore(matches[selection - 1])
    }
}

/// Option+Cmd+N, the New Note menu and "New Note Here" (0.4.93): start a
/// blank note or bring a closed one back from the archive, found by typing
/// its name. Only people see it: agents create notes over IPC without it.
/// The search field beside the tab keeps the keyboard throughout.
final class NoteArchivePicker: BoardPicker, NSTextFieldDelegate {
    typealias Choice = NotePickerModel.Choice

    let field = NSTextField()
    var onChoose: ((Choice) -> Void)?
    /// The new, still empty note the picker sits in.
    weak var host: CanvasWindowView?
    private(set) var model = NotePickerModel(notes: [])

    private static let fieldFont = NSFont.systemFont(ofSize: 16)

    override init(frame: NSRect) {
        super.init(frame: frame)
        field.isBordered = false
        field.drawsBackground = false
        field.focusRingType = .none
        field.font = Self.fieldFont
        field.cell?.usesSingleLineMode = true
        field.cell?.isScrollable = true
        field.cell?.wraps = false
        field.delegate = self
        field.setAccessibilityLabel(L("Search archive"))
        addSubview(field)
        setAccessibilityRole(.group)
        setAccessibilityLabel(L("New note or archive"))
    }
    required init?(coder: NSCoder) { fatalError("init(coder:) is not supported") }

    func open(notes: [ArchivedNote], dark: Bool, background: NSColor) {
        model = NotePickerModel(notes: notes)
        field.stringValue = ""
        show(dark: dark, ground: background)
        field.textColor = look.ink
        // A solid color: the field draws a see-through one brighter than the rest of the header.
        field.placeholderAttributedString = NSAttributedString(
            string: L("Search archive"), attributes: [.font: Self.fieldFont, .foregroundColor: Palette.mix(look.ink, over: background, 0.62)])
    }

    /// The field editor exists only once the field has focus.
    func didFocus() {
        (field.currentEditor() as? NSTextView)?.insertionPointColor = look.ink
    }

    /// The field stands against the right edge and grows to the left with
    /// what is typed, up to half of the header.
    override func layout() {
        super.layout()
        let empty = field.placeholderAttributedString?.size().width ?? 0
        let typed = NSAttributedString(string: field.stringValue, attributes: [.font: Self.fieldFont]).size().width
        let width = min(ceil(max(empty, typed)) + 8, bounds.width / 2 - Self.headerInset)
        let height = ceil(Self.fieldFont.ascender - Self.fieldFont.descender + Self.fieldFont.leading) + 2
        field.frame = NSRect(x: bounds.width - Self.headerInset - width, y: (Self.headerHeight - height) / 2 + 1, width: width, height: height)
        needsDisplay = true
    }

    override func draw(_ dirtyRect: NSRect) {
        super.draw(dirtyRect)
        Lucide.draw("search", in: NSRect(x: field.frame.minX - 8 - 16, y: Self.headerHeight / 2 - 8, width: 16, height: 16), lineWidth: 2.4, color: look.dim)
    }

    // MARK: Cards

    private var typed: String { model.query.trimmingCharacters(in: .whitespacesAndNewlines) }

    override var cardCount: Int { model.matches.count }
    override func card(_ index: Int) -> Card {
        let note = model.matches[index]
        // Closed on the other Mac (0.4.125): its name after the title.
        return Card(lead: .tasks(done: note.done, total: note.total), title: note.title,
                    found: WindowTitleSearch.ranges(in: note.title, query: model.query), note: note.host,
                    detail: NoteArchive.dayLabel(note.created), pill: note.total > 0 ? "\(note.done)/\(note.total)" : nil)
    }
    override var selection: Int { model.selection }
    override func select(row: Int) { model.select(row) }
    override func chooseSelected() { choose() }
    override var mainTitle: String { L("New note") }
    override var mainDetail: String? { typed.isEmpty ? nil : "\u{201C}\(typed)\u{201D}" }
    override var mainKey: String { "\u{2318}\u{21A9}" }
    override var tab: (name: String, count: String) {
        (L("Archive"), typed.isEmpty ? "\(model.all.count)" : L("%d of %d", model.matches.count, model.all.count))
    }
    override var emptyWords: String? { L("No notes found") }

    // MARK: Input

    func step(_ delta: Int) {
        model.step(delta)
        revealSelection()
    }

    func choose(forceBlank: Bool = false) { finish(model.choice(forceBlank: forceBlank)) }

    func finish(_ choice: Choice) {
        guard isOpen else { return }
        isOpen = false
        isHidden = true
        onChoose?(choice)
    }

    func setQuery(_ text: String) {
        model.setQuery(text)
        scrollToTop()
        needsLayout = true
        needsDisplay = true
    }

    /// The text cursor in the field.
    override func cursor(atWindowPoint point: NSPoint) -> NSCursor? {
        isOpen && field.frame.contains(convert(point, from: nil)) ? .iBeam : super.cursor(atWindowPoint: point)
    }

    override func takeKeyboard() {
        window?.makeFirstResponder(field)
        didFocus()
    }

    func controlTextDidChange(_ obj: Notification) { setQuery(field.stringValue) }

    /// Focus left the field: the picker stays (0.4.160). It used to drop the
    /// note, and pressing the note's title to move it took the focus too:
    /// My new note vanished under my hand (24.11). Only Esc, a choice
    /// or the note's red dot end it now; a press on the note gives the
    /// field its focus back.
    func controlTextDidEndEditing(_ obj: Notification) {}

    func control(_ control: NSControl, textView: NSTextView, doCommandBy commandSelector: Selector) -> Bool {
        let command = NSApp.currentEvent?.modifierFlags.contains(.command) == true
        switch commandSelector {
        case #selector(NSResponder.moveDown(_:)): step(1)
        case #selector(NSResponder.moveUp(_:)): step(-1)
        case #selector(NSResponder.pageDown(_:)), #selector(NSResponder.scrollPageDown(_:)): step(visibleRows)
        case #selector(NSResponder.pageUp(_:)), #selector(NSResponder.scrollPageUp(_:)): step(-visibleRows)
        case #selector(NSResponder.insertNewline(_:)): choose(forceBlank: command)
        case #selector(NSResponder.insertLineBreak(_:)),
             #selector(NSResponder.insertNewlineIgnoringFieldEditor(_:)): choose(forceBlank: true)
        case Selector(("noop:")):
            // Cmd+Return has no standard binding and arrives as noop:.
            guard command, NSApp.currentEvent?.keyCode == 36 || NSApp.currentEvent?.keyCode == 76 else { return false }
            choose(forceBlank: true)
        case #selector(NSResponder.cancelOperation(_:)): finish(.cancel)
        default: return false
        }
        return true
    }
}
