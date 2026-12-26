import Foundation

/// Answers typed in a note's tasks and not sent yet, on disk next to the
/// notes: an update restarts Qeepl three seconds after the last key, and a
/// half-written answer went with it.
@MainActor
final class BoardDrafts {
    static let shared = BoardDrafts()

    struct Draft: Codable, Equatable { var text: String; var at: Double }

    private let url: URL
    private var notes: [String: [String: Draft]]
    private var timer: Timer?

    init(url: URL = SessionStore.directory.appendingPathComponent("notes/drafts.json")) {
        self.url = url
        notes = (try? Data(contentsOf: url)).flatMap { try? JSONDecoder().decode([String: [String: Draft]].self, from: $0) } ?? [:]
    }

    func drafts(note: String) -> [String: Draft] { notes[note] ?? [:] }

    func keep(_ text: String?, note: String, task: String) {
        let text = text.flatMap { $0.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ? nil : $0 }
        guard notes[note]?[task]?.text != text else { return }
        notes[note, default: [:]][task] = text.map { Draft(text: $0, at: Date().timeIntervalSince1970) }
        if notes[note]?.isEmpty == true { notes[note] = nil }
        timer?.invalidate()
        timer = Timer.scheduledTimer(withTimeInterval: 0.5, repeats: false) { _ in MainActor.assumeIsolated { self.flush() } }
    }

    /// A profile copied under fresh window ids (26.12): unsent answers go
    /// with each note's copy too.
    func copy(ids: [String: String]) {
        var changed = false
        for (old, new) in ids { if let d = notes[old] { notes[new] = d; changed = true } }
        guard changed else { return }
        timer?.invalidate()
        timer = Timer.scheduledTimer(withTimeInterval: 0.5, repeats: false) { _ in MainActor.assumeIsolated { self.flush() } }
        flush()
    }

    func flush() {
        guard timer != nil else { return }
        timer?.invalidate()
        timer = nil
        do {
            try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
            try JSONEncoder().encode(notes).write(to: url, options: .atomic)
        } catch {
            Log.error("note", "could not keep the unsent answers: \(error.localizedDescription)")
        }
    }
}
