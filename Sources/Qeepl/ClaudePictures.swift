import Foundation

/// Claude Code keeps every picture pasted into its box in a file of its own:
/// <tmp>/claude-<uid>/<folder slug>/<session>/images/<N>.png, where N is the
/// number of its "[Image #N]". A ⌘V or Ctrl+V of a picture writes the file at
/// once; a picture pasted as a path to a file gets it when the prompt goes.
/// That file is what Claude itself sends, so a tag opens it first; the queue
/// of pastes Qeepl watched (`PaneTerminalView.pastedPictures`) is only for a
/// tag whose file is not there yet.
enum ClaudePictures {
    /// Where Claude keeps its temporary files. It uses /tmp on macOS, not
    /// the per-user TMPDIR; the others are here in case a build moves it.
    static var roots: [String] = {
        let uid = getuid()
        var all = ["/private/tmp/claude-\(uid)",
                   (NSTemporaryDirectory() as NSString).appendingPathComponent("claude-\(uid)")]
        if let custom = ProcessInfo.processInfo.environment["CLAUDE_CODE_TMPDIR"], !custom.isEmpty {
            all.insert((custom as NSString).appendingPathComponent("claude-\(uid)"), at: 0)
        }
        return all
    }()

    private static var folders: [String: String] = [:]
    private static var missedAt: [String: Date] = [:]

    /// The session's folder of pictures. The slug of the working folder is
    /// not worked out here (Claude spells it from the real path): every
    /// slug folder is looked through for the session, which is a UUID.
    static func folder(session: String, now: Date = Date()) -> String? {
        if let known = folders[session] { return known }
        // Not there yet: look again at most once a second, the screen is read
        // several times a second.
        if let at = missedAt[session], now.timeIntervalSince(at) < 1 { return nil }
        let fm = FileManager.default
        for root in roots {
            guard let slugs = try? fm.contentsOfDirectory(atPath: root) else { continue }
            for slug in slugs {
                let dir = "\(root)/\(slug)/\(session)/images"
                var isDir: ObjCBool = false
                if fm.fileExists(atPath: dir, isDirectory: &isDir), isDir.boolValue {
                    folders[session] = dir
                    missedAt[session] = nil
                    return dir
                }
            }
        }
        missedAt[session] = now
        return nil
    }

    /// The bytes Claude keeps for its "[Image #n]" in this session.
    static func data(session: String, number n: Int) -> Data? {
        guard let dir = folder(session: session) else { return nil }
        let file = "\(dir)/\(n).png"
        guard FileManager.default.fileExists(atPath: file) else { return nil }
        return FileManager.default.contents(atPath: file).flatMap { $0.isEmpty ? nil : $0 }
    }

    static func forgetFolders() {
        folders = [:]
        missedAt = [:]
    }
}
