import Foundation

/// The limits of each Claude subscription, as any Claude signed in to it last
/// said (19.12). Claude gives its status line the limits only once it has
/// answered in this run, and `qeeplctl` filled the silence from a file per
/// profile folder: once the week renewed, a folder nobody had asked since
/// showed no limits at all, while another folder, or the other Mac, signed in
/// to the same account knew the new week. So the limits are kept by account
/// (`AccountNames.account`) and both Macs tell each other what they know.
final class AccountLimits {
    struct Limit: Codable, Equatable {
        /// Percent used.
        var used: Double
        /// When it renews, seconds since 1970.
        var resets: Double
    }

    static let shared = AccountLimits()
    /// Something newer is known: the other Mac hears it.
    static let didChange = Notification.Name("QeeplAccountLimitsChanged")
    /// As `qeeplctl statusline` and `ClaudeStatus` call them, each with "…Resets".
    static let kinds = ["fiveHour", "week"]
    /// No limit runs longer than a week: a date further off is a mistake, and
    /// would otherwise stay for good.
    static let longest: TimeInterval = 8 * 24 * 3600

    let url: URL
    /// Account, kind, limit.
    private(set) var known: [String: [String: Limit]] = [:]

    init(url: URL = SessionStore.directory.appendingPathComponent("account-limits.json")) {
        self.url = url
        if let data = try? Data(contentsOf: url),
           let stored = try? JSONDecoder().decode([String: [String: Limit]].self, from: data) { known = stored }
    }

    /// The newer of two: the later window, and inside one window the higher
    /// number, as use only grows there. A Claude at rest repeats the number of
    /// its last answer every minute, so the time it was said tells nothing.
    static func newer(_ a: Limit, _ b: Limit) -> Limit {
        if abs(a.resets - b.resets) > 3600 { return a.resets > b.resets ? a : b }
        return a.used >= b.used ? a : b
    }

    /// What a Claude of this account said itself.
    func heard(_ numbers: [String: Any], account: String, now: Date = Date()) {
        take([account: Self.limits(numbers)], now: now)
    }

    /// What is known of an account and has not renewed yet, in `ClaudeStatus`'s names.
    func numbers(of account: String, now: Date = Date()) -> [String: Any] {
        var out: [String: Any] = [:]
        for (kind, limit) in known[account] ?? [:] where limit.resets > now.timeIntervalSince1970 {
            out[kind] = limit.used
            out[kind + "Resets"] = limit.resets
        }
        return out
    }

    // MARK: Between the Macs

    func wire(now: Date = Date()) -> [String: Any] {
        known.keys.reduce(into: [String: Any]()) { out, account in
            let n = numbers(of: account, now: now)
            if !n.isEmpty { out[account] = n }
        }
    }

    func receive(_ limits: Any?, now: Date = Date()) {
        guard let limits = limits as? [String: Any] else { return }
        take(limits.compactMapValues { ($0 as? [String: Any]).map(Self.limits) }, now: now)
    }

    // MARK: -

    private static func limits(_ numbers: [String: Any]) -> [String: Limit] {
        kinds.reduce(into: [:]) { out, kind in
            guard let used = numbers[kind] as? NSNumber, let resets = numbers[kind + "Resets"] as? NSNumber else { return }
            out[kind] = Limit(used: used.doubleValue, resets: resets.doubleValue)
        }
    }

    private func take(_ heard: [String: [String: Limit]], now: Date) {
        let time = now.timeIntervalSince1970
        var next = known
        for (account, limits) in heard {
            for (kind, limit) in limits where limit.resets > time && limit.resets < time + Self.longest {
                next[account, default: [:]][kind] = next[account]?[kind].map { Self.newer($0, limit) } ?? limit
            }
        }
        guard next != known else { return }
        known = next.mapValues { $0.filter { $0.value.resets > time } }.filter { !$0.value.isEmpty }
        if let data = try? JSONEncoder().encode(known) {
            try? FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
            try? data.write(to: url, options: .atomic)
        }
        NotificationCenter.default.post(name: Self.didChange, object: self)
    }
}
