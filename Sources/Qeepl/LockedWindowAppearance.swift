import AppKit

enum LockedWindowAppearance {
    static let key = "LockedWindowOpacity"
    static func opacity(defaults: UserDefaults = .standard) -> CGFloat {
        guard let number = defaults.object(forKey: key) as? NSNumber else { return 0.3 }
        return normalized(number.doubleValue)
    }
    private static func normalized(_ value: Double) -> CGFloat {
        value.isFinite ? CGFloat(min(1, max(0.05, value))) : 0.3
    }
    static func setOpacity(_ value: Double, defaults: UserDefaults = .standard) {
        defaults.set(Double(normalized(value)), forKey: key)
    }
}
