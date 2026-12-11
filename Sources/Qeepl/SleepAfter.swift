import Foundation

/// How long an untouched, quiet window waits before it falls asleep (0.4.202,
/// 28.11): the steps of the View Settings slider. Sleep unloads the
/// window's agent (MemoryWatch), the biggest saving there is: each agent
/// holds about a gigabyte.
enum SleepAfter {
    static let key = "canvas.sleepAfterMinutes"
    /// Minutes per step; 0 is Never.
    static let steps = [30, 60, 120, 180, 360, 0]
    static let defaultStep = 3   // 3 h, as before

    static func step(defaults: UserDefaults = .standard) -> Int {
        guard let n = defaults.object(forKey: key) as? NSNumber else { return defaultStep }
        return steps.firstIndex(of: n.intValue) ?? defaultStep
    }

    static func setStep(_ value: Double, defaults: UserDefaults = .standard) {
        let i = value.isFinite ? min(steps.count - 1, max(0, Int(value.rounded()))) : defaultStep
        defaults.set(steps[i], forKey: key)
    }

    static func seconds(defaults: UserDefaults = .standard) -> TimeInterval? {
        let m = steps[step(defaults: defaults)]
        return m == 0 ? nil : TimeInterval(m * 60)
    }

    static func name(_ step: Int) -> String {
        let m = steps[min(steps.count - 1, max(0, step))]
        if m == 0 { return L("Never") }
        return m < 60 ? L("%d min", m) : L("%d h", m / 60)
    }
}
