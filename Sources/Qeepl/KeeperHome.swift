import Darwin
import Foundation

/// Where the pty keeper runs from: a copy of Qeepl of its own (0.4.445).
///
/// macOS decides what a program in a terminal may read (Downloads, Desktop,
/// Documents, Full Disk Access) by the process responsible for it, and for
/// every shell that is the keeper. It checks that process's file on disk. The
/// keeper ran from /Applications/Qeepl.app, an update deletes that file, and
/// from then on every terminal, old or new, got "Operation not permitted" in
/// those folders, though Qeepl itself still had the access (13.12, a tester's Mac
/// and the Air). The copy here is never touched by an update; it goes once no
/// process runs from it.
///
/// The folder is `.noindex`, so Spotlight never offers this Qeepl.app, and a
/// copy opened by hand passes the launch to /Applications (`OnlyOne`).
enum KeeperHome {
    static var root: URL { SessionStore.directory.appendingPathComponent("keeper.noindex") }

    /// The executable to start the keeper from: this build's copy, made on
    /// first use. The app's own when no copy can be made.
    static func executable(of app: URL = Bundle.main.bundleURL, in root: URL = root) -> String? {
        guard let name = executableName(of: app) else { return nil }
        let own = app.appendingPathComponent("Contents/MacOS/" + name).path
        guard let copy = copy(of: app, in: root) else { return own }
        return copy.appendingPathComponent("Contents/MacOS/" + name).path
    }

    private static func executableName(of app: URL) -> String? {
        guard app.pathExtension == "app",
              let name = Bundle(url: app)?.infoDictionary?["CFBundleExecutable"] as? String,
              FileManager.default.isExecutableFile(atPath: app.appendingPathComponent("Contents/MacOS/" + name).path) else { return nil }
        return name
    }

    /// One folder per build; a build made again under the same number (dev)
    /// gets its own by the time of its executable.
    static func copy(of app: URL, in root: URL) -> URL? {
        guard let name = executableName(of: app) else { return nil }
        let fm = FileManager.default
        let exe = "Contents/MacOS/" + name
        let info = Bundle(url: app)?.infoDictionary
        let build = info?["CFBundleVersion"] as? String ?? "0"
        let made = (try? fm.attributesOfItem(atPath: app.appendingPathComponent(exe).path))?[.modificationDate] as? Date
        let home = root.appendingPathComponent("\(build)-\(Int(made?.timeIntervalSince1970 ?? 0))")
        let copy = home.appendingPathComponent(app.lastPathComponent)
        if fm.isExecutableFile(atPath: copy.appendingPathComponent(exe).path) { return copy }
        // Beside it first, then in place at once: a copy cut short is never used.
        let draft = root.appendingPathComponent("draft-\(UUID().uuidString)")
        do {
            try fm.createDirectory(at: draft, withIntermediateDirectories: true)
            let half = draft.appendingPathComponent(app.lastPathComponent)
            try fm.copyItem(at: app, to: half)   // a clone on APFS: no time and no space
            dropQuarantine(half)
            try? fm.removeItem(at: home)
            try fm.moveItem(at: draft, to: home)
            return copy
        } catch {
            try? fm.removeItem(at: draft)
            Log.error("terminal", "no copy of Qeepl for the pty keeper: \(error.localizedDescription)")
            return nil
        }
    }

    /// The app was let in when it was first opened; its copy starts outside
    /// Launch Services and must not be asked about again.
    private static func dropQuarantine(_ app: URL) {
        let files = FileManager.default.enumerator(at: app, includingPropertiesForKeys: nil)?.compactMap { $0 as? URL } ?? []
        for file in [app] + files { removexattr(file.path, "com.apple.quarantine", XATTR_NOFOLLOW) }
    }

    /// Copies no process runs from any more, except this build's.
    static func prune(of app: URL = Bundle.main.bundleURL, in root: URL = root, running: [String] = runningPaths()) {
        let fm = FileManager.default
        let keep = copy(of: app, in: root)?.deletingLastPathComponent().lastPathComponent
        let base = canonical(root.path) + "/"
        let used = Set(running.compactMap { path -> String? in
            guard path.hasPrefix(base) else { return nil }
            return path.dropFirst(base.count).split(separator: "/").first.map(String.init)
        })
        for name in (try? fm.contentsOfDirectory(atPath: root.path)) ?? [] where name != keep && !used.contains(name) {
            try? fm.removeItem(at: root.appendingPathComponent(name))
            Log.info("terminal", "old keeper copy \(name) removed")
        }
    }

    static func runningPaths() -> [String] {
        let count = proc_listallpids(nil, 0)
        guard count > 0 else { return [] }
        var pids = [pid_t](repeating: 0, count: Int(count) + 64)
        let n = pids.withUnsafeMutableBytes { proc_listallpids($0.baseAddress, Int32($0.count)) }
        return pids.prefix(Int(max(0, n))).compactMap(path(of:))
    }

    static func path(of pid: pid_t) -> String? {
        var buf = [CChar](repeating: 0, count: 4 * Int(MAXPATHLEN))
        guard pid > 0, proc_pidpath(pid, &buf, UInt32(buf.count)) > 0 else { return nil }
        return String(cString: buf)
    }

    /// /tmp and /private/tmp are one folder; processes give the second.
    static func canonical(_ path: String) -> String {
        guard let real = realpath(path, nil) else { return path }
        defer { free(real) }
        return String(cString: real)
    }

    // MARK: Shells without Qeepl's access

    /// The process macOS asks about when `pid` opens a protected folder.
    static func responsible(for pid: pid_t) -> pid_t? {
        typealias Ask = @convention(c) (pid_t) -> pid_t
        guard let symbol = dlsym(UnsafeMutableRawPointer(bitPattern: -2), "responsibility_get_pid_responsible_for_pid") else { return nil }
        let pid = unsafeBitCast(symbol, to: Ask.self)(pid)
        return pid > 0 ? pid : nil
    }

    /// A shell whose responsible process is neither this Qeepl nor a keeper
    /// with its file in place: its keeper's file went with an update, or the
    /// keeper is gone and the shell answers for itself. It never gets the
    /// access back; a new shell has it.
    static func lostAccess(responsible: pid_t?, path: String?, own: pid_t = getpid(), root: URL = root) -> Bool {
        guard let responsible, responsible != own else { return false }
        guard let path else { return true }
        return !path.hasPrefix(canonical(root.path) + "/")
    }

    static func lostAccess(shell: pid_t) -> Bool {
        guard let responsible = responsible(for: shell) else { return false }
        return lostAccess(responsible: responsible, path: path(of: responsible))
    }
}
