import AppKit
import Security

/// Shared notes (0.4.97): right-click a note > Share Note puts it on
/// notes.example.workers.dev as one readable sheet (another app's share
/// look) and copies the link. While shared, edits reach the link by
/// themselves; Stop Sharing takes the page down. The worker lives in
/// `share-worker/`. It tells of comments and viewers over one line that is
/// open only while something is shared (0.4.471): no asking by the clock.
@MainActor
final class NoteShare {
    static let shared = NoteShare()

    /// My worker: my Macs publish there.
    static let ownerEndpoint = "https://notes.example.workers.dev"
    /// Where this Mac's pages live: the person's own Cloudflare once Share
    /// Note connected it (`CloudflareShare`, 0.4.154), else my worker.
    static var endpoint: String {
        let own = UserDefaults.standard.string(forKey: CloudflareShare.endpointDefaults) ?? ""
        return own.isEmpty ? ownerEndpoint : own
    }
    private static let defaultsKey = "notes.shares"

    /// Who may write the pages: only the owner's own Macs. The key lives in
    /// this Mac's Keychain (26.12), never in the app. Until 0.4.150
    /// build-app.sh stamped it into every public build, so anyone with
    /// Qeepl could rewrite or delete my shared notes (0.4.151); until 26.12
    /// it stood in the settings, which any process of the user reads. One
    /// set with `defaults write com.empq.qeepl notes.shareKey …` (by hand, a
    /// key rotation) moves into the Keychain at the next read and leaves the
    /// settings. Without a key Share Note is not offered.
    var writeKey: String? {
        get {
            if let overrideKey { return overrideKey.isEmpty ? nil : overrideKey }
            guard let keyStore else {
                let key = UserDefaults.standard.string(forKey: Self.keyDefaults) ?? ""
                return key.isEmpty ? nil : key
            }
            if let typed = UserDefaults.standard.string(forKey: Self.keyDefaults) {
                // Gone from the settings only once the Keychain holds it.
                guard keyStore.write(typed.isEmpty ? nil : typed) else { return typed.isEmpty ? nil : typed }
                UserDefaults.standard.removeObject(forKey: Self.keyDefaults)
                Log.info("share", "the share key moved from the settings into the Keychain")
            }
            let key = keyStore.read() ?? ""
            return key.isEmpty ? nil : key
        }
        set { overrideKey = newValue ?? "" }
    }
    private var overrideKey: String?
    static let keyDefaults = "notes.shareKey"
    /// The Keychain in the app; memory in tests; nil (the settings, as
    /// before) in a test copy, which keeps its own settings.
    var keyStore: ShareKeyStore? = NoteShare.defaultKeyStore()

    static func defaultKeyStore() -> ShareKeyStore? { KeychainShareKeyStore.forApp() }

    /// A key Connect Cloudflare made: kept where `writeKey` reads it.
    func saveKey(_ key: String) {
        if let keyStore, keyStore.write(key) { return }
        UserDefaults.standard.set(key, forKey: Self.keyDefaults)
    }

    /// A second instance for tests (the app uses `shared`).
    static func makeForTesting() -> NoteShare { NoteShare() }
    var session: URLSession = .shared
    var debounce: TimeInterval = 2

    /// note id -> share id, so a re-share keeps the same link.
    private(set) var shares: [String: String] {
        get { UserDefaults.standard.dictionary(forKey: Self.defaultsKey) as? [String: String] ?? [:] }
        set { UserDefaults.standard.set(newValue, forKey: Self.defaultsKey) }
    }
    private var pending: [String: DispatchWorkItem] = [:]

    // MARK: - Comments from the link (0.4.99)

    /// A comment someone left on the shared page.
    struct Comment: Equatable {
        let id: String
        let task: String?
        let n: Int?
        let name: String
        let text: String
    }

    /// Writes comments into the note (set by the canvas); returns the ids
    /// it placed. Nil means the note is not on the canvas right now.
    var onComments: ((_ noteID: String, _ comments: [Comment]) -> [String]?)?
    private var polling = false
    /// Comment ids already in a note, waiting for the next PUT to ack them.
    private var unacked: [String: Set<String>] = [:]
    private static let importedKey = "notes.importedComments"
    private var imported: [String] {
        get { UserDefaults.standard.stringArray(forKey: Self.importedKey) ?? [] }
        set { UserDefaults.standard.set(Array(newValue.suffix(3000)), forKey: Self.importedKey) }
    }

    // MARK: - The line to the worker (0.4.471)

    /// An older worker on someone's own account has no such line: asked by
    /// the clock until it is updated, rarely.
    static let askEvery: TimeInterval = 300
    var makeSocket: ((URLRequest) -> CanvasShareSocket)?
    private(set) var link: WorkerLink?
    private var asking: Timer?

    /// Open exactly while this Mac has something shared. A test copy has the
    /// same settings as the real Qeepl and stays silent.
    func listen() {
        guard isAvailable, !shares.isEmpty, makeSocket != nil || ProcessInfo.processInfo.environment["QEEPL_SUPPORT_DIR"] == nil else {
            link?.stop()
            link = nil
            asking?.invalidate()
            asking = nil
            return
        }
        guard link == nil else { return }
        let l = WorkerLink("notes") { [weak self] in
            guard let self, var r = try? self.request(path: "/api/mac?mac=" + Self.macID), let url = r.url,
                  var parts = URLComponents(url: url, resolvingAgainstBaseURL: false) else { return nil }
            parts.scheme = parts.scheme == "http" ? "ws" : "wss"
            r.url = parts.url
            return r
        }
        if let makeSocket { l.makeSocket = makeSocket }
        // What came while there was no line.
        l.onUp = { [weak self] _ in
            self?.asking?.invalidate()
            self?.asking = nil
            self?.ask()
        }
        l.onMessage = { [weak self] m in self?.heard(m) }
        l.onMissing = { [weak self] in
            guard let self, self.asking == nil else { return }
            self.ask()
            self.asking = Timer.scheduledTimer(withTimeInterval: Self.askEvery, repeats: true) { [weak self] _ in
                MainActor.assumeIsolated { self?.ask() }
            }
        }
        link = l
        l.start()
    }

    private func ask() {
        Task { @MainActor in
            await pollComments()
            await pollPresence()
        }
    }

    /// Every Mac with the key hears of every note: only this one's count.
    func heard(_ m: [String: Any]) {
        guard let id = m["id"] as? String, let noteID = shares.first(where: { $0.value == id })?.key else { return }
        switch m["t"] as? String {
        case "comment": if let c = (m["comment"] as? [String: Any]).flatMap(Self.comment) { take([c], noteID: noteID) }
        case "viewers": onViewers?(noteID, Self.viewers(m))
        default: break
        }
    }

    /// Tells the room which line is this Mac's, so a new one replaces it.
    private static var macID: String {
        let key = "notes.macID"
        if let id = UserDefaults.standard.string(forKey: key) { return id }
        let id = UUID().uuidString
        UserDefaults.standard.set(id, forKey: key)
        return id
    }

    // MARK: - Who has the page open (0.4.109)

    struct Viewer: Equatable {
        let id: String
        /// Their tab is in front; false = a background tab or another window.
        let active: Bool
    }

    var onViewers: ((_ noteID: String, _ viewers: [Viewer]) -> Void)?
    private var pollingPresence = false

    private static func viewers(_ obj: [String: Any]) -> [Viewer] {
        ((obj["viewers"] as? [[String: Any]]) ?? []).compactMap { v in
            guard let id = v["id"] as? String else { return nil }
            return Viewer(id: id, active: (v["active"] as? Bool) ?? false)
        }
    }

    func pollPresence() async {
        guard !pollingPresence, isAvailable, !shares.isEmpty else { return }
        pollingPresence = true
        defer { pollingPresence = false }
        for (noteID, shareID) in shares {
            guard let url = URL(string: "\(Self.endpoint)/\(shareID)/presence"), WorkerBudget.spend() else { continue }
            var req = URLRequest(url: url, cachePolicy: .reloadIgnoringLocalCacheData, timeoutInterval: 8)
            req.httpMethod = "GET"
            guard let (data, response) = try? await session.data(for: req),
                  (response as? HTTPURLResponse)?.statusCode == 200,
                  let obj = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else { continue }
            onViewers?(noteID, Self.viewers(obj))
        }
    }

    func pollComments() async {
        guard !polling, isAvailable, !shares.isEmpty else { return }
        polling = true
        defer { polling = false }
        for (noteID, shareID) in shares {
            guard WorkerBudget.spend(), let list = try? await fetchComments(shareID: shareID), !list.isEmpty else { continue }
            take(list, noteID: noteID)
        }
    }

    /// Places new comments in the note; re-acks ones already placed.
    func take(_ list: [Comment], noteID: String) {
        var done = Set(imported)
        let fresh = list.filter { !done.contains($0.id) }
        let stale = list.filter { done.contains($0.id) }.map(\.id)
        var toAck = Set(stale)
        if !fresh.isEmpty, let placed = onComments?(noteID, fresh) {
            toAck.formUnion(placed)
            done.formUnion(placed)
            imported = Array(imported + placed)
            Log.info("share", "note \(noteID.prefix(8)): \(placed.count) comment(s) from the link")
        }
        guard !toAck.isEmpty else { return }
        unacked[noteID, default: []].formUnion(toAck)
        // An import edits the note, which schedules the PUT; a re-ack alone
        // needs one of its own.
        if fresh.isEmpty { flushNow(noteID: noteID) }
    }

    private var payloadProviders: [String: () -> Payload?] = [:]

    private func flushNow(noteID: String) {
        guard let shareID = shares[noteID], let p = payloadProviders[noteID]?(), WorkerBudget.spend() else { return }
        Task { @MainActor in try? await self.put(shareID: shareID, noteID: noteID, p) }
    }

    func fetchComments(shareID: String) async throws -> [Comment] {
        let req = try request(path: "/api/notes/\(shareID)/comments")
        let (data, response) = try await session.data(for: req)
        try Self.check(response)
        let obj = try JSONSerialization.jsonObject(with: data) as? [String: Any]
        return ((obj?["comments"] as? [[String: Any]]) ?? []).compactMap(Self.comment)
    }

    private static func comment(_ c: [String: Any]) -> Comment? {
        guard let id = c["id"] as? String, let text = c["text"] as? String else { return nil }
        return Comment(id: id, task: c["task"] as? String, n: c["n"] as? Int,
                       name: (c["name"] as? String) ?? "Guest", text: text)
    }

    /// This Mac has a key to write the pages with.
    var isSetUp: Bool { writeKey != nil }
    /// Disconnect in Settings stops sharing and keeps the key and every link,
    /// as the bot's Disconnect keeps its token (05.12).
    static let enabledDefaults = "notes.shareEnabled"
    var storedEnabled: Bool { UserDefaults.standard.object(forKey: Self.enabledDefaults) as? Bool ?? true }
    /// Sharing is Qeepl Pro (05.12): the choice stays when Pro ends.
    var isEnabled: Bool { storedEnabled && Licensing.pro }
    /// Sharing works here now: set up and not disconnected.
    var isAvailable: Bool { isSetUp && isEnabled }

    /// Disconnected, nothing leaves this Mac: no edits, no comments, no
    /// viewers; the pages stay as they were. Connected again, the notes
    /// edited meanwhile go up at once.
    func setEnabled(_ on: Bool) {
        UserDefaults.standard.set(on, forKey: Self.enabledDefaults)
        apply()
    }

    /// Pro began or ended.
    func accessChanged() { apply() }

    /// Whether this Mac shares right now, as last applied.
    private var sending: Bool?

    private func apply() {
        let on = isEnabled
        let was = sending
        sending = on
        CanvasShare.shared.accessChanged()
        listen()
        if on {
            // Back on: what changed meanwhile goes up now.
            guard was == false else { return }
            for (noteID, payload) in payloadProviders where shares[noteID] != nil {
                noteChanged(noteID: noteID, payload: payload)
            }
        } else {
            for work in pending.values { work.cancel() }
            pending = [:]
            guard was != false else { return }
            for noteID in shares.keys { onViewers?(noteID, []) }
        }
        if was != nil { Log.info("share", on ? "sharing on" : "sharing off") }
    }

    func isShared(_ noteID: String) -> Bool { shares[noteID] != nil }

    func url(for noteID: String) -> URL? {
        shares[noteID].flatMap { URL(string: "\(Self.endpoint)/\($0)") }
    }

    struct Payload {
        let text: String
        let title: String
        let color: String
        let created: Date
        /// Task text -> when it appeared and last changed (0.4.114).
        var times: [String: (created: Date, updated: Date)] = [:]
        /// Task text -> `TaskEstimate.wire` (0.4.164): the bar under the task in work.
        var est: [String: [Double]] = [:]
    }

    /// Publishes (or refreshes) the note and returns its link.
    func share(noteID: String, _ payload: Payload) async throws -> URL {
        let shareID = shares[noteID] ?? Self.newShareID()
        WorkerBudget.person()
        try await put(shareID: shareID, noteID: noteID, payload)
        shares[noteID] = shareID
        listen()
        Log.info("share", "note \(noteID.prefix(8)) shared as \(shareID)")
        Telemetry.shared.track("note_share", ["chars": payload.text.count])
        return URL(string: "\(Self.endpoint)/\(shareID)")!
    }

    func unshare(noteID: String) async throws {
        guard let shareID = shares[noteID] else { return }
        pending.removeValue(forKey: noteID)?.cancel()
        var req = try request(path: "/api/notes/\(shareID)")
        req.httpMethod = "DELETE"
        WorkerBudget.person()
        let (_, response) = try await session.data(for: req)
        try Self.check(response)
        shares.removeValue(forKey: noteID)
        payloadProviders[noteID] = nil
        listen()
        onViewers?(noteID, [])
        Log.info("share", "note \(noteID.prefix(8)) unshared (\(shareID))")
        Telemetry.shared.track("note_unshare")
    }

    /// A shared note was edited: push the new text after a short pause.
    func noteChanged(noteID: String, payload: @escaping () -> Payload?) {
        guard let shareID = shares[noteID] else { return }
        payloadProviders[noteID] = payload
        guard isEnabled else { return }
        push(noteID: noteID, shareID: shareID, after: debounce, payload: payload)
    }

    private func push(noteID: String, shareID: String, after: TimeInterval, payload: @escaping () -> Payload?) {
        pending[noteID]?.cancel()
        let work = DispatchWorkItem { [weak self] in
            guard let self, self.shares[noteID] == shareID, let p = payload() else { return }
            self.pending[noteID] = nil
            // Today's requests are spent: the page gets the latest text tomorrow.
            guard WorkerBudget.spend() else {
                return self.push(noteID: noteID, shareID: shareID, after: WorkerBudget.untilTomorrow(), payload: payload)
            }
            Task { @MainActor in
                do { try await self.put(shareID: shareID, noteID: noteID, p) }
                catch { Log.warn("share", "note \(noteID.prefix(8)) update failed: \(error.localizedDescription)") }
            }
        }
        pending[noteID] = work
        DispatchQueue.main.asyncAfter(deadline: .now() + after, execute: work)
    }

    /// An answer confirmed with Return in a shared note: up now, no pause,
    /// and the caller learns whether the page got it (0.4.105).
    func pushNow(noteID: String, _ payload: Payload) async throws {
        guard let shareID = shares[noteID], isEnabled else { return }
        pending.removeValue(forKey: noteID)?.cancel()
        WorkerBudget.person()
        try await put(shareID: shareID, noteID: noteID, payload)
    }

    // MARK: - HTTP

    struct Failure: LocalizedError {
        let message: String
        var errorDescription: String? { message }
    }

    private func request(path: String) throws -> URLRequest {
        guard let writeKey else { throw Failure(message: L("sharing is not set up on this Mac yet: Share Note in a note's menu connects a Cloudflare account")) }
        // The endpoint is a setting a person can edit (0.4.171: no crash).
        guard let url = URL(string: Self.endpoint + path) else { throw Failure(message: "the share address is not a valid URL: \(Self.endpoint)") }
        var req = URLRequest(url: url, timeoutInterval: 15)
        req.setValue("Bearer \(writeKey)", forHTTPHeaderField: "Authorization")
        req.setValue("application/json", forHTTPHeaderField: "Content-Type")
        return req
    }

    private func put(shareID: String, noteID: String, _ p: Payload) async throws {
        var req = try request(path: "/api/notes/\(shareID)")
        req.httpMethod = "PUT"
        let iso = ISO8601DateFormatter.shared
        // Comments now in the text leave the page's waiting list.
        let ack = Array(unacked[noteID] ?? [])
        let times = p.times.mapValues { [iso.string(from: $0.created), iso.string(from: $0.updated)] }
        req.httpBody = try JSONSerialization.data(withJSONObject: [
            "text": p.text, "title": p.title, "color": p.color,
            "created": iso.string(from: p.created), "author": NSFullUserName(),
            "ack": ack, "times": times, "est": p.est, "colors": Self.colors,
        ])
        let (_, response) = try await session.data(for: req)
        try Self.check(response)
        if !ack.isEmpty { unacked[noteID]?.subtract(ack) }
    }

    /// The theme's accents, dark and light: the page wears them as the note does (0.4.470).
    static var colors: [String: [String]] {
        func pair(_ c: ColorPair) -> [String] { [hex(c.dark), hex(c.light)] }
        let t = ColorTheme.current
        return ["primary": pair(t.primary), "action": pair(t.action), "secondary": pair(t.secondary), "secondarySoft": pair(t.secondarySoft)]
    }

    private static func hex(_ c: NSColor) -> String {
        let c = c.usingColorSpace(.sRGB) ?? c
        return String(format: "#%02x%02x%02x", Int((c.redComponent * 255).rounded()), Int((c.greenComponent * 255).rounded()), Int((c.blueComponent * 255).rounded()))
    }

    private static func check(_ response: URLResponse) throws {
        guard let http = response as? HTTPURLResponse else { throw Failure(message: L("no response")) }
        guard (200..<300).contains(http.statusCode) else { throw Failure(message: "server answered \(http.statusCode)") }
    }

    /// 22 url-safe characters, 128 random bits: links cannot be guessed.
    static func newShareID() -> String {
        var bytes = [UInt8](repeating: 0, count: 16)
        _ = SecRandomCopyBytes(kSecRandomDefault, bytes.count, &bytes)
        return Data(bytes).base64EncodedString()
            .replacingOccurrences(of: "+", with: "-")
            .replacingOccurrences(of: "/", with: "_")
            .replacingOccurrences(of: "=", with: "")
    }
}

/// Where a secret is kept (26.12): the share key, the bot's owner, the map's write key.
protocol ShareKeyStore: AnyObject {
    func read() -> String?
    /// Nil deletes it; false when it could not be kept.
    func write(_ key: String?) -> Bool
}

extension ShareKeyStore {
    /// The value, after one move from the settings where an older Qeepl kept
    /// it (26.12): the settings count only while this store holds none, and
    /// lose it once the store has it. A value written there later is
    /// dropped: any process of the user can write the settings.
    func readMoving(_ key: String, area: String, _ value: (Any) -> String?) -> String? {
        if let left = UserDefaults.standard.object(forKey: key) {
            let held = read()
            // The Keychain could not be read: the settings' copy for now,
            // moved at a read that works.
            if (self as? KeychainShareKeyStore)?.unreadable == true { return value(left) }
            if held == nil, let v = value(left) {
                // Gone from the settings only once the store holds it.
                guard write(v) else { return v }
                Log.info(area, "\(key) moved from the settings into the Keychain")
            } else {
                Log.warn(area, "\(key) in the settings was ignored: the Keychain keeps it")
            }
            UserDefaults.standard.removeObject(forKey: key)
        }
        return read()
    }
}

final class MemoryShareKeyStore: ShareKeyStore {
    var key: String?
    func read() -> String? { key }
    func write(_ key: String?) -> Bool { self.key = key; return true }
}

/// A generic password of this Mac's Keychain, read once and then kept in memory.
final class KeychainShareKeyStore: ShareKeyStore {
    static let service = "com.empq.qeepl.share"
    static let account = "write-key"
    let service: String, account: String
    /// What it keeps and where the log says so.
    let what: String, area: String
    private var cached: String??
    /// A read that failed for another reason than "not there" (the Keychain
    /// locked, its prompt dismissed) is no "no key": it was kept as one until
    /// Qeepl restarted, and shared notes stopped without a word (26.12
    /// re-review). Asked again after this long, not at every read: Settings
    /// reads it every 2 s, and a locked Keychain can ask the person each time.
    static let retryAfter: TimeInterval = 30
    private var failedAt: Date?
    /// The last read failed (not "not there"): what it keeps is unknown, so
    /// nobody makes a new one in its place.
    var unreadable: Bool { cached == nil && failedAt != nil }
    /// The Keychain's calls; tests put their own (they never touch the Keychain).
    var copyMatching: (CFDictionary, UnsafeMutablePointer<CFTypeRef?>?) -> OSStatus = SecItemCopyMatching
    var now: () -> Date = Date.init

    init(service: String = KeychainShareKeyStore.service, account: String = KeychainShareKeyStore.account,
         what: String = "the share key", area: String = "share") {
        self.service = service
        self.account = account
        self.what = what
        self.area = area
    }

    /// The Keychain in the app; memory in tests; nil (the settings, as
    /// before) in a test copy, which keeps its own settings.
    static func forApp(service: String = KeychainShareKeyStore.service, account: String = KeychainShareKeyStore.account,
                       what: String = "the share key", area: String = "share") -> ShareKeyStore? {
        if NSClassFromString("XCTestCase") != nil { return MemoryShareKeyStore() }
        if ProcessInfo.processInfo.environment["QEEPL_SUPPORT_DIR"] != nil { return nil }
        return KeychainShareKeyStore(service: service, account: account, what: what, area: area)
    }

    private var query: [String: Any] {
        [kSecClass as String: kSecClassGenericPassword, kSecAttrService as String: service, kSecAttrAccount as String: account]
    }

    func read() -> String? {
        if let cached { return cached }
        if let failedAt, now().timeIntervalSince(failedAt) < Self.retryAfter { return nil }
        var q = query
        q[kSecReturnData as String] = true
        q[kSecMatchLimit as String] = kSecMatchLimitOne
        // A second try never puts the Keychain's question on screen again:
        // the person answered it once (or the Keychain is locked), and a
        // prompt every 30 s while Settings is open would be worse than
        // sharing waiting for the next launch.
        if failedAt != nil { q[kSecUseAuthenticationUI as String] = kSecUseAuthenticationUISkip }
        var out: CFTypeRef?
        let status = copyMatching(q as CFDictionary, &out)
        guard status == errSecSuccess || status == errSecItemNotFound else {
            failedAt = now()
            Log.warn(area, "\(what) could not be read from the Keychain (\(status)): asked again in \(Int(Self.retryAfter)) s")
            return nil
        }
        failedAt = nil
        let key = status == errSecSuccess ? (out as? Data).flatMap { String(data: $0, encoding: .utf8) } : nil
        cached = .some(key)
        return key
    }

    func write(_ key: String?) -> Bool {
        let gone = SecItemDelete(query as CFDictionary)
        guard gone == errSecSuccess || gone == errSecItemNotFound else {
            Log.warn(area, "\(what) could not be replaced in the Keychain (\(gone))")
            return false
        }
        cached = .some(nil)
        failedAt = nil
        guard let key, !key.isEmpty else { return true }
        var add = query
        add[kSecValueData as String] = Data(key.utf8)
        let status = SecItemAdd(add as CFDictionary, nil)
        guard status == errSecSuccess else {
            Log.warn(area, "\(what) could not be kept in the Keychain (\(status))")
            return false
        }
        cached = .some(key)
        return true
    }
}
