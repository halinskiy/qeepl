import AppKit

/// Background blur in four steps (0.4.50): Off, Light, Medium, Strong, the
/// looks I picked in 0.4.29. The 0.4.49 continuous frost is migrated.
/// Solid (0.4.200): an opaque canvas, the cheapest for the Mac.
/// A see-through window makes WindowServer blend what is behind it on every
/// frame, blur or no blur; an opaque one hides the apps behind (macOS stops
/// drawing them) and the canvas no longer passes clicks through.
enum CanvasBackgroundAppearance {
    static let key = "canvas.backgroundBlur"
    static let names = ["Off", "Light", "Medium", "Strong", "Solid"]
    static let solid = 4
    /// Black tint over the HUD material per level (Solid has no material).
    static let tints: [CGFloat] = [0, 0.12, 0.32, 0.55, 0]

    static func normalized(_ value: Double) -> Int {
        value.isFinite ? min(solid, max(0, Int(value.rounded()))) : 0
    }

    static func level(defaults: UserDefaults = .standard) -> Int {
        if let number = defaults.object(forKey: key) as? NSNumber {
            return normalized(number.doubleValue)
        }
        if let frost = defaults.object(forKey: "canvas.backgroundFrosting") as? NSNumber {
            let value = normalized(frost.doubleValue * 3)
            defaults.set(value, forKey: key)
            return value
        }
        return 0
    }

    static func setLevel(_ value: Double, defaults: UserDefaults = .standard) {
        defaults.set(normalized(value), forKey: key)
    }
}

/// HUD material behind the window plus a black tint. Never intercepts clicks
/// or gestures meant for the canvas or the backdrop below.
final class CanvasFrostView: NSVisualEffectView {
    private let tint = NSView()

    override init(frame: NSRect) {
        super.init(frame: frame)
        autoresizingMask = [.width, .height]
        blendingMode = .behindWindow
        material = .hudWindow
        state = .active
        // The tint is its own layer: the effect view manages its own.
        tint.frame = bounds
        tint.autoresizingMask = [.width, .height]
        tint.wantsLayer = true
        addSubview(tint)
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) is not supported") }
    override func hitTest(_ point: NSPoint) -> NSView? { nil }

    func setLevel(_ level: Int) {
        let i = min(3, max(0, level))   // Solid never gets a frost view
        isHidden = i == 0
        tint.layer?.backgroundColor = Palette.shade.withAlphaComponent(CanvasBackgroundAppearance.tints[i]).cgColor
    }
}
