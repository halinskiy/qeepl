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
    private static let quickFor: TimeInterval = 5
    private static let searchAgainAfter: TimeInterval = 600

    /// The file a path or name stands for, or nil (for now: a search may
    /// still find it and post `found`).
    func file(_ written: String, now: Date = Date()) -> URL? {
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
        queue.async { [self] in
            let name = (written as NSString).lastPathComponent
            let hits = search(name).filter { !written.contains("/") || $0.path.hasSuffix("/" + written) }
            guard (1...Self.fewHits).contains(hits.count) else { return }
            let newest = hits.max { Self.modified($0) < Self.modified($1) } ?? hits[0]
            lock.lock()
            spotted[written] = newest
            quick = quick.filter { $0.value.file != nil }
            lock.unlock()
            DispatchQueue.main.async { NotificationCenter.default.post(name: Self.found, object: nil) }
        }
        return nil
    }

    /// Forgets what it found (tests).
    func reset() {
        lock.lock()
        quick = [:]; spotted = [:]; searched = [:]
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
