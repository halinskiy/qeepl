import Foundation

/// Keeps the Claude conversations of windows on the canvas from being swept.
///
/// Claude Code deletes a transcript whose file has not changed for
/// `cleanupPeriodDays` (30 by default) the next time it starts. A window
/// locked for a month still holds `claude --resume <id>`, and thawing it
/// gave "No conversation found": the canvas kept the window, Claude threw
/// away its talk. Claude decides by the file's modification date, not by the
/// dates inside it (checked on a scratch profile with 2.1.339), so moving
/// that date forward keeps the file without copying a byte. Only windows
/// saved in some profile count: a closed window's talk goes the usual way.
enum ConversationKeeper {
    /// How often the profiles are walked; the save that follows starts it.
    static let every: TimeInterval = 6 * 3600
    /// A file touched more recently than this is left alone.
    static let freshFor: TimeInterval = 24 * 3600

    private static var lastRun = Date.distantPast
    private static let lock = NSLock()

    /// Called on `SessionStore.writeQueue` after a save.
    static func keepIfDue(profiles directory: URL, now: Date = Date()) {
        lock.lock()
        guard now.timeIntervalSince(lastRun) >= every else { lock.unlock(); return }
        lastRun = now
        lock.unlock()
        let ids = sessionIDs(inProfilesAt: directory)
        guard !ids.isEmpty else { return }
        let kept = keep(ids, in: ClaudeHooks.configDirectories(), now: now)
        if kept > 0 { Log.info("session", "kept \(kept) Claude conversations of canvas windows from Claude's cleanup") }
    }

    /// Every `--resume <id>` saved in any profile of the canvas.
    static func sessionIDs(inProfilesAt directory: URL) -> Set<String> {
        let fm = FileManager.default
        let names = (try? fm.contentsOfDirectory(atPath: directory.path)) ?? []
        var ids = Set<String>()
        for name in names where name.hasPrefix("profile-") && name.hasSuffix(".json") && !name.contains("-codex-bindings") {
            guard let data = try? Data(contentsOf: directory.appendingPathComponent(name)),
                  let session = try? JSONDecoder().decode(SessionData.self, from: data) else { continue }
            for w in session.windows {
                if let id = w.resume.flatMap(CanvasViewController.pinnedClaudeID) { ids.insert(id) }
            }
        }
        return ids
    }

    /// Moves the modification date of each conversation's file (and of the
    /// folder Claude keeps beside it for subagents and tool output) to now,
    /// in every Claude profile. Returns how many files were touched.
    @discardableResult
    static func keep(_ ids: Set<String>, in configDirectories: [URL], now: Date = Date()) -> Int {
        let fm = FileManager.default
        var touched = 0
        for config in configDirectories {
            let projects = config.appendingPathComponent("projects")
            let slugs = (try? fm.contentsOfDirectory(atPath: projects.path)) ?? []
            for slug in slugs {
                let folder = projects.appendingPathComponent(slug)
                for id in ids {
                    let file = folder.appendingPathComponent(id + ".jsonl")
                    if touch(file, now: now) { touched += 1 }
                    touch(folder.appendingPathComponent(id), now: now)
                }
            }
        }
        return touched
    }

    @discardableResult
    private static func touch(_ url: URL, now: Date) -> Bool {
        let fm = FileManager.default
        guard let attrs = try? fm.attributesOfItem(atPath: url.path),
              let date = attrs[.modificationDate] as? Date,
              now.timeIntervalSince(date) > freshFor else { return false }
        do {
            try fm.setAttributes([.modificationDate: now], ofItemAtPath: url.path)
            return true
        } catch {
            Log.error("session", "could not keep \(url.lastPathComponent): \(error.localizedDescription)")
            return false
        }
    }
}
