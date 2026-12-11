import Foundation
import Network

/// An advertised service can outlive its route. Automatic retries must also try saved routes.
enum RemoteReconnect {
    static func endpoint(bonjour: NWEndpoint?, routes: [String], attempt: Int) -> NWEndpoint? {
        var candidates: [NWEndpoint] = bonjour.map { [$0] } ?? []
        for route in routes {
            guard let colon = route.lastIndex(of: ":"),
                  let port = NWEndpoint.Port(String(route[route.index(after: colon)...])),
                  colon != route.startIndex else { continue }
            let host = String(route[..<colon]).trimmingCharacters(in: CharacterSet(charactersIn: "[]"))
            let endpoint = NWEndpoint.hostPort(host: NWEndpoint.Host(host), port: port)
            if !candidates.contains(endpoint) { candidates.append(endpoint) }
        }
        guard !candidates.isEmpty else { return nil }
        return candidates[max(0, attempt) % candidates.count]
    }

    /// A link this slow is felt in every key (Tailscale through a relay: 0.2–2 s).
    static let slowRoundTrip: TimeInterval = 0.15
    /// A move to the local network that failed is not tried again for this long.
    static let lanBackoff: TimeInterval = 600

    /// Down at once, up by halves: one pong stuck behind a canvas in transit
    /// must not stand for the link for minutes.
    static func smoothed(_ previous: TimeInterval?, _ sample: TimeInterval) -> TimeInterval {
        guard let previous else { return sample }
        return sample < previous ? sample : (previous + sample) / 2
    }

    /// Move a connection made over a saved route (Tailscale) to the local
    /// network when Bonjour sees the same Mac there and the link is slow.
    /// 04.12 Kostya's Pro reached the Air through a Tailscale relay in Warsaw
    /// for hours, typing came back after 2 s, while the Air answered on the
    /// same Wi-Fi in 20 ms: one reconnect had fallen to the saved route, and
    /// nothing ever brought it home.
    static func shouldMoveToLAN(onLAN: Bool, lanSeen: Bool, roundTrip: TimeInterval?, typingPause: Bool,
                                lanFailedAt: Date?, now: Date = Date()) -> Bool {
        guard !onLAN, lanSeen, typingPause, let roundTrip, roundTrip >= slowRoundTrip else { return false }
        if let failed = lanFailedAt, now.timeIntervalSince(failed) < lanBackoff { return false }
        return true
    }
}
