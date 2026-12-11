import AppKit

struct AgentNotice: Codable, Equatable {
    var id: String = UUID().uuidString
    var windowID: String
    var title: String
    var body: String
    var date: Date
    /// Opened from the history (0.4.55): drawn darker than fresh ones.
    var seen: Bool? = nil
    var isSeen: Bool { seen == true }
    /// A "Finished" notice: its window's agent ended its turn.
    var isFinished: Bool { body == "Finished" || body.hasPrefix("Finished on ") }

    struct GroupKey: Hashable {
        var windowID: String
        var title: String
        var body: String
    }
    var groupKey: GroupKey { GroupKey(windowID: windowID, title: title, body: body) }

    static func grouped(_ notices: [AgentNotice]) -> [[AgentNotice]] {
        var groups: [[AgentNotice]] = []
        var indices: [GroupKey: Int] = [:]
        for notice in notices.sorted(by: { $0.date > $1.date }) {
            if let index = indices[notice.groupKey] { groups[index].append(notice) }
            else {
                indices[notice.groupKey] = groups.count
                groups.append([notice])
            }
        }
        return groups
    }

    static func body(state: AgentState, message: String?, host: String?) -> String {
        if state == .asking {
            return message?.isEmpty == false ? message! : L("Waiting for your answer")
        }
        return host.map { "Finished on \($0)" } ?? "Finished"
    }
}

@MainActor
final class NotificationHistory {
    static let shared = NotificationHistory()
    private(set) var notices: [AgentNotice] = []
    var onChange: (() -> Void)?
    private let url: URL
    private let limit: Int
    private var dismissed: [AgentNotice] = []
    private var clearedBefore: Date?
    private struct Archive: Codable {
        var notices: [AgentNotice]
        var dismissed: [AgentNotice]
        var clearedBeforeEpoch: Double?
    }

    init(url: URL = SessionStore.directory.appendingPathComponent("notification-history.json"), limit: Int = 500) {
        self.url = url
        self.limit = max(1, limit)
        if FileManager.default.fileExists(atPath: url.path) {
            do {
                let decoder = JSONDecoder()
                decoder.dateDecodingStrategy = .iso8601
                let data = try Data(contentsOf: url)
                if let legacy = try? decoder.decode([AgentNotice].self, from: data) {
                    notices = legacy
                } else {
                    let archive = try decoder.decode(Archive.self, from: data)
                    notices = archive.notices
                    dismissed = archive.dismissed
                    clearedBefore = archive.clearedBeforeEpoch.map(Date.init(timeIntervalSince1970:))
                }
                notices = Array(notices.sorted { $0.date > $1.date }.prefix(self.limit))
                // What I saw is done with. "Finished" stays while its window
                // is still red (30.11); the sweep drops it once the window is seen.
                let stale = notices.filter { $0.isSeen }
                if !stale.isEmpty {
                    dismissed = Array((dismissed + stale).suffix(self.limit * 2))
                    notices.removeAll { $0.isSeen }
                }
            } catch {
                Log.error("activity", "read notification history: \(error)")
            }
        }
    }

    func append(_ notice: AgentNotice) {
        guard !notices.contains(where: { $0.id == notice.id }) else { return }
        notices.append(notice)
        save()
    }

    /// Import macOS's still-delivered notices once, including their original
    /// dates. Delivery can lag our own record slightly; don't show both.
    func merge(_ incoming: [AgentNotice]) {
        var changed = false
        for notice in incoming {
            guard clearedBefore.map({ notice.date > $0 }) ?? true,
                  !dismissed.contains(where: {
                      $0.id == notice.id || ($0.groupKey == notice.groupKey
                          && abs($0.date.timeIntervalSince(notice.date)) < 5)
                  }) else { continue }
            guard !notices.contains(where: {
                $0.id == notice.id || ($0.windowID == notice.windowID && $0.body == notice.body
                    && abs($0.date.timeIntervalSince(notice.date)) < 5)
            }) else { continue }
            notices.append(notice)
            changed = true
        }
        if changed { save() }
    }

    /// Keeps only what still needs the person ("если было
    /// просмотрено ... и оно не актуально, оно ... будет удаляться"): the
    /// notices of windows that no longer ask go. `asks` answers for windows
    /// that exist now, nil for the others (not restored yet, the other Mac
    /// away): those stay two days.
    func keepOnly(asking asks: (String) -> Bool?, now: Date = Date()) {
        let gone = Set(notices.filter { n in
            guard let a = asks(n.windowID) else { return now.timeIntervalSince(n.date) > 2 * 86400 }
            return !a
        }.map(\.id))
        guard !gone.isEmpty else { return }
        remove(ids: gone)
    }

    /// The window was visited or stopped asking: its notices are done with.
    func resolve(windowID: String) {
        let gone = Set(notices.filter { $0.windowID == windowID }.map(\.id))
        guard !gone.isEmpty else { return }
        remove(ids: gone)
    }

    func remove(ids: Set<String>) {
        let removed = notices.filter { ids.contains($0.id) }
        guard !removed.isEmpty else { return }
        dismissed = Array((dismissed + removed).suffix(limit * 2))
        notices.removeAll { ids.contains($0.id) }
        save()
    }

    func removeAll() {
        clearedBefore = max(Date(), notices.map(\.date).max() ?? .distantPast)
        dismissed = Array((dismissed + notices).suffix(limit * 2))
        notices.removeAll()
        save()
    }

    private func save() {
        notices = Array(notices.sorted { $0.date > $1.date }.prefix(limit))
        do {
            let encoder = JSONEncoder()
            encoder.dateEncodingStrategy = .iso8601
            try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
            try encoder.encode(Archive(notices: notices, dismissed: dismissed,
                clearedBeforeEpoch: clearedBefore?.timeIntervalSince1970))
                .write(to: url, options: .atomic)
        } catch {
            Log.error("activity", "save notification history: \(error)")
        }
        onChange?()
    }
}
