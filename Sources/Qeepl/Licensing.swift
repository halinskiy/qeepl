import AppKit
import CryptoKit

/// Free and Pro (05.12). Free is Qeepl as it comes: every window, note and
/// gesture, the canvas and window settings. Pro is everything a person sets
/// up for themselves: presets, light and simple terminals, other Macs, the
/// bot, note sharing, profiles. A license with a year of updates
/// opens Pro in every version built before its `until`; a newer version runs
/// as Free until the year is renewed. Everyone has Pro while Qeepl is in
/// beta, and a new person gets 14 days of it.
enum ProFeature: String, CaseIterable {
    case presets, lightTerminals, simpleTerminals, macs, bot, sharing, canvas, profiles

    /// What Settings lists under Pro: a build without the bot leaves it out.
    nonisolated static var shown: [ProFeature] { allCases.filter { $0 != .bot || TelegramBot.available } }

    nonisolated var title: String {
        switch self {
        case .presets: return L("Your own terminal presets")
        case .lightTerminals: return L("Light terminals")
        case .simpleTerminals: return L("Simple terminals for Claude and Codex")
        case .macs: return L("Other Macs on the same canvas")
        case .bot: return L("Telegram bot")
        case .sharing: return L("Note sharing by link")
        case .canvas: return L("Canvas sharing by link")
        case .profiles: return L("Profiles")
        }
    }
}

/// What this Mac has now.
enum Access: Equatable {
    case free
    case trial(daysLeft: Int)
    /// Everyone has Pro while Qeepl is in beta.
    case beta
    case pro(until: Date, email: String)
    case admin

    var isPro: Bool { self != .free }

    var name: String {
        switch self {
        case .free: return "free"
        case .trial: return "trial"
        case .beta: return "beta"
        case .pro: return "pro"
        case .admin: return "admin"
        }
    }
}

/// A license from the license worker: a payload and its Ed25519 signature,
/// `<payload>.<signature>` in base64url. It names the Mac it was activated
/// on, so a copied file opens nothing elsewhere.
struct License: Equatable {
    enum Kind: String { case pro, admin }
    let id: String
    let email: String
    let kind: Kind
    /// Versions built up to this day open Pro.
    let until: Date
    /// The install id of the Mac it was activated on.
    let device: String
    let token: String

    static func parse(_ token: String, key: Curve25519.Signing.PublicKey = Licensing.verifyingKey) -> License? {
        let parts = token.trimmingCharacters(in: .whitespacesAndNewlines).split(separator: ".", omittingEmptySubsequences: false)
        guard parts.count == 2, let payload = Data(base64URL: String(parts[0])),
              let signature = Data(base64URL: String(parts[1])),
              key.isValidSignature(signature, for: Data(parts[0].utf8)),
              let json = try? JSONSerialization.jsonObject(with: payload) as? [String: Any],
              let id = json["id"] as? String, let kind = (json["plan"] as? String).flatMap(Kind.init(rawValue:)),
              let untilText = json["until"] as? String, let until = Self.day(untilText),
              let device = json["device"] as? String else { return nil }
        return License(id: id, email: json["email"] as? String ?? "", kind: kind, until: until, device: device,
                       token: token.trimmingCharacters(in: .whitespacesAndNewlines))
    }

    /// "2027-12-05" as the end of that day, UTC.
    static func day(_ text: String) -> Date? {
        let f = DateFormatter()
        f.locale = Locale(identifier: "en_US_POSIX")
        f.timeZone = TimeZone(identifier: "UTC")
        f.dateFormat = "yyyy-MM-dd"
        return f.date(from: text).map { $0.addingTimeInterval(86_399) }
    }
}

@MainActor
final class Licensing {
    static let shared = Licensing()

    /// The license worker's public key; its private half lives only in the
    /// worker and in my secrets.
    nonisolated static let publicKey = try! Curve25519.Signing.PublicKey(
        rawRepresentation: Data(base64Encoded: "kuw9UFXk3nc8Qm7VAIYpgWSVmgUwMnB60Xl2+JQGe78=")!)
    /// Tests sign with their own key.
    nonisolated(unsafe) static var verifyingKey = publicKey
    static let server = URL(string: "https://qeepl-license.example.workers.dev")!
    static let trialDays = 14
    /// Everyone has Pro until sales open: Qeepl is still being tested.
    static var everyoneIsPro = true
    static let didChange = Notification.Name("QeeplAccessChanged")

    /// Read from any thread by the switches Pro opens (the terminal look is
    /// asked while drawing); written only here, on the main thread.
    nonisolated(unsafe) private(set) static var pro = true

    private(set) var license: License?
    private(set) var access: Access = .beta
    var isPro: Bool { access.isPro }

    /// What an admin Mac pretends to have, to see Qeepl as others do. Only
    /// a Mac with an admin license honours it; nothing leaves the Mac.
    enum ActAs: String, CaseIterable {
        case free, trial, pro, admin
        var title: String { rawValue == "pro" ? "Pro" : rawValue.prefix(1).uppercased() + rawValue.dropFirst() }
    }
    var actAs: ActAs {
        get { UserDefaults.standard.string(forKey: Self.actAsKey).flatMap(ActAs.init(rawValue:)) ?? .admin }
        set { UserDefaults.standard.set(newValue.rawValue, forKey: Self.actAsKey); refresh() }
    }
    var isAdmin: Bool { license?.kind == .admin }

    /// Tests set the clock, the build day and the device.
    var now: () -> Date = Date.init
    var buildDate: Date = Licensing.appBuildDate()
    lazy var device: String = Licensing.installID()
    var file: URL = SessionStore.directory.appendingPathComponent("license.txt")

    private static let actAsKey = "admin.actAs"
    static let trialKey = "pro.trialStarted"
    private var timer: Timer?

    /// The first launch starts the trial; the license file is read and checked.
    func load() {
        if UserDefaults.standard.object(forKey: Self.trialKey) == nil {
            UserDefaults.standard.set(now(), forKey: Self.trialKey)
        }
        license = (try? String(contentsOf: file, encoding: .utf8)).flatMap { License.parse($0) }.flatMap { $0.device == device ? $0 : nil }
        refresh()
        timer?.invalidate()
        // The trial ends while Qeepl runs.
        timer = Timer.scheduledTimer(withTimeInterval: 3600, repeats: true) { _ in
            MainActor.assumeIsolated { Licensing.shared.refresh() }
        }
    }

    var trialDaysLeft: Int {
        let started = UserDefaults.standard.object(forKey: Self.trialKey) as? Date ?? now()
        let left = Double(Self.trialDays) - now().timeIntervalSince(started) / 86_400
        return max(0, Int(left.rounded(.up)))
    }

    /// What this Mac really has, before an admin pretends.
    var realAccess: Access {
        if let license, license.kind == .admin { return .admin }
        if Self.everyoneIsPro { return .beta }
        if let license, license.kind == .pro, buildDate <= license.until { return .pro(until: license.until, email: license.email) }
        if trialDaysLeft > 0 { return .trial(daysLeft: trialDaysLeft) }
        return .free
    }

    func refresh() {
        var next = realAccess
        if next == .admin {
            switch actAs {
            case .free: next = .free
            case .trial: next = .trial(daysLeft: max(1, trialDaysLeft))
            case .pro: next = .pro(until: now().addingTimeInterval(365 * 86_400), email: license?.email ?? "")
            case .admin: break
            }
        }
        let changed = next != access
        access = next
        Self.pro = next.isPro
        guard changed else { return }
        Log.info("license", "access \(next.name)")
        NotificationCenter.default.post(name: Self.didChange, object: nil)
    }

    enum Failure: LocalizedError, Equatable {
        case invalid, otherMac, old(Date)
        var errorDescription: String? {
            switch self {
            case .invalid: return L("This is not a Qeepl license.")
            case .otherMac: return L("This license was activated on another Mac.")
            case .old(let until): return L("This license covers versions up to %@.", Licensing.dayText(until))
            }
        }
    }

    /// A license the server signed for this Mac: kept and opened.
    func install(token: String) throws {
        guard let l = License.parse(token) else { throw Failure.invalid }
        guard l.device == device else { throw Failure.otherMac }
        try l.token.write(to: file, atomically: true, encoding: .utf8)
        license = l
        Log.info("license", "\(l.kind.rawValue) license \(l.id) until \(Self.dayText(l.until))")
        refresh()
        if l.kind == .pro, buildDate > l.until { throw Failure.old(l.until) }
    }

    func removeLicense() {
        // The key's place goes back to the person for another Mac.
        if let license, !Self.underTests {
            var req = URLRequest(url: Self.server.appendingPathComponent("deactivate"), timeoutInterval: 20)
            req.httpMethod = "POST"
            req.setValue("application/json", forHTTPHeaderField: "Content-Type")
            req.httpBody = try? JSONSerialization.data(withJSONObject: ["key": license.id, "device": license.device])
            session.dataTask(with: req).resume()
        }
        try? FileManager.default.removeItem(at: file)
        license = nil
        refresh()
    }

    static var underTests: Bool { NSClassFromString("XCTestCase") != nil }

    nonisolated static func dayText(_ date: Date) -> String {
        let f = DateFormatter()
        f.locale = Locale(identifier: "en_US")
        f.timeZone = TimeZone(identifier: "UTC")
        f.dateFormat = "d MMM yyyy"
        return f.string(from: date)
    }

    /// The day this version was built (build-app.sh writes it), else the
    /// day of the executable.
    static func appBuildDate() -> Date {
        if let text = Bundle.main.object(forInfoDictionaryKey: "QeeplBuildDate") as? String,
           let d = License.day(text) { return d.addingTimeInterval(-86_399) }
        let exe = Bundle.main.executableURL?.path ?? ""
        return (try? FileManager.default.attributesOfItem(atPath: exe)[.modificationDate] as? Date) ?? Date()
    }

    /// The Mac as the license knows it: the install id telemetry keeps.
    static func installID() -> String {
        let key = "telemetry.install_id"
        if let v = UserDefaults.standard.string(forKey: key) { return v }
        let v = UUID().uuidString
        UserDefaults.standard.set(v, forKey: key)
        return v
    }

    // MARK: Buying

    /// A purchase in the browser: the worker remembers it under this nonce
    /// and Qeepl picks the license up by itself.
    private(set) var waitingNonce: String?
    private var claimTask: Task<Void, Never>?
    var session: URLSession = .shared
    var onStatus: ((String) -> Void)?

    func buy() {
        let nonce = UUID().uuidString.lowercased()
        waitingNonce = nonce
        var c = URLComponents(url: Self.server.appendingPathComponent("buy"), resolvingAgainstBaseURL: false)!
        c.queryItems = [URLQueryItem(name: "nonce", value: nonce), URLQueryItem(name: "device", value: device)]
        if let url = c.url { NSWorkspace.shared.open(url) }
        claimTask?.cancel()
        claimTask = Task { [weak self] in await self?.waitForPurchase(nonce: nonce) }
    }

    private func waitForPurchase(nonce: String) async {
        let deadline = Date().addingTimeInterval(45 * 60)
        while !Task.isCancelled, Date() < deadline, waitingNonce == nonce {
            try? await Task.sleep(nanoseconds: 5_000_000_000)
            var c = URLComponents(url: Self.server.appendingPathComponent("claim"), resolvingAgainstBaseURL: false)!
            c.queryItems = [URLQueryItem(name: "nonce", value: nonce), URLQueryItem(name: "device", value: device)]
            guard let url = c.url, let (data, response) = try? await session.data(from: url),
                  (response as? HTTPURLResponse)?.statusCode == 200,
                  let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
                  let token = json["license"] as? String else { continue }
            waitingNonce = nil
            do {
                try install(token: token)
                onStatus?(L("Thank you! Qeepl Pro is on."))
            } catch {
                Log.error("license", "bought, but the license did not open: \(error.localizedDescription)")
                onStatus?(error.localizedDescription)
            }
            return
        }
    }

    /// A key from the receipt page (another Mac, or after a reinstall).
    func activate(key: String) async throws {
        let k = key.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !k.isEmpty else { throw Failure.invalid }
        var req = URLRequest(url: Self.server.appendingPathComponent("activate"), timeoutInterval: 20)
        req.httpMethod = "POST"
        req.setValue("application/json", forHTTPHeaderField: "Content-Type")
        req.httpBody = try JSONSerialization.data(withJSONObject: ["key": k, "device": device, "name": Host.current().localizedName ?? ""])
        let (data, response) = try await session.data(for: req)
        let json = (try? JSONSerialization.jsonObject(with: data) as? [String: Any]) ?? [:]
        guard (response as? HTTPURLResponse)?.statusCode == 200, let token = json["license"] as? String else {
            throw NSError(domain: "license", code: 1, userInfo: [NSLocalizedDescriptionKey:
                (json["error"] as? String) ?? L("The license server did not answer.")])
        }
        try install(token: token)
    }

    // MARK: For agents

    /// What an agent hears when it asks for something Pro opens.
    nonisolated static func proOnly(_ feature: ProFeature) -> String {
        "\(feature.rawValue) is part of Qeepl Pro and this Mac is on Free: tell the person (Settings > Plan), do not work around it"
    }

    /// Every switch Pro opens follows a change at once. Set up by the app
    /// only, after everything started.
    func startApplying() {
        NotificationCenter.default.addObserver(forName: Self.didChange, object: nil, queue: .main) { _ in
            MainActor.assumeIsolated {
                NotificationCenter.default.post(name: .qeeplTerminalAppearanceChanged, object: nil)
                RemoteBridge.shared.terminalAppearanceChanged()
                RemoteBridge.shared.accessChanged()
                RemoteClient.shared.accessChanged()
                TelegramBot.shared.accessChanged()
                NoteShare.shared.accessChanged()
                NotificationCenter.default.post(name: .qeeplSettingsChanged, object: nil)
            }
        }
    }

    func status() -> [String: Any] {
        var out: [String: Any] = ["ok": true, "access": access.name, "pro": isPro, "device": device,
                                  "proFeatures": ProFeature.allCases.map(\.rawValue)]
        if case .trial(let days) = access { out["trialDaysLeft"] = days }
        if let license {
            out["license"] = ["id": license.id, "email": license.email, "plan": license.kind.rawValue,
                              "updatesUntil": Self.dayText(license.until)]
        }
        if isAdmin { out["actAs"] = actAs.rawValue }
        return out
    }
}

extension Data {
    init?(base64URL text: String) {
        var s = text.replacingOccurrences(of: "-", with: "+").replacingOccurrences(of: "_", with: "/")
        while s.count % 4 != 0 { s += "=" }
        self.init(base64Encoded: s)
    }
}
