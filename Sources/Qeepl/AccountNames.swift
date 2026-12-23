import Foundation

/// The name of the Claude subscription a status line shows (17.12). Claude's
/// profile folders are logged into whichever account the person signed in
/// with there, whatever the folders are called: on the Air `~/.claude-Project`
/// held the person's own account and `~/.claude` the company's, and the line
/// named the folders ("Claude Project" over the person's own Claude). Renaming
/// the preset ("Claude Boss" to "Claude Logic7") changed nothing either.
///
/// So the name follows the account (`oauthAccount.accountUuid` in the folder's
/// `.claude.json`) and comes from the presets that start Claude with it, on
/// both Macs: a name the person gave a preset beats one Qeepl made up from a
/// folder, plain `claude` beats another folder's name, and of two names of the
/// same kind the later one counts. Each Mac sends the other only its own names
/// (`wire`, remote `account-names`).
final class AccountNames {
    struct Entry: Codable, Equatable {
        var name: String
        /// 2: a name the person gave the preset; 1: plain `claude`; 0: a folder's name.
        var rank: Int
        /// When this Mac's presets first gave it, seconds since 1970.
        var at: Double
    }

    static let shared = AccountNames()
    /// This Mac's names changed: the other Mac hears them.
    static let didChange = Notification.Name("QeeplAccountNamesChanged")

    let url: URL
    let home: String
    /// The presets, and when their file last changed.
    var presets: () -> (list: [TerminalPreset], changed: Date) = {
        let p = TerminalPresets.shared
        let changed = (try? FileManager.default.attributesOfItem(atPath: p.url.path))?[.modificationDate] as? Date
        return (p.presets, changed ?? Date())
    }
    private(set) var own: [String: Entry] = [:]
    private(set) var peers: [String: [String: Entry]] = [:]
    /// `.claude.json` is rewritten all the time and runs to hundreds of KB:
    /// read again at most this often.
    static var recheck: TimeInterval = 30
    private var accounts: [String: (checked: Date, stamp: Date, uuid: String?)] = [:]

    private struct Stored: Codable {
        var own: [String: Entry]
        var peers: [String: [String: Entry]]
    }

    init(url: URL = SessionStore.directory.appendingPathComponent("account-names.json"), home: String = NSHomeDirectory()) {
        self.url = url
        self.home = home
        if let data = try? Data(contentsOf: url), let stored = try? JSONDecoder().decode(Stored.self, from: data) {
            own = stored.own
            peers = stored.peers
        }
    }

    // MARK: Folders and accounts

    /// The folder a preset's command runs Claude with: "" for Claude's own
    /// (`~/.claude`), nil for a command that does not start Claude.
    static func configDir(of command: String) -> String? {
        var dir = ""
        for word in command.split(separator: " ").map(String.init) {
            if word.hasPrefix("CLAUDE_CONFIG_DIR=") {
                dir = String(word.dropFirst("CLAUDE_CONFIG_DIR=".count)).trimmingCharacters(in: CharacterSet(charactersIn: "\"'"))
                continue
            }
            if word == "env" || (word.contains("=") && !word.hasPrefix("-")) { continue }
            return (word as NSString).lastPathComponent == "claude" ? dir : nil
        }
        return nil
    }

    var standardFolder: String { (home as NSString).appendingPathComponent(".claude") }

    /// The folder itself, `~/.claude` for "" or none.
    func folder(_ dir: String?) -> String {
        guard var path = dir, !path.isEmpty else { return standardFolder }
        if path.hasPrefix("~") { path = home + path.dropFirst() }
        return URL(fileURLWithPath: path).standardizedFileURL.path
    }

    /// The name Qeepl makes up for a folder, as in the presets it seeds.
    func madeUpName(_ folder: String) -> String {
        guard folder != standardFolder else { return "Claude" }
        let words = (folder as NSString).lastPathComponent.drop { $0 == "." }
            .split(whereSeparator: { "-_. ".contains($0) })
            .map { $0.prefix(1).uppercased() + $0.dropFirst() }
        return words.joined(separator: " ")
    }

    /// The account a Claude folder is signed in to.
    func account(ofFolder folder: String, now: Date = Date()) -> String? {
        let file = folder == standardFolder
            ? (home as NSString).appendingPathComponent(".claude.json")
            : (folder as NSString).appendingPathComponent(".claude.json")
        if let known = accounts[file], now.timeIntervalSince(known.checked) < Self.recheck { return known.uuid }
        let stamp = (try? FileManager.default.attributesOfItem(atPath: file))?[.modificationDate] as? Date ?? .distantPast
        if let known = accounts[file], known.stamp == stamp {
            accounts[file] = (now, stamp, known.uuid)
            return known.uuid
        }
        var uuid: String?
        if let data = FileManager.default.contents(atPath: file),
           let object = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
           let signedIn = object["oauthAccount"] as? [String: Any] {
            uuid = signedIn["accountUuid"] as? String
        }
        accounts[file] = (now, stamp, uuid)
        return uuid
    }

    /// The account a Claude started with this CLAUDE_CONFIG_DIR ("" for none) is signed in to.
    func account(of dir: String, now: Date = Date()) -> String? { account(ofFolder: folder(dir), now: now) }

    // MARK: Names

    /// This Mac's names, from its presets.
    func refresh(now: Date = Date()) {
        let (list, changed) = presets()
        var next: [String: Entry] = [:]
        for preset in list {
            guard let dir = Self.configDir(of: preset.command) else { continue }
            let path = folder(dir)
            guard let uuid = account(ofFolder: path, now: now) else { continue }
            let rank = preset.name != madeUpName(path) ? 2 : path == standardFolder ? 1 : 0
            if let have = next[uuid], have.rank >= rank { continue }
            // A name kept keeps its time; a new one is as old as the presets'
            // file the first time, and new from then on (a rename).
            let at = own[uuid].map { $0.name == preset.name ? $0.at : now.timeIntervalSince1970 }
                ?? changed.timeIntervalSince1970
            next[uuid] = Entry(name: preset.name, rank: rank, at: at)
        }
        guard next != own else { return }
        own = next
        save()
        NotificationCenter.default.post(name: Self.didChange, object: self)
    }

    /// What a Claude started with this folder is called; nil when its account is unknown.
    func name(ofFolder dir: String?, now: Date = Date()) -> String? {
        refresh(now: now)
        guard let uuid = account(ofFolder: folder(dir), now: now) else { return nil }
        let all = [own[uuid]] + peers.values.map { $0[uuid] }
        return all.compactMap { $0 }.max { ($0.rank, $0.at) < ($1.rank, $1.at) }?.name
    }

    // MARK: Between the Macs

    /// This Mac's names, as the other Mac gets them.
    var wire: [String: Any] {
        own.mapValues { ["name": $0.name, "rank": $0.rank, "at": $0.at] as [String: Any] }
    }

    /// The other Mac's names.
    func receive(_ names: Any?, from peer: String) {
        guard let names = names as? [String: Any] else { return }
        var got: [String: Entry] = [:]
        for (uuid, value) in names {
            guard let v = value as? [String: Any], let name = v["name"] as? String, !name.isEmpty else { continue }
            got[uuid] = Entry(name: name, rank: (v["rank"] as? NSNumber)?.intValue ?? 0,
                              at: (v["at"] as? NSNumber)?.doubleValue ?? 0)
        }
        guard peers[peer] != got else { return }
        peers[peer] = got
        save()
    }

    private func save() {
        guard let data = try? JSONEncoder().encode(Stored(own: own, peers: peers)) else { return }
        try? FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        try? data.write(to: url, options: .atomic)
    }
}
