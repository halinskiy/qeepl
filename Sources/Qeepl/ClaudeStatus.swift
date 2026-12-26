import AppKit

/// What Claude Code gives its status line (0.4.200): the model, how full the
/// conversation's context is, and the subscription limits (5 hours, week)
/// with their resets. `qeeplctl statusline` passes it on and prints the line
/// Claude draws under its input box (0.4.208: "как здесь", my
/// own line; Qeepl's strip under the window sat apart, one empty row away).
/// Qeepl keeps the numbers with the window, over restarts and on the other Mac.
struct ClaudeStatus: Equatable, Codable {
    var model: String?
    var context: Int?
    var fiveHour: Int?
    var fiveHourResets: Date?
    var week: Int?
    var weekResets: Date?

    /// From the wire (`qeeplctl statusline`, the other Mac). Percents are
    /// finite and 0…1000, times before 2100; anything else is left out
    /// (26.12: a context of 1e20 from the other Mac trapped in `Int()`).
    init?(dict: [String: Any]) {
        func int(_ k: String) -> Int? {
            guard let v = (dict[k] as? NSNumber)?.doubleValue, v.isFinite, v >= 0, v <= 1000 else { return nil }
            return Int(v.rounded())
        }
        func date(_ k: String) -> Date? { ((dict[k] as? NSNumber)?.doubleValue).flatMap(TaskEstimate.validTime) }
        model = dict["model"] as? String
        context = int("context")
        fiveHour = int("fiveHour")
        fiveHourResets = date("fiveHourResets")
        week = int("week")
        weekResets = date("weekResets")
        if model == nil, context == nil, fiveHour == nil, week == nil { return nil }
    }

    init(model: String? = nil, context: Int? = nil, fiveHour: Int? = nil, fiveHourResets: Date? = nil,
         week: Int? = nil, weekResets: Date? = nil) {
        self.model = model; self.context = context
        self.fiveHour = fiveHour; self.fiveHourResets = fiveHourResets
        self.week = week; self.weekResets = weekResets
    }

    var dict: [String: Any] {
        var d: [String: Any] = [:]
        if let model { d["model"] = model }
        if let context { d["context"] = context }
        if let fiveHour { d["fiveHour"] = fiveHour }
        if let fiveHourResets { d["fiveHourResets"] = fiveHourResets.timeIntervalSince1970 }
        if let week { d["week"] = week }
        if let weekResets { d["weekResets"] = weekResets.timeIntervalSince1970 }
        return d
    }
}
