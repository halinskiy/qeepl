import Foundation

struct SessionWindow: Codable {
    var id: String
    var type: String
    var x: Double
    var y: Double
    var w: Double
    var h: Double
    var title: String?
    var url: String?
    var cwd: String?
    var text: String?
    /// Command that revives the terminal's work after a restart
    /// (`claude --continue`, `codex resume <id>`, an ssh reconnect).
    var resume: String?
    /// Note card color id ("warm", "graphite", "sage", "ocean", "plum").
    var color: String?
    /// Locked window (0.4.22): see-through, click-through.
    var locked: Bool?
    /// Note creation time, seconds since 1970 (0.4.93): the archive shows it.
    /// An agent's note (a board), not the person's own text (0.4.425).
    var agent: Bool?
    var created: Double?
    /// The agent's work a restart would cut, at save time (0.4.173,
    /// `agentWorkReason`): a resumed Claude starts with a prompt about it.
    var wake: String?
    /// Claude's line under the terminal (0.4.206): shown again right after a
    /// restart, not only once Claude redraws its status.
    var claude: ClaudeStatus?
}

struct SessionData: Codable {
    var windows: [SessionWindow]
    var cameraX: Double
    var cameraY: Double
    var zoom: Double
    var gridGap: Double? = nil
    /// Linked terminal pairs by window id (0.4.64).
    var links: [[String]]? = nil
}

extension SessionData {
    /// The same canvas under fresh window ids, and the map old id -> fresh
    /// id. Links keep the pairs whose both ends are in the copy, and those of
    /// a window here with one of the other Mac (`mirror-…`, as `snapshot`
    /// keeps them): the profile left lost those docks (26.12 re-review).
    func withFreshIDs(_ fresh: () -> String = { UUID().uuidString }) -> (data: SessionData, ids: [String: String]) {
        var ids: [String: String] = [:]
        var copy = self
        for i in copy.windows.indices {
            let id = ids[copy.windows[i].id] ?? fresh()
            ids[copy.windows[i].id] = id
            copy.windows[i].id = id
        }
        let pairs = (links ?? []).compactMap { pair -> [String]? in
            guard pair.contains(where: { ids[$0] != nil }) else { return nil }
            let mapped = pair.compactMap { ids[$0] ?? ($0.hasPrefix("mirror-") ? $0 : nil) }
            return mapped.count == 2 && pair.count == 2 ? mapped : nil
        }
        copy.links = pairs.isEmpty ? nil : pairs
        return (copy, ids)
    }
}

struct ProfileInfo: Codable, Equatable {
    var id: String
    var name: String
}

private struct ProfilesMeta: Codable {
    var active: String
    var profiles: [ProfileInfo]
}

/// Persists the canvas layout so a relaunch restores every window,
/// terminals back in their working directories and pages reloaded.
///
/// Since 0.2.2 the layout lives in named profiles (presets of windows plus
/// camera). `profiles.json` holds the list and the active id; each profile's
/// canvas is `profile-<id>.json` in the same format the old single
/// `session.json` used.
final class SessionStore {
    /// A test run that did not say where to write never gets the person's
    /// own session: a test class without the shared base left two notes in it (14.12).
    static let testsDirectory: URL? = {
        guard PtyKeeper.underTests else { return nil }
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("qeepl-tests-\(ProcessInfo.processInfo.processIdentifier)", isDirectory: true)
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        return dir
    }()

    static var directory: URL {
        // Test copies point this elsewhere so they never touch the real
        // session or socket (`QEEPL_SUPPORT_DIR=/tmp/... open Qeepl.app`).
        if let override = ProcessInfo.processInfo.environment["QEEPL_SUPPORT_DIR"] {
            return URL(fileURLWithPath: override, isDirectory: true)
        }
        if let tests = testsDirectory { return tests }
        let base = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
        return base.appendingPathComponent("Qeepl", isDirectory: true)
    }

    private static var metaURL: URL { directory.appendingPathComponent("profiles.json") }
    private static func profileURL(_ id: String) -> URL {
        directory.appendingPathComponent("profile-\(id).json")
    }

    private var meta: ProfilesMeta
    private var saveTimer: Timer?
    private var pendingProvider: (() -> SessionData)?
    private var fileURL: URL { Self.profileURL(meta.active) }
    /// When the active profile file was last written (0.4.99: a note's
    /// journal newer than this wins on restore).
    var activeFileModified: Date? {
        Self.writeQueue.sync {}
        return (try? FileManager.default.attributesOfItem(atPath: fileURL.path))?[.modificationDate] as? Date
    }

    var profiles: [ProfileInfo] { meta.profiles }
    var activeProfileID: String { meta.active }
    var activeProfileName: String {
        meta.profiles.first { $0.id == meta.active }?.name ?? "Default"
    }

    init() {
        let fm = FileManager.default
        try? fm.createDirectory(at: Self.directory, withIntermediateDirectories: true)
        let legacySession = Self.directory.appendingPathComponent("session.json")
        // One-time adoption of the old Vast session, so the rename to
        // Qeepl keeps every window the user had open.
        if ProcessInfo.processInfo.environment["QEEPL_SUPPORT_DIR"] == nil,
           !fm.fileExists(atPath: legacySession.path),
           !fm.fileExists(atPath: Self.metaURL.path) {
            let legacy = fm.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
                .appendingPathComponent("Vast/session.json")
            if fm.fileExists(atPath: legacy.path) {
                try? fm.copyItem(at: legacy, to: legacySession)
                Log.info("session", "adopted legacy Vast session.json")
            }
        }
        // One-time migration of the single session.json into a Default profile.
        if let data = try? Data(contentsOf: Self.metaURL),
           let m = try? JSONDecoder().decode(ProfilesMeta.self, from: data),
           !m.profiles.isEmpty, m.profiles.contains(where: { $0.id == m.active }) {
            meta = m
        } else {
            let id = UUID().uuidString
            meta = ProfilesMeta(active: id, profiles: [ProfileInfo(id: id, name: "Default")])
            if fm.fileExists(atPath: legacySession.path) {
                try? fm.copyItem(at: legacySession, to: Self.profileURL(id))
                Log.info("session", "migrated session.json into profile Default")
            }
            saveMeta()
        }
    }

    func load() -> SessionData? {
        Self.writeQueue.sync {} // a write still on its way lands first
        let read = Self.read(fileURL)
        keepPrev = read.keepPrev
        return read.data
    }

    /// The previous copy is not replaced until a profile loaded well: a
    /// broken file that stayed in place would otherwise push the last good
    /// copy out with the next save.
    private var keepPrev = false

    /// A profile file, or its previous copy when it is broken (26.12: a
    /// broken file came up as an empty canvas, and two saves later the
    /// previous copy was that empty canvas too). The broken file is moved
    /// aside as `<name>.corrupt-<yyyyMMdd-HHmmss>`, never deleted.
    static func read(_ url: URL, now: Date = Date()) -> (data: SessionData?, keepPrev: Bool) {
        let fm = FileManager.default
        let prev = url.appendingPathExtension("prev")
        func decode(_ u: URL) throws -> SessionData { try JSONDecoder().decode(SessionData.self, from: Data(contentsOf: u)) }
        guard fm.fileExists(atPath: url.path) else {
            // Only a recovery leaves a previous copy without its file (Qeepl
            // stopped before the first save after it): that copy is the canvas.
            guard fm.fileExists(atPath: prev.path) else { return (nil, false) }
            guard let data = try? decode(prev) else { _ = moveAside(prev, now: now); return (nil, false) }
            Log.info("session", "\(url.lastPathComponent) missing: its previous copy loaded")
            return (data, false)
        }
        do {
            return (try decode(url), false)
        } catch {
            Log.error("session", "\(url.lastPathComponent) could not be read: \(error.localizedDescription)")
        }
        let asideOK = moveAside(url, now: now)
        if fm.fileExists(atPath: prev.path) {
            do {
                let data = try decode(prev)
                Log.info("session", "\(url.lastPathComponent): its previous copy loaded instead")
                return (data, !asideOK)
            } catch {
                Log.error("session", "\(prev.lastPathComponent) could not be read either: \(error.localizedDescription)")
                _ = moveAside(prev, now: now)
            }
        }
        return (nil, !asideOK)
    }

    /// Renames a broken file out of the way; false when it stayed.
    private static func moveAside(_ url: URL, now: Date) -> Bool {
        let stamp = DateFormatter()
        stamp.locale = Locale(identifier: "en_US_POSIX")
        stamp.dateFormat = "yyyyMMdd-HHmmss"
        let aside = URL(fileURLWithPath: url.path + ".corrupt-" + stamp.string(from: now))
        do {
            try FileManager.default.moveItem(at: url, to: aside)
            Log.info("session", "broken \(url.lastPathComponent) kept as \(aside.lastPathComponent)")
            return true
        } catch {
            Log.error("session", "could not move broken \(url.lastPathComponent) aside: \(error.localizedDescription)")
            return false
        }
    }

    private var debounceStartedAt: Date?

    func scheduleSave(_ provider: @escaping () -> SessionData) {
        pendingProvider = provider
        // Called every frame of a camera move; push the debounce timer's
        // fireDate instead of allocating a new Timer per frame. Max-wait: a
        // steady stream of changes (a terminal title spinner used to be one)
        // must not postpone the save forever: 5 s after the first request
        // the save happens no matter what keeps arriving.
        let now = Date()
        if let saveTimer, saveTimer.isValid {
            let started = debounceStartedAt ?? now
            if now.timeIntervalSince(started) < 5 {
                saveTimer.fireDate = min(now.addingTimeInterval(1.2),
                                         started.addingTimeInterval(5.2))
            }
            return
        }
        debounceStartedAt = now
        saveTimer = Timer.scheduledTimer(withTimeInterval: 1.2, repeats: false) { [weak self] _ in
            guard let self, let provider = self.pendingProvider else { return }
            self.pendingProvider = nil
            self.debounceStartedAt = nil
            self.save(provider(), wait: false)
        }
    }

    /// Profile files are written on one serial queue (0.4.171): encoding the
    /// canvas with the text of every note took tens of ms on the main thread
    /// a second after each change. Writes keep their order; `save` without
    /// `wait: false` returns once its file is on disk (quit, profile switch).
    static let writeQueue = DispatchQueue(label: "qeepl.session.write", qos: .utility)

    func save(_ data: SessionData, codexHome: URL = FileManager.default.homeDirectoryForCurrentUser, wait: Bool = true) {
        saveTimer?.invalidate()
        saveTimer = nil
        pendingProvider = nil
        persistVerifiedCodexBindings(data, home: codexHome)
        let url = fileURL, rotate = !keepPrev
        if wait { Self.writeQueue.sync { Self.write(data, to: url, rotatingPrev: rotate) } }
        else { Self.writeQueue.async { Self.write(data, to: url, rotatingPrev: rotate) } }
        guard !PtyKeeper.underTests else { return }
        let profiles = Self.directory
        Self.writeQueue.async { ConversationKeeper.keepIfDue(profiles: profiles) }
    }

    static func write(_ data: SessionData, to fileURL: URL, rotatingPrev: Bool = true) {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        let encoded: Data
        do { encoded = try encoder.encode(data) } catch {
            return Log.error("session", "\(fileURL.lastPathComponent) not saved: \(error.localizedDescription)")
        }
        // Keep the previous version next to the file: a one-step undo for
        // anything that mangles the canvas (notes live only here).
        let fm = FileManager.default
        if rotatingPrev, fm.fileExists(atPath: fileURL.path) {
            let prev = fileURL.appendingPathExtension("prev")
            try? fm.removeItem(at: prev)
            do { try fm.copyItem(at: fileURL, to: prev) } catch {
                Log.error("session", "\(prev.lastPathComponent) not kept: \(error.localizedDescription)")
            }
        }
        do { try encoded.write(to: fileURL, options: .atomic) } catch {
            Log.error("session", "\(fileURL.lastPathComponent) not saved: \(error.localizedDescription)")
        }
    }

    // MARK: - Profiles

    /// Duplicates the current canvas into a new profile and makes it active.
    @discardableResult
    func createProfile(named name: String, snapshot: SessionData) -> ProfileInfo {
        createProfileCopy(named: name, snapshot: snapshot).profile
    }

    /// The live canvas goes on as the new profile with its window ids; the
    /// profile being left keeps its copy under fresh ids (26.12: both shared
    /// them, and a note's journal, a terminal's scrollback and its Codex
    /// binding in one profile were the other's too, and deleting one took
    /// the other's scrollback). Scrollback and Codex bindings are copied
    /// here; `ids` (old id -> fresh id) is for what the caller keeps per window.
    func createProfileCopy(named name: String, snapshot: SessionData) -> (profile: ProfileInfo, ids: [String: String]) {
        let left = snapshot.withFreshIDs()
        let bindings = loadCodexBindings()
        writeCodexBindings(Dictionary(bindings.compactMap { k, v in left.ids[k].map { ($0, v) } }, uniquingKeysWith: { a, _ in a }))
        save(left.data) // the profile being left keeps its latest state
        copyScrollbacks(left.ids)
        let p = ProfileInfo(id: UUID().uuidString, name: name)
        meta.profiles.append(p)
        meta.active = p.id
        saveMeta()
        writeCodexBindings(bindings)
        keepPrev = false
        save(snapshot) // and the new one starts as an exact copy
        return (p, left.ids)
    }

    /// Each window's scrollback under its fresh id too; after the saves
    /// already on their way (same serial queue).
    func copyScrollbacks(_ ids: [String: String]) {
        let pairs = ids.map { (from: Self.scrollbackURL(for: $0.key), to: Self.scrollbackURL(for: $0.value)) }
        Self.scrollbackQueue.async {
            let fm = FileManager.default
            for pair in pairs where fm.fileExists(atPath: pair.from.path) {
                try? fm.removeItem(at: pair.to)
                do { try fm.copyItem(at: pair.from, to: pair.to) } catch {
                    Log.error("session", "scrollback not copied for the new profile: \(error.localizedDescription)")
                }
            }
        }
    }

    /// Window ids saved in the other profiles: their scrollback is not ours to delete.
    private func windowIDsOfOtherProfiles() -> Set<String> {
        var ids = Set<String>()
        for p in meta.profiles where p.id != meta.active {
            guard let data = try? Data(contentsOf: Self.profileURL(p.id)),
                  let saved = try? JSONDecoder().decode(SessionData.self, from: data) else { continue }
            ids.formUnion(saved.windows.map(\.id))
        }
        return ids
    }

    /// Saves the current canvas into the active profile, then activates the
    /// given one. The caller rebuilds the canvas from `load()`.
    func switchProfile(to id: String, saving snapshot: SessionData) -> Bool {
        guard id != meta.active, meta.profiles.contains(where: { $0.id == id }) else { return false }
        save(snapshot)
        meta.active = id
        saveMeta()
        return true
    }

    func renameActiveProfile(to name: String) {
        guard let i = meta.profiles.firstIndex(where: { $0.id == meta.active }) else { return }
        meta.profiles[i].name = name
        saveMeta()
    }

    /// Deletes the active profile and activates the given one. The pending
    /// autosave is cancelled so it cannot resurrect the deleted file.
    func deleteActiveProfile(switchingTo id: String) -> Bool {
        guard meta.profiles.count > 1, id != meta.active,
              meta.profiles.contains(where: { $0.id == id }) else { return false }
        saveTimer?.invalidate()
        saveTimer = nil
        pendingProvider = nil
        Self.writeQueue.sync {} // a write on its way would bring the file back
        // The profile's scrollback files go with it, or every deleted
        // profile leaves 256 KB per window behind forever.
        // Only the windows no other profile has (profiles copied before
        // 26.12 share window ids).
        if let data = load() {
            let others = windowIDsOfOtherProfiles()
            for w in data.windows where !others.contains(w.id) { deleteScrollback(for: w.id) }
        }
        try? FileManager.default.removeItem(at: fileURL)
        try? FileManager.default.removeItem(at: fileURL.appendingPathExtension("prev"))
        try? FileManager.default.removeItem(at: codexBindingsURL)
        // Read before the mutation: `meta` read inside the closure that
        // mutates it was an exclusivity trap (Delete Profile crashed).
        let deleted = meta.active
        meta.profiles.removeAll { $0.id == deleted }
        meta.active = id
        saveMeta()
        return true
    }

    /// Finds a profile by id or (case-insensitive) name.
    func profile(matching query: String) -> ProfileInfo? {
        meta.profiles.first { $0.id == query }
            ?? meta.profiles.first { $0.name.lowercased() == query.lowercased() }
    }

    // MARK: - Scrollback

    /// Raw terminal output (the pane's 1 MB ring), one file per window id,
    /// written periodically and on quit. A restored terminal replays its file
    /// so the canvas looks the way it was left, not like a wall of blank
    /// prompts. Lives outside the JSON: binary, and large enough to keep out
    /// of every debounced save.
    private static var scrollbackDirectory: URL {
        directory.appendingPathComponent("scrollback", isDirectory: true)
    }

    private static func scrollbackURL(for id: String) -> URL {
        let safe = String(id.unicodeScalars.map {
            CharacterSet.alphanumerics.contains($0) || $0 == "-" ? Character($0) : "_"
        })
        return scrollbackDirectory.appendingPathComponent((safe.isEmpty ? "w" : safe) + ".bin")
    }

    /// Serial: an append and a compacting rewrite of the same file from two
    /// heartbeats must never interleave.
    static let scrollbackQueue = DispatchQueue(label: "qeepl.scrollback", qos: .utility)

    /// Ring size the files are trimmed to on load and compacted around.
    /// 1 MB since 0.4.218 (256 KB before): a Claude conversation is mostly
    /// redraws, and 256 KB came back as a few screens after each restart.
    static let scrollbackCap = 1_048_576

    func saveScrollback(_ data: Data, for id: String) {
        try? FileManager.default.createDirectory(at: Self.scrollbackDirectory,
                                                 withIntermediateDirectories: true)
        try? data.write(to: Self.scrollbackURL(for: id), options: .atomic)
    }

    /// Appends only what the terminal printed since the last save. The file
    /// then holds a continuous stream longer than the ring; it is compacted
    /// (rewritten as the ring) once it doubles, and trimmed on load. Before:
    /// any byte of output rewrote the full 256 KB ring every 30 s: up to
    /// ~7 GB a day of SSD writes with ten busy agents.
    func appendScrollback(_ delta: Data, for id: String) {
        let url = Self.scrollbackURL(for: id)
        if let h = try? FileHandle(forWritingTo: url) {
            defer { try? h.close() }
            _ = try? h.seekToEnd()
            try? h.write(contentsOf: delta)
        } else {
            saveScrollback(delta, for: id)
        }
    }

    func scrollbackSize(for id: String) -> Int {
        ((try? FileManager.default.attributesOfItem(atPath: Self.scrollbackURL(for: id).path))?[.size]
            as? NSNumber)?.intValue ?? 0
    }

    func loadScrollback(for id: String) -> Data? {
        guard let all = try? Data(contentsOf: Self.scrollbackURL(for: id)) else { return nil }
        guard all.count > Self.scrollbackCap else { return all }
        // An appended file runs longer than the ring: keep its tail, starting
        // at a line break so the replay does not open mid escape sequence.
        var tail = Data(all.suffix(Self.scrollbackCap))
        if let nl = tail.prefix(65_536).firstIndex(of: 0x0A) {
            tail = Data(tail[(nl + 1)...])
        }
        return tail
    }

    /// When the terminal last printed (the heartbeat writes its ring within
    /// 30 s of output): the restore-side session matching keys off this.
    func scrollbackMtime(for id: String) -> Date? {
        (try? FileManager.default.attributesOfItem(atPath: Self.scrollbackURL(for: id).path))?[.modificationDate] as? Date
    }

    func deleteScrollback(for id: String) {
        // Through the write queue: a save still in flight for this window
        // would otherwise recreate the file right after the delete.
        let url = Self.scrollbackURL(for: id)
        Self.scrollbackQueue.async {
            try? FileManager.default.removeItem(at: url)
        }
    }

    private func saveMeta() {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        guard let data = try? encoder.encode(meta) else { return }
        try? data.write(to: Self.metaURL, options: .atomic)
    }
}

// MARK: - Exact Codex conversation bindings

extension SessionStore {
    private struct CodexBindings: Codable {
        var version = 1
        var bindings: [String: String]
    }

    private var codexBindingsURL: URL {
        Self.directory.appendingPathComponent("profile-\(activeProfileID)-codex-bindings.json")
    }

    fileprivate func loadCodexBindings() -> [String: String] {
        guard let data = try? Data(contentsOf: codexBindingsURL),
              let saved = try? JSONDecoder().decode(CodexBindings.self, from: data), saved.version == 1 else { return [:] }
        return saved.bindings
    }

    fileprivate func writeCodexBindings(_ bindings: [String: String]) {
        guard !bindings.isEmpty || FileManager.default.fileExists(atPath: codexBindingsURL.path) else { return }
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        do {
            try encoder.encode(CodexBindings(bindings: bindings)).write(to: codexBindingsURL, options: .atomic)
        } catch {
            Log.error("session", "cannot save verified Codex bindings: \(error.localizedDescription)")
        }
    }

    private func persistVerifiedCodexBindings(_ data: SessionData, home: URL) {
        let previous = loadCodexBindings()
        let liveIDs = Set(data.windows.filter { $0.type == "terminal" }.map(\.id))
        var bindings = previous.filter { liveIDs.contains($0.key) }
        for window in data.windows where window.type == "terminal" {
            guard let command = window.resume, let id = Self.codexResumeID(command),
                  Self.codexResumeEligibility(id: id, home: home) == true else { continue }
            bindings[window.id] = command
        }
        guard bindings != previous else { return }
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        do {
            try encoder.encode(CodexBindings(bindings: bindings)).write(to: codexBindingsURL, options: .atomic)
        } catch {
            Log.error("session", "cannot save verified Codex bindings: \(error.localizedDescription)")
        }
    }

    /// Bad launch argv can survive an in-process /resume. The separate file
    /// survives older Qeepl builds overwriting both the profile and its .prev.
    /// A verified explicit user UUID supersedes the binding; uncertain state
    /// may only reuse a verified conversation for this exact window.
    func preserveCodexConversations(_ wins: inout [SessionWindow], home: URL) {
        var fallback: (bindings: [String: String], saved: [SessionWindow], previous: [SessionWindow])?
        for i in wins.indices {
            guard let command = wins[i].resume, command.hasPrefix("codex resume ") else { continue }
            let eligibility = Self.codexResumeID(command).flatMap { Self.codexResumeEligibility(id: $0, home: home) }
            guard eligibility != true else { continue }
            if fallback == nil {
                let prior = (try? Data(contentsOf: fileURL.appendingPathExtension("prev")))
                    .flatMap { try? JSONDecoder().decode(SessionData.self, from: $0) }
                fallback = (loadCodexBindings(), load()?.windows ?? [], prior?.windows ?? [])
            }
            let choices = [fallback?.bindings[wins[i].id],
                           fallback?.saved.first(where: { $0.id == wins[i].id })?.resume,
                           fallback?.previous.first(where: { $0.id == wins[i].id })?.resume]
            if let known = choices.compactMap({ $0 }).first(where: {
                guard let id = Self.codexResumeID($0) else { return false }
                return Self.codexResumeEligibility(id: id, home: home) == true
            }) {
                wins[i].resume = known
            } else if eligibility == false || command == "codex resume --last" {
                wins[i].resume = nil
            }
        }
    }

    private static func codexResumeID(_ command: String?) -> String? {
        guard let command, command.hasPrefix("codex resume "),
              let last = command.split(separator: " ").last,
              UUID(uuidString: String(last)) != nil else { return nil }
        return last.lowercased()
    }

    private static var codexEligibilityCache: [String: (at: Date, value: Bool?)] = [:]

    private static func codexResumeEligibility(id: String, home: URL) -> Bool? {
        let dir = home.appendingPathComponent(".codex/sessions")
        let key = dir.path + "|" + id
        // Session origin is immutable. Retry only unknown/missing metadata;
        // known UUIDs must not trigger another disk walk on the save path.
        if let cached = codexEligibilityCache[key],
           cached.value != nil || Date().timeIntervalSince(cached.at) < 30 {
            return cached.value
        }
        var result: Bool?
        if let url = CodexSessionIndex.shared.file(id: id, in: dir) {
            result = codexTranscriptEligibility(url, id: id)
        }
        codexEligibilityCache[key] = (Date(), result)
        return result
    }

    /// Codex writes subagent and headless rollouts beside user conversations.
    /// Verify the origin of an explicit UUID before it can replace a saved
    /// user conversation. nil means absent or unrecognized metadata.
    private static func codexTranscriptEligibility(_ url: URL, id: String) -> Bool? {
        guard let file = try? FileHandle(forReadingFrom: url) else { return nil }
        defer { try? file.close() }
        var header = Data()
        // Read only session_meta, never the full (potentially huge) transcript.
        // Oversized or incomplete metadata is unproven and is skipped safely.
        while header.count < 1_048_576 {
            guard let bytes = try? file.read(upToCount: 16_384), !bytes.isEmpty else { return nil }
            if let newline = bytes.firstIndex(of: 0x0a) {
                header.append(bytes.prefix(upTo: newline))
                guard let event = try? JSONSerialization.jsonObject(with: header) as? [String: Any],
                      event["type"] as? String == "session_meta",
                      let payload = event["payload"] as? [String: Any],
                      let sessionID = payload["id"] as? String, sessionID.lowercased() == id.lowercased() else { return nil }
                if payload["parent_thread_id"] != nil || payload["thread_source"] as? String == "subagent"
                    || (payload["source"] as? [String: Any])?["subagent"] != nil { return false }
                guard let source = payload["source"] as? String else { return nil }
                if source == "exec" { return false }
                if let kind = payload["thread_source"] as? String { return kind == "user" ? true : nil }
                return source == "cli" || source == "vscode" ? true : nil
            }
            header.append(bytes)
        }
        return nil
    }

}

/// Codex conversations by id, from one walk of `~/.codex/sessions`. A walk
/// for every unknown id, every 30 s, ran on main with the saves (26.12): the
/// first lookup walks once; a later miss looks only in the folders of the
/// last days (`YYYY/MM/DD`, where a new conversation lands) and walks the
/// rest again off main.
final class CodexSessionIndex: @unchecked Sendable {
    static let shared = CodexSessionIndex()
    /// A miss walks again at most this often.
    static let rewalkAfter: TimeInterval = 10

    private let lock = NSLock()
    private let queue = DispatchQueue(label: "qeepl.codex-index", qos: .utility)
    private var files: [String: [String: URL]] = [:]
    private var walkedAt: [String: Date] = [:]
    private var walking = Set<String>()
    /// Walks done, for tests.
    private(set) var walks = 0

    /// The rollout file of conversation `id` (a lowercased UUID) under `dir`.
    func file(id: String, in dir: URL, now: Date = Date()) -> URL? {
        let key = dir.path
        lock.lock()
        if let known = files[key] {
            if let hit = known[id] { lock.unlock(); return hit }
            let again = !walking.contains(key)
                && now.timeIntervalSince(walkedAt[key] ?? .distantPast) > Self.rewalkAfter
            if again { walking.insert(key) }
            lock.unlock()
            if again { queue.async { self.walk(dir) } }
            guard let recent = Self.recentFile(id: id, in: dir, now: now) else { return nil }
            lock.lock()
            files[key]?[id] = recent
            lock.unlock()
            return recent
        }
        lock.unlock()
        walk(dir)
        lock.lock()
        defer { lock.unlock() }
        return files[key]?[id]
    }

    /// The day folders of yesterday, today and tomorrow (time zones).
    private static func recentFile(id: String, in dir: URL, now: Date) -> URL? {
        let calendar = Calendar(identifier: .gregorian)
        for shift in [0, -1, 1] {
            guard let day = calendar.date(byAdding: .day, value: shift, to: now) else { continue }
            let c = calendar.dateComponents([.year, .month, .day], from: day)
            guard let y = c.year, let m = c.month, let d = c.day else { continue }
            let folder = dir.appendingPathComponent(String(format: "%04d/%02d/%02d", y, m, d))
            let names = (try? FileManager.default.contentsOfDirectory(atPath: folder.path)) ?? []
            if let name = names.first(where: { $0.hasSuffix(".jsonl") && $0.lowercased().hasSuffix(id + ".jsonl") }) {
                return folder.appendingPathComponent(name)
            }
        }
        return nil
    }

    /// Tests: the walks asked for have ended.
    func settle() { queue.sync {} }

    private func walk(_ dir: URL) {
        var found: [String: URL] = [:]
        if let walker = FileManager.default.enumerator(at: dir, includingPropertiesForKeys: nil, options: [.skipsHiddenFiles]) {
            for case let url as URL in walker where url.pathExtension == "jsonl" {
                // rollout-<time>-<id>.jsonl
                let name = url.deletingPathExtension().lastPathComponent.lowercased()
                guard name.count >= 36 else { continue }
                found[String(name.suffix(36))] = url
            }
        }
        lock.lock()
        files[dir.path] = found
        walkedAt[dir.path] = Date()
        walking.remove(dir.path)
        walks += 1
        lock.unlock()
    }
}
