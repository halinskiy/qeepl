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
        guard let data = try? Data(contentsOf: fileURL) else { return nil }
        return try? JSONDecoder().decode(SessionData.self, from: data)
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
        let url = fileURL
        if wait { Self.writeQueue.sync { Self.write(data, to: url) } }
        else { Self.writeQueue.async { Self.write(data, to: url) } }
        guard !PtyKeeper.underTests else { return }
        let profiles = Self.directory
        Self.writeQueue.async { ConversationKeeper.keepIfDue(profiles: profiles) }
    }

    private static func write(_ data: SessionData, to fileURL: URL) {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        guard let encoded = try? encoder.encode(data) else { return }
        // Keep the previous version next to the file: a one-step undo for
        // anything that mangles the canvas (notes live only here).
        let fm = FileManager.default
        if fm.fileExists(atPath: fileURL.path) {
            let prev = fileURL.appendingPathExtension("prev")
            try? fm.removeItem(at: prev)
            try? fm.copyItem(at: fileURL, to: prev)
        }
        try? encoded.write(to: fileURL, options: .atomic)
    }

    // MARK: - Profiles

    /// Duplicates the current canvas into a new profile and makes it active.
    func createProfile(named name: String, snapshot: SessionData) -> ProfileInfo {
        save(snapshot) // the profile being left keeps its latest state
        let p = ProfileInfo(id: UUID().uuidString, name: name)
        meta.profiles.append(p)
        meta.active = p.id
        saveMeta()
        save(snapshot) // and the new one starts as an exact copy
        return p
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
        if let data = load() {
            for w in data.windows { deleteScrollback(for: w.id) }
        }
        try? FileManager.default.removeItem(at: fileURL)
        try? FileManager.default.removeItem(at: fileURL.appendingPathExtension("prev"))
        try? FileManager.default.removeItem(at: codexBindingsURL)
        meta.profiles.removeAll { $0.id == meta.active }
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

    private func loadCodexBindings() -> [String: String] {
        guard let data = try? Data(contentsOf: codexBindingsURL),
              let saved = try? JSONDecoder().decode(CodexBindings.self, from: data), saved.version == 1 else { return [:] }
        return saved.bindings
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
        if let walker = FileManager.default.enumerator(at: dir, includingPropertiesForKeys: nil,
                                                       options: [.skipsHiddenFiles]) {
            for case let url as URL in walker where url.pathExtension == "jsonl" {
                if url.deletingPathExtension().lastPathComponent.lowercased().hasSuffix(id) {
                    result = codexTranscriptEligibility(url, id: id)
                    break
                }
            }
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
