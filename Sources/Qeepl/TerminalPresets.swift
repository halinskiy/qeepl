import Foundation

/// A command a new terminal can start with (0.4.162): the person's Claude
/// profiles instead of hunting for them with the up arrow in a long history.
struct TerminalPreset: Codable, Equatable {
    var name: String
    var command: String
}

/// `terminal-presets.json` next to the profiles. The first launch seeds the
/// defaults; after that the file is the person's (the menu's editor, IPC
/// `terminal-presets`, MCP `qeepl_terminal_preset`). Test copies follow
/// QEEPL_SUPPORT_DIR like the session.
final class TerminalPresets {
    static let shared = TerminalPresets()

    let url: URL
    private(set) var presets: [TerminalPreset]
    static let didChange = Notification.Name("QeeplTerminalPresetsChanged")

    /// What the new terminal offers: your own list with Qeepl Pro, the
    /// subscriptions found on this Mac without it (05.12). The list stays.
    var inUse: [TerminalPreset] { Licensing.pro ? presets : Self.defaults(home: NSHomeDirectory()) }

    init(url: URL = SessionStore.directory.appendingPathComponent("terminal-presets.json"),
         home: String = NSHomeDirectory()) {
        self.url = url
        if let stored = Self.read(url) {
            presets = stored
        } else {
            presets = Self.defaults(home: home)
            if !FileManager.default.fileExists(atPath: url.path) { _ = write(presets) }
        }
    }

    /// What this person can really run (only subscriptions
    /// they have, nothing they would have to set up first): Claude where
    /// ~/.claude exists, every other Claude profile folder (~/.claude-boss is
    /// "Claude Boss"), Codex, Gemini and Kimi where their folders exist.
    /// Seeded once; my Macs keep the list they already have.
    static func defaults(home: String, exists: (String) -> Bool = { FileManager.default.fileExists(atPath: $0) },
                         list: (String) -> [String] = { (try? FileManager.default.contentsOfDirectory(atPath: $0)) ?? [] })
        -> [TerminalPreset] {
        func path(_ name: String) -> String { (home as NSString).appendingPathComponent(name) }
        var presets: [TerminalPreset] = []
        if exists(path(".claude")) { presets.append(TerminalPreset(name: "Claude", command: "claude")) }
        let profiles = list(home).filter { name in
            name.hasPrefix(".claude-") && ["settings.json", "projects", "sessions"].contains { exists(path(name) + "/" + $0) }
        }.sorted()
        for folder in profiles {
            let words = folder.dropFirst(".claude-".count).split(whereSeparator: { "-_. ".contains($0) })
                .map { $0.prefix(1).uppercased() + $0.dropFirst() }
            presets.append(TerminalPreset(name: (["Claude"] + words).joined(separator: " "),
                                          command: "CLAUDE_CONFIG_DIR=\(path(folder)) claude"))
        }
        // Gemini is Antigravity CLI (agy) now; only an old Gemini CLI setup without it gets gemini.
        let gemini = exists(path(".local/bin/agy")) || exists(path(".gemini/antigravity-cli")) ? "agy" : "gemini"
        for (name, folder, command) in [("Codex", ".codex", "codex"), ("Gemini", ".gemini", gemini), ("Kimi", ".kimi", "kimi")]
        where exists(path(folder)) {
            presets.append(TerminalPreset(name: name, command: command))
        }
        return presets
    }

    func preset(named name: String) -> TerminalPreset? {
        let key = Self.key(name)
        return presets.first { Self.key($0.name) == key }
    }

    /// Adds a preset, or changes the command of the one with that name (it
    /// keeps its place). False for an empty name or command, or when the
    /// file could not be written.
    @discardableResult
    func add(name: String, command: String) -> Bool {
        let name = name.trimmingCharacters(in: .whitespacesAndNewlines)
        let command = command.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !name.isEmpty, !command.isEmpty else { return false }
        var next = presets
        if let i = next.firstIndex(where: { Self.key($0.name) == Self.key(name) }) {
            next[i] = TerminalPreset(name: name, command: command)
        } else {
            next.append(TerminalPreset(name: name, command: command))
        }
        return commit(next)
    }

    @discardableResult
    func remove(name: String) -> TerminalPreset? {
        guard let gone = preset(named: name) else { return nil }
        let next = presets.filter { Self.key($0.name) != Self.key(name) }
        return commit(next) ? gone : nil
    }

    /// The editor's whole list: rows without a name or a command are left
    /// out, a repeated name keeps its first row.
    @discardableResult
    func replaceAll(_ list: [TerminalPreset]) -> Bool {
        var seen = Set<String>(), next: [TerminalPreset] = []
        for p in list {
            let name = p.name.trimmingCharacters(in: .whitespacesAndNewlines)
            let command = p.command.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !name.isEmpty, !command.isEmpty, seen.insert(Self.key(name)).inserted else { continue }
            next.append(TerminalPreset(name: name, command: command))
        }
        return commit(next)
    }

    private func commit(_ next: [TerminalPreset]) -> Bool {
        guard next != presets else { return true }
        guard write(next) else { return false }
        presets = next
        Log.info("presets", "terminal presets: \(next.map(\.name).joined(separator: ", "))")
        NotificationCenter.default.post(name: Self.didChange, object: self)
        return true
    }

    /// How names are compared: "codex" and " Codex" are one preset.
    static func key(_ name: String) -> String {
        name.trimmingCharacters(in: .whitespacesAndNewlines).folding(options: [.caseInsensitive, .diacriticInsensitive],
                                                                     locale: nil)
    }

    private static func read(_ url: URL) -> [TerminalPreset]? {
        guard let data = try? Data(contentsOf: url) else { return nil }
        do {
            return try JSONDecoder().decode([TerminalPreset].self, from: data)
        } catch {
            // Never overwrite a list we could not read: keep it aside.
            let aside = url.deletingPathExtension()
                .appendingPathExtension("unreadable-\(Int(Date().timeIntervalSince1970)).json")
            try? FileManager.default.moveItem(at: url, to: aside)
            Log.error("presets", "unreadable \(url.lastPathComponent), moved to \(aside.lastPathComponent): \(error)")
            return nil
        }
    }

    private func write(_ list: [TerminalPreset]) -> Bool {
        do {
            try FileManager.default.createDirectory(at: url.deletingLastPathComponent(),
                                                    withIntermediateDirectories: true)
            let e = JSONEncoder()
            e.outputFormatting = [.prettyPrinted, .withoutEscapingSlashes]
            try e.encode(list).write(to: url, options: .atomic)
            return true
        } catch {
            Log.error("presets", "write failed: \(error)")
            return false
        }
    }
}

/// What the new terminal's picker shows and picks, apart from drawing.
/// Rows: "Terminal" (the plain shell) first, then the presets.
struct TerminalPresetPickerModel {
    enum Choice: Equatable {
        case preset(TerminalPreset)
        /// The plain shell: the "Terminal" row, Esc, or typing straight away.
        case shell
    }

    let presets: [TerminalPreset]
    /// Row 0 is the plain shell, row i ≥ 1 is presets[i - 1]. Enter right
    /// away starts the first preset; the shell is Esc.
    private(set) var selection: Int

    init(presets: [TerminalPreset]) {
        self.presets = presets
        selection = presets.isEmpty ? 0 : 1
    }

    var rowCount: Int { presets.count + 1 }

    mutating func step(_ delta: Int) { select(selection + delta) }
    mutating func select(_ row: Int) { selection = min(max(0, row), rowCount - 1) }

    func choice(row: Int? = nil) -> Choice {
        let r = row ?? selection
        return r >= 1 && r <= presets.count ? .preset(presets[r - 1]) : .shell
    }

    /// 1…9 pick that preset at once; past the list, nothing.
    func choice(digit: Int) -> Choice? {
        guard digit >= 1, digit <= presets.count else { return nil }
        return .preset(presets[digit - 1])
    }
}
