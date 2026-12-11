import Foundation

/// A note closed off the canvas (0.4.93). Closing used to delete the text;
/// now it lands here, so finished task lists can still be shown later and a
/// note can come back to the canvas (Option+Cmd+N opens the picker).
struct ArchivedNote: Codable, Equatable {
    var id: String
    var title: String
    var text: String
    var color: String?
    var created: Date
    var closed: Date
    var done: Int
    var total: Int
    /// Archived on the other Mac (0.4.125): shown in the picker beside this
    /// Mac's own; never written into this Mac's archive file.
    var host: String? = nil
    var peer: String? = nil
}

/// `notes-archive.json` next to the profiles: one archive for all profiles,
/// newest created first. Test copies follow QEEPL_SUPPORT_DIR like the session.
final class NoteArchive {
    static let shared = NoteArchive()

    let url: URL
    private(set) var notes: [ArchivedNote]
    /// The archive changed: the other Mac's copy follows (0.4.125).
    var onChange: (() -> Void)?

    init(url: URL = SessionStore.directory.appendingPathComponent("notes-archive.json")) {
        self.url = url
        notes = Self.read(url)
    }

    /// Archives the note (replacing an older entry with the same id: a
    /// restored note closed again keeps one row). False when the file could
    /// not be written; the caller then still has the text.
    @discardableResult
    func add(id: String, title: String, text: String, color: String?,
             created: Date, closed: Date = Date()) -> Bool {
        let counts = Self.taskCounts(text)
        var next = notes.filter { $0.id != id }
        next.append(ArchivedNote(id: id, title: title, text: text, color: color, created: created,
                                 closed: closed, done: counts.done, total: counts.total))
        next.sort { $0.created > $1.created }
        guard write(next) else { return false }
        notes = next
        Log.info("archive", "note \(id.prefix(8)) archived (\(counts.done)/\(counts.total))")
        onChange?()
        return true
    }

    /// Replaces the whole archive (tests start from a known state).
    @discardableResult
    func replaceAll(_ list: [ArchivedNote]) -> Bool {
        let sorted = list.sorted { $0.created > $1.created }
        guard write(sorted) else { return false }
        notes = sorted
        onChange?()
        return true
    }

    /// Takes the note out of the archive (it is going back to the canvas).
    @discardableResult
    func remove(id: String) -> ArchivedNote? {
        guard let note = notes.first(where: { $0.id == id }) else { return nil }
        let next = notes.filter { $0.id != id }
        guard write(next) else { return nil }
        notes = next
        onChange?()
        return note
    }

    /// "[ ]" / "[x]" lines, the same markers NotePane draws as checkboxes.
    static func taskCounts(_ text: String) -> (done: Int, total: Int) {
        var done = 0, total = 0
        for line in text.split(separator: "\n", omittingEmptySubsequences: true) {
            let rest = line.drop { $0 == " " || $0 == "\t" }
            if rest.hasPrefix("[ ]") {
                total += 1
            } else if rest.hasPrefix("[x]") || rest.hasPrefix("[X]") {
                total += 1
                done += 1
            }
        }
        return (done, total)
    }

    /// Title matches first, then notes whose text matches; both keep the
    /// archive order. Case and diacritics do not matter.
    static func search(_ notes: [ArchivedNote], query: String) -> [ArchivedNote] {
        let q = query.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !q.isEmpty else { return notes }
        let options: String.CompareOptions = [.caseInsensitive, .diacriticInsensitive]
        var byTitle: [ArchivedNote] = [], byText: [ArchivedNote] = []
        for n in notes {
            if n.title.range(of: q, options: options) != nil { byTitle.append(n) }
            else if n.text.range(of: q, options: options) != nil { byText.append(n) }
        }
        return byTitle + byText
    }

    /// "Today", "Yesterday", "5 Nov", "5 Nov 2025".
    static func dayLabel(_ date: Date, now: Date = Date(), calendar: Calendar = .current) -> String {
        if calendar.isDate(date, inSameDayAs: now) { return "Today" }
        if let yesterday = calendar.date(byAdding: .day, value: -1, to: now),
           calendar.isDate(date, inSameDayAs: yesterday) { return "Yesterday" }
        let f = DateFormatter()
        f.locale = Locale(identifier: "en_GB")
        f.timeZone = calendar.timeZone
        f.dateFormat = calendar.isDate(date, equalTo: now, toGranularity: .year) ? "d MMM" : "d MMM yyyy"
        return f.string(from: date)
    }

    private static let encoder: JSONEncoder = {
        let e = JSONEncoder()
        e.dateEncodingStrategy = .iso8601
        e.outputFormatting = [.prettyPrinted, .sortedKeys]
        return e
    }()

    private static let decoder: JSONDecoder = {
        let d = JSONDecoder()
        d.dateDecodingStrategy = .iso8601
        return d
    }()

    private static func read(_ url: URL) -> [ArchivedNote] {
        guard let data = try? Data(contentsOf: url) else { return [] }
        do {
            return try decoder.decode([ArchivedNote].self, from: data)
        } catch {
            // Never overwrite an archive we could not read: keep it aside.
            let aside = url.deletingPathExtension()
                .appendingPathExtension("unreadable-\(Int(Date().timeIntervalSince1970)).json")
            try? FileManager.default.moveItem(at: url, to: aside)
            Log.error("archive", "unreadable \(url.lastPathComponent), moved to \(aside.lastPathComponent): \(error)")
            return []
        }
    }

    private func write(_ list: [ArchivedNote]) -> Bool {
        do {
            try FileManager.default.createDirectory(at: url.deletingLastPathComponent(),
                                                    withIntermediateDirectories: true)
            try Self.encoder.encode(list).write(to: url, options: .atomic)
            return true
        } catch {
            Log.error("archive", "write failed: \(error)")
            return false
        }
    }
}
