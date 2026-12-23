import Foundation

/// Where a file Claude names is on this Mac, so that a click on any path or
/// file name in the simple view opens it (10.12: "demo-reel-final.mp4", which
/// the agent had just copied to the Mac, was coloured as code and did nothing;
/// only a full path from "/" or "~/" opened).
///
/// A full path is checked as it is. A relative path or a bare name is looked
/// for in the conversation's folder, then in Downloads, Desktop, Documents,
/// Movies and Pictures, then by Spotlight in the background; what Spotlight
/// finds redraws the conversation (`found`). A name in many folders
/// (package.json, README.md) stays plain: which one is meant is not known.
final class SimpleFiles: @unchecked Sendable {
    static let shared = SimpleFiles()
    static let found = Notification.Name("QeeplSimpleFileFound")
    /// The conversation's folder while its text is laid out (main thread).
    static var folder: String?
    /// The window while a conversation of another machine is laid out (main
    /// thread): its full paths are links to `RemoteFiles`.
    static var remoteWindow: String?
    /// The names that gave no file while a conversation's text is laid out
    /// (main thread), gathered only when someone put a set here.
    static var missed: Set<String>?
    static var home = NSHomeDirectory()
    static let homeFolders = ["Downloads", "Desktop", "Documents", "Movies", "Pictures"]
    /// Spotlight, by exact file name; tests put their own here.
    static var search: (String) -> [URL] = SimpleFiles.spotlight
    /// The most Spotlight hits a name may have and still be a link.
    static let fewHits = 3

    private let lock = NSLock()
    private let queue = DispatchQueue(label: "qeepl.simple-files", qos: .utility)
    /// What the quick checks gave, for a few seconds: the view lays its text
    /// out again at every word Claude writes.
    private var quick: [String: (file: URL?, at: Date)] = [:]
    private var spotted: [String: URL] = [:]
    private var searched: [String: Date] = [:]
    /// Names still looked for, and the found ones not told yet.
    private var searching = 0
    private var untold: Set<String> = []
    private var toldAt = Date.distantPast
    /// A long row of searches is told in between this often.
    static let tellEvery: TimeInterval = 3
    private static let quickFor: TimeInterval = 5
    private static let searchAgainAfter: TimeInterval = 600

    /// The file a path or name stands for, or nil (for now: a search may
    /// still find it and post `found`).
    func file(_ written: String, now: Date = Date()) -> URL? {
        let hit = lookUp(written, now: now)
        if hit == nil { Self.missed?.insert(written) }
        return hit
    }

    private func lookUp(_ written: String, now: Date) -> URL? {
        let folder = Self.folder
        let key = (folder ?? "") + "\n" + written
        lock.lock()
        if let q = quick[key], now.timeIntervalSince(q.at) < Self.quickFor { lock.unlock(); return q.file }
        lock.unlock()
        let hit = Self.look(written, folder: folder)
        lock.lock()
        defer { lock.unlock() }
        if quick.count > 4000 { quick = [:] }
        if let hit {
            quick[key] = (hit, now)
            return hit
        }
        if let url = spotted[written], FileManager.default.fileExists(atPath: url.path) {
            quick[key] = (url, now)
            return url
        }
        quick[key] = (nil, now)
        guard !written.hasPrefix("/"), !written.hasPrefix("~"),
              searched[written].map({ now.timeIntervalSince($0) > Self.searchAgainAfter }) ?? true else { return nil }
        searched[written] = now
        let search = Self.search
        if searching == 0 { toldAt = Date() }
        searching += 1
        queue.async { [self] in
            let name = (written as NSString).lastPathComponent
            let hits = search(name).filter { !written.contains("/") || $0.path.hasSuffix("/" + written) }
            let newest = (1...Self.fewHits).contains(hits.count) ? hits.max { Self.modified($0) < Self.modified($1) } : nil
            lock.lock()
            if let newest {
                spotted[written] = newest
                quick = quick.filter { $0.value.file != nil }
                untold.insert(written)
            }
            searching -= 1
            // Told together once the row is through. A start asks for hundreds
            // of names, and each one found laid every conversation out again:
            // most of what held the canvas while its windows opened (14.12).
            let names = searching == 0 || Date().timeIntervalSince(toldAt) > Self.tellEvery ? untold : []
            if !names.isEmpty { untold = []; toldAt = Date() }
            lock.unlock()
            guard !names.isEmpty else { return }
            DispatchQueue.main.async { NotificationCenter.default.post(name: Self.found, object: names) }
        }
        return nil
    }

    /// Forgets what it found (tests).
    func reset() {
        lock.lock()
        quick = [:]; spotted = [:]; searched = [:]; untold = []
        lock.unlock()
    }

    private static func look(_ written: String, folder: String?) -> URL? {
        func exists(_ path: String) -> URL? {
            FileManager.default.fileExists(atPath: path) ? URL(fileURLWithPath: path) : nil
        }
        if written.hasPrefix("/") { return exists(written) }
        if written.hasPrefix("~/") { return exists(home + written.dropFirst()) }
        if let folder, let hit = exists((folder as NSString).appendingPathComponent(written)) { return hit }
        for f in homeFolders {
            if let hit = exists(home + "/" + f + "/" + written) { return hit }
        }
        return nil
    }

    private static func modified(_ url: URL) -> Date {
        ((try? FileManager.default.attributesOfItem(atPath: url.path))?[.modificationDate] as? Date) ?? .distantPast
    }

    static func spotlight(_ name: String) -> [URL] {
        guard !name.isEmpty, !name.contains("\""), !name.contains("\\"), !name.contains("*") else { return [] }
        let p = Process()
        p.executableURL = URL(fileURLWithPath: "/usr/bin/mdfind")
        p.arguments = ["-onlyin", home, "kMDItemFSName == \"\(name)\""]
        let out = Pipe()
        p.standardOutput = out
        p.standardError = FileHandle.nullDevice
        do { try p.run() } catch { return [] }
        let data = out.fileHandleForReading.readDataToEndOfFile()
        p.waitUntilExit()
        return String(decoding: data, as: UTF8.self).split(separator: "\n")
            .map { URL(fileURLWithPath: String($0)) }
            .filter { $0.lastPathComponent == name }
    }
}

/// Conversations waiting to be laid out again for files found since: one at
/// a time with a breath between them, and never while the canvas moves.
@MainActor
enum LinkRedraws {
    private struct Waiting { weak var view: SimpleClaudeView? }
    private static var waiting: [Waiting] = []
    private static var running = false
    static let gap: TimeInterval = 0.1

    static func add(_ view: SimpleClaudeView) {
        guard !waiting.contains(where: { $0.view === view }) else { return }
        waiting.append(Waiting(view: view))
        guard !running else { return }
        running = true
        next()
    }

    private static func next() {
        DispatchQueue.main.asyncAfter(deadline: .now() + gap) {
            MainActor.assumeIsolated {
                if !SimpleClock.cameraMoving {
                    waiting.removeAll { $0.view == nil }
                    if !waiting.isEmpty { waiting.removeFirst().view?.redrawLinks() }
                }
                guard !waiting.isEmpty else { return running = false }
                next()
            }
        }
    }
}
