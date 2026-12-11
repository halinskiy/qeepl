import AppKit

/// NSString ranges match NSTextField's attributed-string offsets, including emoji.
enum WindowTitleSearch {
    static func ranges(in title: String, query: String) -> [NSRange] {
        let needle = query.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !needle.isEmpty else { return [] }
        let text = title as NSString
        var remaining = NSRange(location: 0, length: text.length)
        var result: [NSRange] = []
        while remaining.length > 0 {
            let match = text.range(of: needle, options: [.caseInsensitive, .diacriticInsensitive], range: remaining)
            guard match.location != NSNotFound, match.length > 0 else { break }
            result.append(match)
            let end = NSMaxRange(match)
            remaining = NSRange(location: end, length: text.length - end)
        }
        return result
    }
}

final class WindowSearchView: NSVisualEffectView, NSSearchFieldDelegate {
    let field = NSSearchField()
    private let count = NSTextField(labelWithString: "")
    // Round buttons with hover and a motion of their own.
    let previous = IconButton(symbol: "chevron.up", label: L("Previous match"), motion: .up)
    let next = IconButton(symbol: "chevron.down", label: L("Next match"), motion: .down)
    let close = IconButton(symbol: IconButton.closeSymbol, label: L("Close search"), motion: .turn,
                           pointSize: IconButton.closePointSize)
    var onQuery: (() -> Void)?
    var onStep: ((Int) -> Void)?
    var onClose: (() -> Void)?
    var query: String {
        get { field.stringValue }
        set { field.stringValue = newValue }
    }

    override init(frame: NSRect) {
        super.init(frame: frame)
        material = .hudWindow
        blendingMode = .withinWindow
        state = .active
        wantsLayer = true
        layer?.cornerRadius = 12
        layer?.masksToBounds = true
        layer?.borderWidth = 1
        layer?.borderColor = Palette.ink.withAlphaComponent(0.14).cgColor
        isHidden = true
        field.placeholderString = L("Find window by title")
        field.font = .systemFont(ofSize: 13)
        field.delegate = self
        field.sendsSearchStringImmediately = true
        field.sendsWholeSearchString = false
        field.setAccessibilityLabel(L("Find window by title"))
        addSubview(field)
        count.font = .monospacedDigitSystemFont(ofSize: 11, weight: .regular)
        count.textColor = Palette.ink.withAlphaComponent(0.55)
        count.alignment = .right
        addSubview(count)
        previous.onClick = { [weak self] in self?.previousMatch() }
        next.onClick = { [weak self] in self?.nextMatch() }
        close.onClick = { [weak self] in self?.closeSearch() }
        for button in [previous, next, close] {
            button.tint = Palette.ink.withAlphaComponent(0.85)
            addSubview(button)
        }
    }
    required init?(coder: NSCoder) { fatalError("init(coder:) is not supported") }

    override func layout() {
        super.layout()
        field.frame = NSRect(x: 10, y: 10, width: max(80, bounds.width - 152), height: 24)
        count.frame = NSRect(x: bounds.width - 138, y: 14, width: 48, height: 16)
        previous.frame = NSRect(x: bounds.width - 88, y: 8, width: 28, height: 28)
        next.frame = NSRect(x: bounds.width - 62, y: 8, width: 28, height: 28)
        close.frame = NSRect(x: bounds.width - 36, y: 8, width: 28, height: 28)
    }
    func showCount(index: Int?, total: Int) {
        count.stringValue = query.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ? "" : "\(index.map { $0 + 1 } ?? 0)/\(total)"
        previous.isEnabled = total > 1
        next.isEnabled = total > 1
    }
    func controlTextDidChange(_ obj: Notification) {
        // Latin whatever the layout (0.4.92): titles are English. One
        // character in, one out, so the caret stays where it was.
        let typed = field.stringValue
        let latin = LatinKeys.latin(typed)
        if latin != typed, let editor = field.currentEditor() as? NSTextView, !editor.hasMarkedText() {
            let selection = editor.selectedRange()
            field.stringValue = latin
            if (latin as NSString).length == (typed as NSString).length { editor.setSelectedRange(selection) }
        }
        onQuery?()
    }
    func control(_ control: NSControl, textView: NSTextView, doCommandBy commandSelector: Selector) -> Bool {
        switch commandSelector {
        case #selector(NSResponder.insertNewline(_:)):
            onStep?(NSApp.currentEvent?.modifierFlags.contains(.shift) == true ? -1 : 1)
        case #selector(NSResponder.moveDown(_:)): onStep?(1)
        case #selector(NSResponder.moveUp(_:)): onStep?(-1)
        case #selector(NSResponder.cancelOperation(_:)): onClose?()
        default: return false
        }
        return true
    }
    private func previousMatch() { onStep?(-1) }
    private func nextMatch() { onStep?(1) }
    private func closeSearch() { onClose?() }
}
