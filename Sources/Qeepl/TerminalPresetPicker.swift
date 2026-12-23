import AppKit

/// The choice inside a new terminal (0.4.162): my three
/// Claudes and the plain shell, instead of looking for the right command in a
/// history full of other lines. Like the new-note picker: only people see it
/// (agents open terminals over IPC without it), arrows and Enter or a click
/// pick a card, 1…9 a preset at once. Esc, the Terminal card or typing
/// anything else leave the shell as it is; the terminal never closes. Focus
/// leaving it (the title bar pressed to move the window) keeps it open.
/// It takes the keys itself.
final class TerminalPresetPicker: BoardPicker {
    typealias Choice = TerminalPresetPickerModel.Choice

    /// The choice, and the key that ended it by typing (it goes on to the shell).
    var onChoose: ((Choice, NSEvent?) -> Void)?
    private(set) var model = TerminalPresetPickerModel(presets: [])
    /// Each preset's subscription: its card has that color.
    private(set) var kinds: [Subscription?] = []

    override var acceptsFirstResponder: Bool { isOpen }

    override init(frame: NSRect) {
        super.init(frame: frame)
        setAccessibilityRole(.list)
        setAccessibilityLabel(L("New terminal: preset"))
    }
    required init?(coder: NSCoder) { fatalError("init(coder:) is not supported") }

    func open(presets: [TerminalPreset], light: Bool, background: NSColor) {
        model = TerminalPresetPickerModel(presets: presets)
        kinds = presets.map { Subscription.kind(of: $0.command) }
        show(dark: !light, ground: background)
    }

    // MARK: Cards

    override var cardCount: Int { model.presets.count }
    override func card(_ index: Int) -> Card {
        let p = model.presets[index]
        return Card(lead: .dot(index < kinds.count ? kinds[index]?.color : nil), title: p.name, detail: Self.shown(p.command),
                    pill: index < 9 ? "\(index + 1)" : nil)
    }
    override var selection: Int { model.selection }
    override func select(row: Int) { model.select(row) }
    override func chooseSelected() { finish(model.choice()) }
    override var mainTitle: String { L("Terminal") }
    override var mainDetail: String? { L("plain shell") }
    override var mainKey: String { "esc" }
    override var tab: (name: String, count: String) { (L("Presets"), "\(model.presets.count)") }

    /// The command with the home folder as ~: the part that tells two
    /// Claudes apart stays in sight.
    static func shown(_ command: String, home: String = NSHomeDirectory()) -> String {
        command.replacingOccurrences(of: home + "/", with: "~/")
    }

    // MARK: Input

    func step(_ delta: Int) {
        model.step(delta)
        revealSelection()
    }

    func choose() { chooseSelected() }

    func finish(_ choice: Choice, typed: NSEvent? = nil) {
        guard isOpen else { return }
        isOpen = false
        isHidden = true
        onChoose?(choice, typed)
    }

    /// The key that would go to the shell had there been no picker. Handled:
    /// arrows, Tab, Enter, Esc, 1…9. Cmd shortcuts go on up the chain.
    @discardableResult
    func handleKey(keyCode: UInt16, characters: String?, modifiers: NSEvent.ModifierFlags,
                   event: NSEvent? = nil) -> Bool {
        guard isOpen else { return false }
        let flags = modifiers.intersection([.command, .control, .option, .shift])
        if flags.contains(.command) { return false }
        switch (keyCode, flags) {
        case (125, []): step(1)
        case (126, []): step(-1)
        case (48, []): step(1)
        case (48, [.shift]): step(-1)
        case (115, _): step(-model.rowCount)          // Home
        case (119, _): step(model.rowCount)           // End
        case (36, []), (76, []): choose()
        case (53, []): finish(.shell)
        default:
            if flags.isEmpty || flags == [.shift], let c = characters, c.count == 1, let d = Int(c),
               let pick = model.choice(digit: d) {
                finish(pick)
            } else {
                // Typing straight away: the shell it is, and the key goes there.
                finish(.shell, typed: event)
            }
        }
        return true
    }

    override func keyDown(with event: NSEvent) {
        if !handleKey(keyCode: event.keyCode, characters: event.characters, modifiers: event.modifierFlags,
                      event: event) {
            super.keyDown(with: event)
        }
    }
}
