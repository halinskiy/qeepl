import AppKit

/// Compact, continuously previewed menu control shared by appearance settings.
final class MenuSliderView: NSView {
    let slider: NSSlider
    private let label = NSTextField(labelWithString: "")
    private let titleLabel = NSTextField(labelWithString: "")
    private let currentValue: () -> Double
    private let step: Double
    private let format: (Double) -> String
    private let onChange: (Double) -> Void

    init(value: @escaping () -> Double, range: ClosedRange<Double>, step: Double,
         accessibilityLabel: String, title: String? = nil, format: @escaping (Double) -> String,
         onChange: @escaping (Double) -> Void) {
        currentValue = value
        self.step = step
        self.format = format
        self.onChange = onChange
        slider = NSSlider(value: value(), minValue: range.lowerBound,
                          maxValue: range.upperBound, target: nil, action: nil)
        // A titled row (View Settings, 0.4.51) puts its heading above the slider.
        super.init(frame: NSRect(x: 0, y: 0, width: 240, height: title == nil ? 44 : 62))
        if let title {
            titleLabel.stringValue = title
            titleLabel.font = .menuFont(ofSize: 0)
            titleLabel.textColor = .labelColor // color: data (a system menu takes the system's light or dark look)
            titleLabel.frame = NSRect(x: 14, y: 38, width: 212, height: 18)
            addSubview(titleLabel)
        }
        slider.frame = NSRect(x: 14, y: 10, width: 164, height: 24)
        slider.isContinuous = true
        // Few whole steps (blur levels) get notches the knob snaps to.
        let steps = (range.upperBound - range.lowerBound) / step
        if steps <= 8 {
            slider.numberOfTickMarks = Int(steps) + 1
            slider.allowsTickMarkValuesOnly = true
        }
        slider.target = self
        slider.action = #selector(changed)
        slider.setAccessibilityLabel(accessibilityLabel)
        label.frame = NSRect(x: 178, y: 14, width: 52, height: 16)
        label.font = .monospacedDigitSystemFont(ofSize: 12, weight: .regular)
        label.alignment = .right
        addSubview(slider)
        addSubview(label)
        refresh()
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) is not supported") }

    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        refresh()
    }

    func refresh() {
        slider.doubleValue = currentValue()
        label.stringValue = format(slider.doubleValue)
    }

    @objc private func changed() {
        let value = (slider.doubleValue / step).rounded() * step
        slider.doubleValue = min(slider.maxValue, max(slider.minValue, value))
        label.stringValue = format(slider.doubleValue)
        onChange(slider.doubleValue)
    }

    static func fontMenu(value: @escaping () -> Double,
                         onChange: @escaping (TerminalFontChange) -> Void) -> NSMenu {
        let menu = NSMenu(title: L("Font Size"))
        menu.autoenablesItems = false
        let item = NSMenuItem()
        item.view = MenuSliderView(value: value, range: 8...72, step: 1,
            accessibilityLabel: L("Terminal font size"),
            format: { "\(Int($0.rounded())) pt" },
            onChange: { onChange(.size(CGFloat($0))) })
        menu.addItem(item)
        return menu
    }
}
