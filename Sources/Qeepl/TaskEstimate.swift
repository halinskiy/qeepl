import Foundation

/// How long an agent expects a task to take it, from–to, and how long it
/// has really been on it (a thin bar under the
/// task in work, its time at the left, the estimate at the right, orange
/// once over). The agent gives the minutes with `task-update working`;
/// Qeepl counts the time the task's spinner turns from the note itself, so
/// every path that starts or stops a spinner counts (0.4.164).
struct TaskEstimate: Codable, Equatable {
    /// Minutes, as the agent said.
    var from: Double
    var to: Double
    /// Seconds spun before the current spin.
    var spent: Double = 0
    /// Spinning since; nil while the task does not spin.
    var since: Date?
    /// The agent's first from–to when it estimated again later: a missed
    /// estimate is looked back at by the first word, or raising
    /// it on the way would hide every miss.
    var firstFrom: Double?
    var firstTo: Double?

    /// What the agent said first.
    var first: (from: Double, to: Double) { (firstFrom ?? from, firstTo ?? to) }

    func elapsed(at now: Date = Date()) -> TimeInterval {
        spent + (since.map { max(0, now.timeIntervalSince($0)) } ?? 0)
    }

    func isOver(at now: Date = Date()) -> Bool { elapsed(at: now) > to * 60 }

    /// Part of the bar filled: time against the upper bound.
    func fraction(at now: Date = Date()) -> Double { to > 0 ? min(1, elapsed(at: now) / (to * 60)) : 1 }

    /// For the other Mac and the shared page: [from, to, spent, since or 0],
    /// then the first from–to when it was estimated again (0.4.174).
    var wire: [Double] {
        [from, to, spent, since?.timeIntervalSince1970 ?? 0] + (firstFrom.flatMap { f in firstTo.map { [f, $0] } } ?? [])
    }

    init(from: Double, to: Double, spent: Double = 0, since: Date? = nil) {
        (self.from, self.to, self.spent, self.since) = (from, to, spent, since)
    }

    /// Numbers from the other Mac pass through the same bounds as what an
    /// agent says (26.12: a `to` of 1e19 trapped in `Int()` when the bar was
    /// drawn): minutes 0…a week, seconds spent up to a year, a real time.
    init?(wire v: [Double]) {
        guard v.count >= 2, Self.validMinutes(v[0], v[1]) else { return nil }
        self.init(from: v[0], to: v[1], spent: v.count > 2 ? Self.validSeconds(v[2]) : 0,
                  since: v.count > 3 ? Self.validTime(v[3]) : nil)
        if v.count > 5, Self.validMinutes(v[4], v[5]) { (firstFrom, firstTo) = (v[4], v[5]) }
    }

    static let maxMinutes = 7.0 * 24 * 60
    static let maxSeconds = 366.0 * 24 * 3600

    /// A from–to in minutes: finite, 0…a week, the top above zero.
    static func validMinutes(_ from: Double, _ to: Double) -> Bool {
        from.isFinite && to.isFinite && from >= 0 && to > 0 && from <= maxMinutes && to <= maxMinutes
    }

    /// Seconds spent: finite, 0…a year (anything else counts as none).
    static func validSeconds(_ s: Double) -> Double { s.isFinite ? min(max(0, s), maxSeconds) : 0 }

    /// A moment since 1970, nil unless finite and before 2100.
    static func validTime(_ t: Double) -> Date? {
        t.isFinite && t > 0 && t < 4_102_444_800 ? Date(timeIntervalSince1970: t) : nil
    }

    /// A whole number for the words: never traps, whatever a file or the
    /// other Mac held.
    static func whole(_ x: Double) -> Int {
        guard x.isFinite else { return 0 }
        return Int(exactly: x.rounded(.towardZero)) ?? (x > 0 ? 999_999_999_999 : -999_999_999_999)
    }

    // MARK: - What the agent says

    /// "5-15m", "5–15 мин", "1-2h", "30m-1h", "1.5-2 ч", "45m", "20", or two
    /// numbers of minutes. Nil for anything else.
    static func parse(_ value: Any?) -> (from: Double, to: Double)? {
        if let pair = value as? [Any], pair.count == 2,
           let a = number(pair[0]), let b = number(pair[1]) { return checked(a, b) }
        if let n = number(value) { return checked(n, n) }
        guard var s = (value as? String)?.lowercased().trimmingCharacters(in: .whitespacesAndNewlines), !s.isEmpty else { return nil }
        for dash in ["–", "—", "−", " to ", " до "] { s = s.replacingOccurrences(of: dash, with: "-") }
        s = s.replacingOccurrences(of: ",", with: ".").replacingOccurrences(of: "~", with: "")
        let parts = s.split(separator: "-", omittingEmptySubsequences: false).map { $0.trimmingCharacters(in: .whitespaces) }
        guard (1...2).contains(parts.count) else { return nil }
        let read = parts.map(amount)
        guard read.allSatisfy({ $0 != nil }) else { return nil }
        let values = read.map { $0! }
        // "1-2h": the unit of the second part is the first's too.
        let lastUnit = values.last?.unit ?? 1
        let minutes = values.map { $0.value * ($0.unit ?? lastUnit) }
        return checked(minutes[0], minutes.count > 1 ? minutes[1] : minutes[0])
    }

    private static func number(_ v: Any?) -> Double? {
        if let d = v as? Double { return d }
        if let i = v as? Int { return Double(i) }
        return nil
    }

    private static func checked(_ a: Double, _ b: Double) -> (from: Double, to: Double)? {
        let (lo, hi) = (min(a, b), max(a, b))
        guard validMinutes(lo, hi) else { return nil }
        return (lo, hi)
    }

    /// "15", "15m", "15 мин", "1.5h", "2 часа": a number and minutes per unit
    /// (nil when no unit was written).
    private static func amount(_ part: String) -> (value: Double, unit: Double?)? {
        var digits = "", rest = ""
        for ch in part {
            if rest.isEmpty, ch.isNumber || ch == "." { digits.append(ch) } else { rest.append(ch) }
        }
        guard let value = Double(digits) else { return nil }
        let unit = rest.trimmingCharacters(in: .whitespaces).trimmingCharacters(in: CharacterSet(charactersIn: "."))
        if unit.isEmpty { return (value, nil) }
        if ["m", "min", "mins", "minute", "minutes", "мин", "минут", "минуты", "минута", "м"].contains(unit) { return (value, 1) }
        if ["h", "hr", "hrs", "hour", "hours", "ч", "час", "часа", "часов"].contains(unit) { return (value, 60) }
        return nil
    }

    // MARK: - Words on the bar

    /// "7 мин", "1 ч 20 мин", "7 min", "1 h 20 min".
    static func duration(_ seconds: TimeInterval, russian: Bool) -> String {
        let total = whole((seconds / 60).rounded(.down))
        let (h, m) = (total / 60, total % 60)
        let mn = russian ? "мин" : "min", hr = russian ? "ч" : "h"
        if h == 0 { return "\(m) \(mn)" }
        return m == 0 ? "\(h) \(hr)" : "\(h) \(hr) \(m) \(mn)"
    }

    /// "5–15 мин", "1–2 ч", "1,5–3 ч", "45–90 мин".
    static func range(from: Double, to: Double, russian: Bool) -> String {
        func hours(_ m: Double) -> String {
            let h = m / 60
            let s = h == h.rounded() ? String(whole(h)) : String(format: "%.1f", h)
            return russian ? s.replacingOccurrences(of: ".", with: ",") : s
        }
        let inHours = from >= 60 && to >= 120 && (from / 30).rounded() == from / 30 && (to / 30).rounded() == to / 30
        if inHours {
            let unit = russian ? "ч" : "h"
            return from == to ? "\(hours(to)) \(unit)" : "\(hours(from))–\(hours(to)) \(unit)"
        }
        let unit = russian ? "мин" : "min"
        let a = whole(from.rounded()), b = whole(to.rounded())
        return a == b ? "\(b) \(unit)" : "\(a)–\(b) \(unit)"
    }

    /// Left of the bar: how long it goes; past the estimate, by how much.
    func elapsedLabel(at now: Date = Date(), russian: Bool) -> String {
        let e = elapsed(at: now)
        if e < 60 { return russian ? "только начато" : "just started" }
        let goes = Self.duration(e, russian: russian)
        guard isOver(at: now) else { return russian ? "идёт \(goes)" : "\(goes) so far" }
        let over = Self.duration(e - to * 60, russian: russian)
        return e - to * 60 < 60
            ? (russian ? "идёт \(goes), уже дольше оценки" : "\(goes), past the estimate")
            : (russian ? "идёт \(goes), дольше на \(over)" : "\(goes), \(over) over")
    }

    /// Right of the bar.
    func estimateLabel(russian: Bool) -> String {
        (russian ? "оценка " : "estimate ") + Self.range(from: from, to: to, russian: russian)
    }

    /// Under a finished task: what it really took.
    func tookLabel(russian: Bool) -> String {
        let took = elapsed() < 60 ? (russian ? "меньше минуты" : "under a minute") : Self.duration(elapsed(), russian: russian)
        return russian ? "Заняло \(took), оценка \(Self.range(from: from, to: to, russian: true))"
            : "Took \(took), estimate \(Self.range(from: from, to: to, russian: false))"
    }

    static func russian(_ text: String) -> Bool {
        text.unicodeScalars.contains { (0x0400...0x04FF).contains($0.value) }
    }
}
