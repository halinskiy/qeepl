import AppKit
import Network

/// Is there a network path at all (Wi-Fi, Ethernet, VPN)? A dropped ssh is
/// started again only while there is one, and right away when it comes back
/// (0.4.150).
@MainActor
final class NetworkWatch {
    static let shared = NetworkWatch()
    static let cameBack = Notification.Name("QeeplNetworkCameBack")
    private(set) var isUp = true
    private let monitor = NWPathMonitor()

    private init() {
        monitor.pathUpdateHandler = { path in
            let up = path.status == .satisfied
            DispatchQueue.main.async { MainActor.assumeIsolated { NetworkWatch.shared.update(up) } }
        }
        monitor.start(queue: DispatchQueue(label: "qeepl.network"))
    }

    private func update(_ up: Bool) {
        guard up != isUp else { return }
        isUp = up
        Log.info("network", up ? "network is back" : "no network")
        if up { NotificationCenter.default.post(name: Self.cameBack, object: nil) }
    }
}

/// 23.11: the logics7 window (a persistent ssh into tmux) stayed in
/// the local shell after "Connection reset by peer". A persistent ssh that
/// the network ended, not the person (`TerminalPane.droppedSSH`), is now
/// started again in the same shell: at once while there is a network, then
/// after 5 s, 15 s, 30 s, 1, 2 and every 5 minutes, at most 30 times; the
/// count starts over when the network comes back or the Mac wakes. Nothing
/// is started once the person types in that shell or runs something else.
extension TerminalPane {
    static let reconnectDelays: [TimeInterval] = [5, 15, 30, 60, 120, 300]
    static let reconnectAttempts = 30

    /// Keystrokes the person typed (not Enter alone, not escape sequences
    /// such as focus reports a dead tmux left switched on).
    static func isTyping(_ data: ArraySlice<UInt8>) -> Bool {
        guard let first = data.first, first != 0x1B else { return false }
        return data.contains { $0 >= 0x20 && $0 != 0x7F }
    }
}
