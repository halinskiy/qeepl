import AppKit

/// The parts every page of the Settings panel is made of: rounded groups of
/// rows like System Settings, a row per setting with its control on the
/// right, and a chevron on a row that opens a page of its own.

final class FlippedView: NSView {
    override var isFlipped: Bool { true }
}

/// A rounded group of rows, like System Settings.
class SettingsGroupView: NSView {
    override var isFlipped: Bool { true }
    override init(frame: NSRect) {
        super.init(frame: frame)
        wantsLayer = true
        layer?.backgroundColor = Palette.ink.withAlphaComponent(0.06).cgColor
        layer?.cornerRadius = 10
        // A row's hover fill keeps the group's corners.
        layer?.masksToBounds = true
    }
    required init?(coder: NSCoder) { fatalError("not used") }

    func addSeparator(at y: CGFloat) {
        let line = NSView(frame: NSRect(x: 12, y: y, width: frame.width - 24, height: 1))
        line.wantsLayer = true
        line.layer?.backgroundColor = Palette.ink.withAlphaComponent(0.08).cgColor
        line.autoresizingMask = [.width]
        addSubview(line)
    }
}

/// One line: title (and a quiet detail) on the left, its control on the right.
/// A row that opens a page ends in a chevron and takes the click anywhere
/// but on its own button.
final class SettingsRow: NSView {
    let title: String
    let control: NSView
    private let titleLabel: NSTextField
    private let detailLabel: NSTextField?
    private let valueLabel: NSTextField?
    /// A status dot before the detail (green: a connected Mac).
    private let dot: NSView?
    /// The chevron of a row that opens a page.
    private var chevron: NSImageView?
    /// A view before the title (a theme's colors).
    var leading: NSView?
    static let inset: CGFloat = 14
    var refresh: () -> Void = {}
    private var actions: [ClosureTarget] = []
    private var tracking: NSTrackingArea?
    private(set) var hovered = false { didSet { if hovered != oldValue { restyle() } } }
    private var pressed = false { didSet { if pressed != oldValue { restyle() } } }
    /// A click anywhere on the row but its control (the bot opens its page).
    var onClick: (() -> Void)? {
        didSet {
            if onClick != nil { showsHandCursor() }
            updateTrackingAreas()
        }
    }

    override func hitTest(_ point: NSPoint) -> NSView? {
        guard onClick != nil, let inside = super.hitTest(point) else { return super.hitTest(point) }
        if let c = control as? NSControl, inside === c || inside.isDescendant(of: c) { return inside }
        return self
    }

    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        if let tracking { removeTrackingArea(tracking) }
        tracking = nil
        guard onClick != nil else { hovered = false; return }
        let area = NSTrackingArea(rect: .zero, options: [.mouseEnteredAndExited, .activeAlways, .inVisibleRect],
                                  owner: self, userInfo: nil)
        addTrackingArea(area)
        tracking = area
    }

    override func mouseEntered(with event: NSEvent) { if onClick != nil { hovered = true } }
    override func mouseExited(with event: NSEvent) { hovered = false; pressed = false }

    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { onClick != nil }

    override func mouseDown(with event: NSEvent) {
        guard onClick == nil else { pressed = true; return }
        super.mouseDown(with: event)
    }

    override func mouseUp(with event: NSEvent) {
        guard let onClick else { return super.mouseUp(with: event) }
        pressed = false
        if bounds.contains(convert(event.locationInWindow, from: nil)) { onClick() }
    }

    private func restyle() {
        wantsLayer = true
        layer?.backgroundColor = Palette.ink.withAlphaComponent(pressed ? 0.09 : hovered ? 0.05 : 0).cgColor
    }

    override var isFlipped: Bool { true }
    var height: CGFloat { control is NSSlider ? 66 : leading is LoadingThumb ? 56 : detailLabel == nil ? 44 : 56 }

    private init(_ title: String, detail: String?, control: NSView, value: NSTextField? = nil, dot: NSColor? = nil) {
        self.title = title
        self.control = control
        titleLabel = NSTextField(labelWithString: title)
        titleLabel.font = .systemFont(ofSize: 13)
        titleLabel.textColor = Palette.ink.withAlphaComponent(0.85)
        titleLabel.lineBreakMode = .byTruncatingTail
        detailLabel = detail.map {
            let l = NSTextField(labelWithString: $0)
            l.font = .systemFont(ofSize: 11)
            l.textColor = Palette.ink.withAlphaComponent(0.55)
            l.lineBreakMode = .byTruncatingTail
            return l
        }
        valueLabel = value
        self.dot = dot.map { color in
            let v = NSView()
            v.wantsLayer = true
            v.layer?.backgroundColor = color.cgColor
            v.layer?.cornerRadius = 3.5
            return v
        }
        super.init(frame: .zero)
        addSubview(titleLabel)
        if let detailLabel { addSubview(detailLabel) }
        if let d = self.dot { addSubview(d) }
        if let value { addSubview(value) }
        addSubview(control)
        setAccessibilityElement(false)
    }
    required init?(coder: NSCoder) { fatalError("not used") }

    /// A chevron at the end: this row opens a page.
    @discardableResult
    func opensPage(_ action: @escaping () -> Void) -> SettingsRow {
        if chevron == nil {
            let v = NSImageView(image: Self.chevronImage ?? NSImage())
            addSubview(v)
            chevron = v
        }
        onClick = action
        setAccessibilityElement(true)
        setAccessibilityRole(.button)
        setAccessibilityLabel(title)
        return self
    }

    static let chevronImage = Lucide.image("chevron-right", size: 14, lineWidth: 2.2,
                                           color: Palette.ink.withAlphaComponent(0.35))

    override func layout() {
        super.layout()
        let h = bounds.height, w = bounds.width, x = Self.inset
        var right = w - x
        if let chevron {
            chevron.frame = NSRect(x: w - 10 - 14, y: ((h - 14) / 2).rounded(), width: 14, height: 14)
            right = chevron.frame.minX - 6
        }
        if let slider = control as? NSSlider {
            // In the panel's width a slider has the line under its title.
            let vw: CGFloat = 90
            titleLabel.frame = NSRect(x: x, y: 12, width: right - x - vw - 8, height: 17)
            valueLabel?.frame = NSRect(x: right - vw, y: 12, width: vw, height: 17)
            slider.sizeToFit()
            slider.frame = NSRect(x: x - 2, y: 36, width: right - x + 4, height: slider.frame.height)
            return
        }
        (control as? NSControl)?.sizeToFit()
        let cw = control.frame.width
        let ch = control.frame.height
        control.frame = NSRect(x: right - cw, y: ((h - ch) / 2).rounded(), width: cw, height: ch)
        if cw > 0 { right = control.frame.minX - 12 }
        if let detailLabel {
            titleLabel.frame = NSRect(x: x, y: 10, width: right - x, height: 17)
            let dx = x + (dot == nil ? 0 : 12)
            detailLabel.frame = NSRect(x: dx, y: 29, width: right - dx, height: 15)
            if let dot {
                let d: CGFloat = 7
                dot.frame = NSRect(x: x, y: Self.inkMiddle(of: detailLabel) - d / 2, width: d, height: d)
            }
        } else if let leading {
            leading.frame.origin = NSPoint(x: x, y: ((h - leading.frame.height) / 2).rounded())
            let tx = x + leading.frame.width + 10
            titleLabel.frame = NSRect(x: tx, y: ((h - 17) / 2).rounded(), width: right - tx, height: 17)
        } else {
            titleLabel.frame = NSRect(x: x, y: ((h - 17) / 2).rounded(), width: right - x, height: 17)
        }
    }

    /// Where the eye finds the middle of a label's words: halfway between
    /// its baseline and its capital letters, in its superview's coordinates.
    static func inkMiddle(of label: NSTextField) -> CGFloat {
        let font = label.font ?? .systemFont(ofSize: 11)
        let text = label.cell?.titleRect(forBounds: label.bounds) ?? label.bounds
        let lineTop = label.isFlipped ? text.minY : label.bounds.height - text.maxY
        let baseline = label.frame.minY + lineTop + font.ascender
        return baseline - font.capHeight / 2
    }

    // MARK: Kinds

    static func toggle(_ title: String, detail: String? = nil,
                       get: @escaping () -> Bool, set: @escaping (Bool) -> Void) -> SettingsRow {
        let s = AccentSwitch()
        let row = SettingsRow(title, detail: detail, control: s)
        let t = ClosureTarget { set(s.state == .on) }
        s.target = t
        s.action = #selector(ClosureTarget.fire)
        row.actions = [t]
        s.setAccessibilityLabel(title)
        row.refresh = { s.state = get() ? .on : .off }
        return row
    }

    static func segmented(_ title: String, detail: String? = nil, choices: [String],
                          get: @escaping () -> Int, set: @escaping (Int) -> Void) -> SettingsRow {
        let seg = ChoiceControl(labels: choices)
        let row = SettingsRow(title, detail: detail, control: seg)
        let t = ClosureTarget { set(seg.selectedSegment) }
        seg.target = t
        seg.action = #selector(ClosureTarget.fire)
        row.actions = [t]
        seg.setAccessibilityLabel(title)
        row.refresh = { seg.selectedSegment = get() }
        return row
    }

    static func slider(_ title: String, range: ClosedRange<Double>, step: Double,
                       format: @escaping (Double) -> String,
                       get: @escaping () -> Double, set: @escaping (Double) -> Void) -> SettingsRow {
        let slider = NSSlider(value: get(), minValue: range.lowerBound, maxValue: range.upperBound, target: nil, action: nil)
        slider.controlSize = .small
        slider.isContinuous = true
        let value = NSTextField(labelWithString: "")
        value.font = .monospacedDigitSystemFont(ofSize: 12, weight: .regular)
        value.textColor = Palette.ink.withAlphaComponent(0.55)
        value.alignment = .right
        let row = SettingsRow(title, detail: nil, control: slider, value: value)
        let t = ClosureTarget {
            let v = (slider.doubleValue / step).rounded() * step
            value.stringValue = format(v)
            set(v)
        }
        slider.target = t
        slider.action = #selector(ClosureTarget.fire)
        row.actions = [t]
        slider.setAccessibilityLabel(title)
        row.refresh = {
            let v = get()
            slider.doubleValue = v
            value.stringValue = format(v)
        }
        return row
    }

    static func button(_ title: String, detail: String? = nil, dot: NSColor? = nil,
                       title buttonTitle: String, action: @escaping () -> Void) -> SettingsRow {
        SettingsRow(title, detail: detail, control: PressButton(buttonTitle, action: action), dot: dot)
    }

    /// A row that only opens a page: a quiet value or the green check of
    /// something set up before its chevron.
    static func page(_ title: String, detail: String? = nil, dot: NSColor? = nil, value: String? = nil,
                     check: Bool = false, theme: ColorTheme? = nil, wallpaper: Wallpaper? = nil,
                     loading: LoadingScreen? = nil, action: @escaping () -> Void) -> SettingsRow {
        let row = SettingsRow(title, detail: detail, control: TrailingView(value: value, check: check, theme: theme, wallpaper: wallpaper, loading: loading), dot: dot)
        row.opensPage(action)
        return row
    }

    /// A color theme to pick: its two colors before the name, the check on the one in use.
    static func theme(_ theme: ColorTheme, chosen: Bool, action: @escaping () -> Void) -> SettingsRow {
        let row = SettingsRow(theme.name, detail: nil, control: TrailingView(value: nil, check: chosen))
        row.leading = ThemePairView(theme)
        row.addSubview(row.leading!)
        row.onClick = action
        row.setAccessibilityElement(true)
        row.setAccessibilityRole(.button)
        row.setAccessibilityLabel(theme.name)
        return row
    }

    /// A loading screen to pick: its picture before the name, the check on the one in use.
    static func loading(_ style: LoadingScreen, chosen: Bool, action: @escaping () -> Void) -> SettingsRow {
        let row = SettingsRow(style.name, detail: nil, control: TrailingView(value: nil, check: chosen))
        row.leading = LoadingThumb(style, chosen: chosen)
        row.addSubview(row.leading!)
        row.onClick = action
        row.setAccessibilityElement(true)
        row.setAccessibilityRole(.button)
        row.setAccessibilityLabel(style.name)
        return row
    }

    /// A step of a setup: done (the green check), under way (the spinner
    /// and its words) or what it holds (a quiet value). Nothing to press.
    static func status(_ title: String, detail: String? = nil, value: String? = nil,
                       check: Bool = false, spinning: Bool = false) -> SettingsRow {
        SettingsRow(title, detail: detail, control: TrailingView(value: value, check: check, spinning: spinning))
    }

    /// A value to read, nothing to press.
    static func value(_ title: String, value: String) -> SettingsRow {
        SettingsRow(title, detail: nil, control: TrailingView(value: value, check: false))
    }

    /// Something that cannot be undone, in red; the whole row is the button.
    static func danger(_ title: String, detail: String? = nil, action: @escaping () -> Void) -> SettingsRow {
        let row = SettingsRow(title, detail: detail, control: NSView())
        row.titleLabel.textColor = Palette.error.dark
        row.onClick = action
        row.setAccessibilityElement(true)
        row.setAccessibilityRole(.button)
        row.setAccessibilityLabel(title)
        return row
    }

    /// A shortcut: its keys on the right as keycaps.
    static func keys(_ title: String, detail: String? = nil, _ keys: [String]) -> SettingsRow {
        SettingsRow(title, detail: detail, control: TrailingView(keys: keys))
    }

    /// Set up and working: a green circle with a check (29.11).
    static let checkImage = NSImage(size: NSSize(width: 22, height: 22), flipped: false) { rect in
        Palette.success.dark.setFill()
        NSBezierPath(ovalIn: rect.insetBy(dx: 1, dy: 1)).fill()
        let check = NSBezierPath()
        check.move(to: NSPoint(x: 6.5, y: 11.5))
        check.line(to: NSPoint(x: 9.5, y: 8.2))
        check.line(to: NSPoint(x: 15.5, y: 14.5))
        check.lineWidth = 2.2
        check.lineCapStyle = .round
        check.lineJoinStyle = .round
        Palette.gray(0.08).setStroke()
        check.stroke()
        return true
    }

    /// Something Qeepl Pro opens, on Free: quiet words and a lock; a click
    /// opens the Pro page.
    static func locked(_ title: String, detail: String? = nil, action: @escaping () -> Void) -> SettingsRow {
        // A plain view, not an NSImageView: the row sizes controls to fit,
        // and an image view fits to nothing.
        let lock = NSView(frame: NSRect(x: 0, y: 0, width: 14, height: 14))
        let glyph = NSImageView(frame: lock.bounds)
        glyph.image = lockImage
        lock.addSubview(glyph)
        let row = SettingsRow(title, detail: detail, control: lock)
        row.titleLabel.textColor = Palette.ink.withAlphaComponent(0.25)
        row.onClick = action
        row.setAccessibilityElement(true)
        row.setAccessibilityRole(.button)
        row.setAccessibilityLabel(L("%@, Qeepl Pro", title))
        row.isLocked = true
        return row
    }
    private(set) var isLocked = false
    static let lockImage = Lucide.image("lock", size: 14, lineWidth: 2, color: Palette.ink.withAlphaComponent(0.4))

    static func note(_ title: String, detail: String? = nil) -> SettingsRow {
        let row = SettingsRow(title, detail: detail, control: NSView())
        row.titleLabel.textColor = Palette.ink.withAlphaComponent(0.55)
        return row
    }
}

/// What a row shows before its chevron or alone on the right: a quiet value,
/// the green check, or keycaps. It sizes itself; clicks go to the row.
final class TrailingView: NSView {
    override var isFlipped: Bool { true }
    private var parts: [NSView] = []
    private static let gap: CGFloat = 8

    init(value: String?, check: Bool, theme: ColorTheme? = nil, wallpaper: Wallpaper? = nil, loading: LoadingScreen? = nil,
         spinning: Bool = false) {
        super.init(frame: .zero)
        if spinning {
            // Something under way: the small spinner of macOS before its words.
            let spinner = NSProgressIndicator(frame: NSRect(x: 0, y: 0, width: 16, height: 16))
            spinner.style = .spinning
            spinner.controlSize = .small
            spinner.isDisplayedWhenStopped = false
            spinner.startAnimation(nil)
            parts.append(spinner)
        }
        if let theme { parts.append(ThemePairView(theme)) }
        if let wallpaper { parts.append(WallpaperThumbView(wallpaper)) }
        if let loading { parts.append(LoadingThumb(loading, chosen: true, size: NSSize(width: 34, height: 22))) }
        if let value {
            let l = NSTextField(labelWithString: value)
            l.font = .systemFont(ofSize: 13)
            l.textColor = Palette.ink.withAlphaComponent(0.55)
            l.sizeToFit()
            parts.append(l)
        }
        if check {
            let v = NSImageView(image: SettingsRow.checkImage)
            v.frame.size = NSSize(width: 22, height: 22)
            v.setAccessibilityLabel(L("Set up"))
            parts.append(v)
        }
        arrange()
    }

    init(keys: [String]) {
        super.init(frame: .zero)
        for k in keys {
            let l = NSTextField(labelWithString: k)
            l.font = .systemFont(ofSize: 12)
            l.textColor = Palette.ink.withAlphaComponent(0.7)
            l.alignment = .center
            l.sizeToFit()
            let cap = FlippedView(frame: NSRect(x: 0, y: 0, width: max(24, ceil(l.frame.width) + 12), height: 20))
            cap.wantsLayer = true
            cap.layer?.backgroundColor = Palette.ink.withAlphaComponent(0.08).cgColor
            cap.layer?.cornerRadius = 5
            l.frame = NSRect(x: 0, y: ((20 - l.frame.height) / 2).rounded(), width: cap.frame.width, height: l.frame.height)
            cap.addSubview(l)
            parts.append(cap)
        }
        arrange()
    }

    required init?(coder: NSCoder) { fatalError("not used") }

    private func arrange() {
        let h = parts.map(\.frame.height).max() ?? 0
        var x: CGFloat = 0
        for (i, p) in parts.enumerated() {
            if i > 0 { x += parts[i - 1] is NSTextField || parts[i - 1] is NSProgressIndicator || parts[i - 1] is ThemePairView || parts[i - 1] is WallpaperThumbView || parts[i - 1] is LoadingThumb ? Self.gap : 4 }
            p.frame.origin = NSPoint(x: x, y: ((h - p.frame.height) / 2).rounded())
            addSubview(p)
            x += p.frame.width
        }
        frame.size = NSSize(width: x, height: h)
    }

    override func hitTest(_ point: NSPoint) -> NSView? { nil }
}

/// Target/action for a closure.
final class ClosureTarget: NSObject {
    let body: () -> Void
    init(_ body: @escaping () -> Void) { self.body = body }
    @objc func fire() { body() }
}

/// Every button of Settings, in rows and on pages: one look, the grey push button.
final class PressButton: NSButton {
    private var press: () -> Void = {}

    convenience init(_ title: String, action: @escaping () -> Void) {
        self.init(frame: .zero)
        showsHandCursor(when: { [weak self] in self?.isEnabled ?? false })
        self.title = title
        bezelStyle = .rounded
        controlSize = .regular
        press = action
        target = self
        self.action = #selector(fire)
        sizeToFit()
    }

    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }

    @objc private func fire() { press() }
}

/// A text field of a page that reports each change and its end.
final class SettingsField: NSTextField, NSTextFieldDelegate {
    var onChange: ((String) -> Void)?
    var onEnd: ((String) -> Void)?
    /// Return in the field.
    var onEnter: ((String) -> Void)?

    convenience init(text: String, placeholder: String, monospaced: Bool = false) {
        self.init(frame: .zero)
        cell = SettingsFieldCell(textCell: text)
        FieldLook.setUp(self, placeholder: placeholder,
                        font: monospaced ? .monospacedSystemFont(ofSize: 12, weight: .regular) : .systemFont(ofSize: 13))
        delegate = self
    }

    override func becomeFirstResponder() -> Bool {
        defer { needsDisplay = true }
        return super.becomeFirstResponder()
    }

    override func textDidEndEditing(_ notification: Notification) {
        super.textDidEndEditing(notification)
        needsDisplay = true
    }

    func controlTextDidChange(_ obj: Notification) { onChange?(stringValue) }
    func controlTextDidEndEditing(_ obj: Notification) {
        onEnd?(stringValue)
        if (obj.userInfo?["NSTextMovement"] as? Int) == NSTextMovement.return.rawValue { onEnter?(stringValue) }
    }
}

/// A field for a secret (the bot's token), the same look as the others.
final class SettingsSecureField: NSSecureTextField {
    convenience init(placeholder: String) {
        self.init(frame: .zero)
        cell = SettingsSecureFieldCell(textCell: "")
        FieldLook.setUp(self, placeholder: placeholder, font: .systemFont(ofSize: 13))
    }

    override func becomeFirstResponder() -> Bool {
        defer { needsDisplay = true }
        return super.becomeFirstResponder()
    }

    override func textDidEndEditing(_ notification: Notification) {
        super.textDidEndEditing(notification)
        needsDisplay = true
    }
}

/// How every field of Settings looks. I draw it myself: AppKit's rounded
/// field drew its fill at 18 in a cached picture of the page and at 48 on the
/// screen, so a picture could not show what the screen does, and the command
/// field could not match it. The fill and edge are the ones AppKit's field has
/// on the card on the screen; the focus ring lies inside the edge.
enum FieldLook {
    static let radius: CGFloat = 6
    /// From the field's edge to its first letter.
    static let textInset: CGFloat = 8
    static let height: CGFloat = 26
    static let fill = Palette.ink.withAlphaComponent(0.05)
    static let edge = Palette.ink.withAlphaComponent(0.12)

    static func draw(in rect: NSRect, editing: Bool) {
        let shape = NSBezierPath(roundedRect: rect.insetBy(dx: 0.5, dy: 0.5), xRadius: radius, yRadius: radius)
        fill.setFill()
        shape.fill()
        if editing {
            let ring = NSBezierPath(roundedRect: rect.insetBy(dx: 1.5, dy: 1.5), xRadius: radius - 1, yRadius: radius - 1)
            ring.lineWidth = 3
            NSColor.keyboardFocusIndicatorColor.setStroke() // color: data (the person's macOS accent, like the switch)
            ring.stroke()
        } else {
            shape.lineWidth = 1
            edge.setStroke()
            shape.stroke()
        }
    }

    /// The line a one-line cell writes in: a text field cell puts 2 pt of its
    /// own before the first letter.
    static func lineRect(in rect: NSRect, font: NSFont?) -> NSRect {
        let line = NSLayoutManager().defaultLineHeight(for: font ?? .systemFont(ofSize: 13))
        let x = textInset - 2
        return NSRect(x: rect.minX + x, y: rect.midY - line / 2, width: max(0, rect.width - 2 * x), height: line)
    }

    static func setUp(_ field: NSTextField, placeholder: String, font: NSFont) {
        field.isBezeled = false
        field.isBordered = false
        field.drawsBackground = false
        field.focusRingType = .none
        field.isEditable = true
        field.isSelectable = true
        field.font = font
        field.placeholderString = placeholder
        field.usesSingleLineMode = true
        field.lineBreakMode = .byClipping
        field.cell?.isScrollable = true
        field.cell?.wraps = false
    }

    static func isEditing(_ view: NSView) -> Bool { (view as? NSControl)?.currentEditor() != nil }
}

final class SettingsFieldCell: NSTextFieldCell {
    override func draw(withFrame cellFrame: NSRect, in controlView: NSView) {
        FieldLook.draw(in: cellFrame, editing: FieldLook.isEditing(controlView))
        drawInterior(withFrame: cellFrame, in: controlView)
    }
    override func titleRect(forBounds rect: NSRect) -> NSRect { FieldLook.lineRect(in: rect, font: font) }
    override func drawInterior(withFrame cellFrame: NSRect, in controlView: NSView) {
        super.drawInterior(withFrame: titleRect(forBounds: cellFrame), in: controlView)
    }
    override func edit(withFrame rect: NSRect, in controlView: NSView, editor textObj: NSText, delegate: Any?, event: NSEvent?) {
        super.edit(withFrame: titleRect(forBounds: rect), in: controlView, editor: textObj, delegate: delegate, event: event)
    }
    override func select(withFrame rect: NSRect, in controlView: NSView, editor textObj: NSText, delegate: Any?,
                         start selStart: Int, length selLength: Int) {
        super.select(withFrame: titleRect(forBounds: rect), in: controlView, editor: textObj, delegate: delegate,
                     start: selStart, length: selLength)
    }
    override func cellSize(forBounds rect: NSRect) -> NSSize {
        NSSize(width: super.cellSize(forBounds: rect).width + 2 * FieldLook.textInset, height: FieldLook.height)
    }
}

final class SettingsSecureFieldCell: NSSecureTextFieldCell {
    override func draw(withFrame cellFrame: NSRect, in controlView: NSView) {
        FieldLook.draw(in: cellFrame, editing: FieldLook.isEditing(controlView))
        drawInterior(withFrame: cellFrame, in: controlView)
    }
    override func titleRect(forBounds rect: NSRect) -> NSRect { FieldLook.lineRect(in: rect, font: font) }
    override func drawInterior(withFrame cellFrame: NSRect, in controlView: NSView) {
        super.drawInterior(withFrame: titleRect(forBounds: cellFrame), in: controlView)
    }
    override func edit(withFrame rect: NSRect, in controlView: NSView, editor textObj: NSText, delegate: Any?, event: NSEvent?) {
        super.edit(withFrame: titleRect(forBounds: rect), in: controlView, editor: textObj, delegate: delegate, event: event)
    }
    override func select(withFrame rect: NSRect, in controlView: NSView, editor textObj: NSText, delegate: Any?,
                         start selStart: Int, length selLength: Int) {
        super.select(withFrame: titleRect(forBounds: rect), in: controlView, editor: textObj, delegate: delegate,
                     start: selStart, length: selLength)
    }
    override func cellSize(forBounds rect: NSRect) -> NSSize {
        NSSize(width: super.cellSize(forBounds: rect).width + 2 * FieldLook.textInset, height: FieldLook.height)
    }
}

/// A shell command several lines high. Its lines break only after a space or
/// a slash, never inside a word (an NSTextField wraps "claude" into "claud"
/// and "e"): a TextKit 1 text view whose layout manager refuses other breaks.
/// It looks like the one-line fields (`FieldLook`).
final class CommandField: NSView, NSTextViewDelegate, NSLayoutManagerDelegate {
    let textView: NSTextView
    private let scroll = NSScrollView()
    var onChange: ((String) -> Void)?
    var onEnd: ((String) -> Void)?
    static let inset = NSSize(width: FieldLook.textInset, height: 6)
    private var editing = false { didSet { needsDisplay = true } }

    var stringValue: String {
        get { textView.string }
        set { textView.string = newValue }
    }

    init(text: String, placeholder: String) {
        let storage = NSTextStorage()
        let layout = NSLayoutManager()
        let container = NSTextContainer(size: NSSize(width: 100, height: CGFloat.greatestFiniteMagnitude))
        container.widthTracksTextView = true
        container.lineFragmentPadding = 0
        layout.addTextContainer(container)
        storage.addLayoutManager(layout)
        textView = NSTextView(frame: .zero, textContainer: container)
        super.init(frame: .zero)
        layout.delegate = self
        let font = NSFont.monospacedSystemFont(ofSize: 12, weight: .regular)
        textView.font = font
        textView.textColor = Palette.ink.withAlphaComponent(0.85)
        textView.typingAttributes = [.font: font, .foregroundColor: Palette.ink.withAlphaComponent(0.85)]
        textView.drawsBackground = false
        textView.isRichText = false
        textView.allowsUndo = true
        textView.isAutomaticQuoteSubstitutionEnabled = false
        textView.isAutomaticDashSubstitutionEnabled = false
        textView.isAutomaticTextReplacementEnabled = false
        textView.isAutomaticSpellingCorrectionEnabled = false
        textView.isContinuousSpellCheckingEnabled = false
        textView.textContainerInset = Self.inset
        textView.isVerticallyResizable = true
        textView.isHorizontallyResizable = false
        textView.autoresizingMask = [.width]
        textView.string = text
        textView.delegate = self
        textView.setValue(NSAttributedString(string: placeholder, attributes: [
            .font: font, .foregroundColor: Palette.ink.withAlphaComponent(0.25),
        ]), forKey: "placeholderAttributedString")
        scroll.drawsBackground = false
        scroll.hasVerticalScroller = false
        scroll.documentView = textView
        addSubview(scroll)
    }

    required init?(coder: NSCoder) { fatalError("not used") }

    override var isFlipped: Bool { true }

    override func layout() {
        super.layout()
        scroll.frame = bounds
        textView.frame = NSRect(x: 0, y: 0, width: scroll.contentSize.width, height: max(textView.frame.height, bounds.height))
        textView.minSize = NSSize(width: 0, height: bounds.height)
        textView.maxSize = NSSize(width: scroll.contentSize.width, height: .greatestFiniteMagnitude)
    }

    override func draw(_ dirtyRect: NSRect) {
        FieldLook.draw(in: bounds, editing: editing)
    }

    /// A click anywhere on it, its edge included, types in it.
    override func mouseDown(with event: NSEvent) { window?.makeFirstResponder(textView) }

    // MARK: Breaking lines

    func layoutManager(_ layoutManager: NSLayoutManager, shouldBreakLineByWordBeforeCharacterAt charIndex: Int) -> Bool {
        Self.breaks(before: charIndex, in: layoutManager.textStorage?.string ?? "")
    }

    /// A line may start at `index` only right after a space or a slash.
    static func breaks(before index: Int, in text: String) -> Bool {
        let s = text as NSString
        guard index > 0, index <= s.length else { return true }
        let c = s.character(at: index - 1)
        return c == 0x20 || c == 0x2F
    }

    /// The lines as laid out now, for tests.
    var shownLines: [String] {
        guard let layout = textView.layoutManager, let container = textView.textContainer else { return [] }
        layout.ensureLayout(for: container)
        var out: [String] = []
        let text = textView.string as NSString
        layout.enumerateLineFragments(forGlyphRange: NSRange(location: 0, length: layout.numberOfGlyphs)) { _, _, _, glyphs, _ in
            out.append(text.substring(with: layout.characterRange(forGlyphRange: glyphs, actualGlyphRange: nil)))
        }
        return out
    }

    // MARK: Typing

    func textDidBeginEditing(_ notification: Notification) { editing = true }
    func textDidChange(_ notification: Notification) { onChange?(textView.string) }
    func textDidEndEditing(_ notification: Notification) {
        editing = false
        onEnd?(textView.string)
    }

    /// Return ends the command (one line for the shell), Tab goes on.
    func textView(_ textView: NSTextView, doCommandBy selector: Selector) -> Bool {
        switch selector {
        case #selector(NSResponder.insertNewline(_:)), #selector(NSResponder.cancelOperation(_:)):
            window?.makeFirstResponder(enclosingPanel ?? superview)
            return true
        case #selector(NSResponder.insertTab(_:)):
            window?.selectNextKeyView(nil)
            return true
        case #selector(NSResponder.insertBacktab(_:)):
            window?.selectPreviousKeyView(nil)
            return true
        default:
            return false
        }
    }

    private var enclosingPanel: NSView? {
        var v = superview
        while let view = v, !(view is SettingsPanel) { v = view.superview }
        return v
    }

    override func becomeFirstResponder() -> Bool { window?.makeFirstResponder(textView) ?? false }
}

/// A theme's primary and secondary as two overlapping circles. Drawn, not layers: Settings pages
/// are pictured with cacheDisplay, which leaves sublayers out.
final class ThemePairView: NSView {
    private let colors: [NSColor]
    init(_ theme: ColorTheme) {
        colors = [theme.primary.dark, theme.secondary.dark]
        super.init(frame: NSRect(x: 0, y: 0, width: 24, height: 14))
    }
    required init?(coder: NSCoder) { fatalError("not used") }
    override func draw(_ dirtyRect: NSRect) {
        for (i, c) in colors.enumerated() {
            c.setFill()
            NSBezierPath(ovalIn: NSRect(x: CGFloat(i) * 10, y: 0, width: 14, height: 14)).fill()
        }
    }
    override func hitTest(_ point: NSPoint) -> NSView? { nil }
}
