import Foundation

/// The person at either Mac, even when the Macs cannot see each other
/// (the Air on another network, the Pro's bot took me for away
/// all day and sent every poll and "finished"). Each Mac with the Share Note
/// key tells the share worker (`/api/person`) when the person last touched it,
/// every five minutes and only while touched; the Mac running the bot reads
/// it only when it is about to take the person for away and does not see the
/// other Mac itself, and `TelegramBot.personAway` counts it like the other
/// Mac's `load`.
@MainActor
enum PersonRelay {
    static let postEvery: TimeInterval = 300
    static let readEvery: TimeInterval = 300
    private static var postedAt: Date?
    private static var readAt: Date?
    private static var reading = false
    private static var warned = false
    /// Set by the bot on start and stop: only its Mac reads.
    static var botRunning = false
    /// Mac name -> when the person last touched it, as of the last read.
    private(set) static var touches: [String: Date] = [:]
    static var session: URLSession = .shared

    /// From `MemoryWatch` every 15 s.
    static func tick(now: Date = Date()) {
        guard ProcessInfo.processInfo.environment["QEEPL_SUPPORT_DIR"] == nil,
              let key = NoteShare.shared.writeKey else { return }
        let idle = PersonIdle.seconds()
        if idle < postEvery, postedAt.map({ now.timeIntervalSince($0) >= postEvery }) ?? true, WorkerBudget.spend(now: now) {
            postedAt = now
            let at = ((now.timeIntervalSince1970 - idle) * 1000).rounded()
            send(key: key, body: ["mac": RemoteBridge.advertisedName, "at": at])
        }
        if botRunning, !reading, readAt.map({ now.timeIntervalSince($0) >= readEvery }) ?? true,
           needsToRead(idle: idle, otherSeen: RemoteClient.shared.hostLoad.map { now.timeIntervalSince($0.at) }), WorkerBudget.spend(now: now) {
            readAt = now
            send(key: key, body: nil)
        }
    }

    /// Nothing to decide while this Mac was in use lately, and nothing to ask
    /// while it hears the other one itself (`otherSeen`: how old that word is).
    static func needsToRead(idle: Double, otherSeen: Double?) -> Bool {
        idle >= TelegramBot.awayAfter - 2 * readEvery && (otherSeen ?? .infinity) > 180
    }

    /// The latest touch on any Mac but this one.
    static func lastTouchElsewhere(than mac: String = RemoteBridge.advertisedName) -> Date? {
        touches.filter { $0.key != mac }.values.max()
    }

    /// `{"macs": {name: ms}}` -> name -> date.
    nonisolated static func parse(_ data: Data) -> [String: Date]? {
        guard let obj = try? JSONSerialization.jsonObject(with: data) as? [String: Any], obj["ok"] as? Bool == true,
              let macs = obj["macs"] as? [String: Any] else { return nil }
        var out: [String: Date] = [:]
        for (k, v) in macs { if let ms = (v as? NSNumber)?.doubleValue { out[k] = Date(timeIntervalSince1970: ms / 1000) } }
        return out
    }

    private static func send(key: String, body: [String: Any]?) {
        guard let url = URL(string: NoteShare.endpoint + "/api/person") else { return }
        var req = URLRequest(url: url, timeoutInterval: 15)
        req.setValue("Bearer \(key)", forHTTPHeaderField: "Authorization")
        if let body {
            req.httpMethod = "POST"
            req.setValue("application/json", forHTTPHeaderField: "Content-Type")
            req.httpBody = try? JSONSerialization.data(withJSONObject: body)
        } else {
            reading = true
        }
        session.dataTask(with: req) { data, response, _ in
            let parsed = data.flatMap(parse)
            let status = (response as? HTTPURLResponse)?.statusCode ?? 0
            Task { @MainActor in
                if body == nil { reading = false }
                if let parsed { touches = parsed }
                else if !warned {
                    // An old worker of someone's own Cloudflare, or offline: said once.
                    warned = true
                    Log.info("presence", "person relay: no answer from the share worker (\(status))")
                }
            }
        }.resume()
    }
}
