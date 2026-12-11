import Foundation
import Network

/// One TCP peer speaking the newline-delimited JSON protocol (the same
/// framing the unix control socket uses). All callbacks run on the main
/// queue: the connection is started with `queue: .main`.
final class JSONLineConnection {
    let nw: NWConnection
    var onMessage: (([String: Any]) -> Void)?
    var onClosed: (() -> Void)?
    var onReady: (() -> Void)?

    /// TCP without Nagle: the protocol is many tiny lines (keystrokes, frame
    /// moves), and batching them up to an ACK makes drags and typing rubbery.
    /// Keepalive, because the link between two Macs routinely goes half-open:
    /// a lid closed for the night leaves both sides believing the connection
    /// is alive: the client's mirrors freeze forever (reconnect is blocked
    /// while `conn != nil`) and the host streams terminal output into a dead
    /// socket until the send queue holds hundreds of megabytes. With
    /// keepalive the kernel notices within ~a minute and fails the connection,
    /// which both sides already handle (close → auto-reconnect). Not more
    /// often: every probe wakes the Wi-Fi radio on both Macs, and the sleep
    /// case is handled up front by the client (willSleep → disconnect).
    static func tcpParameters() -> NWParameters {
        let tcp = NWProtocolTCP.Options()
        tcp.noDelay = true
        tcp.enableKeepalive = true
        tcp.keepaliveIdle = 30
        tcp.keepaliveInterval = 10
        tcp.keepaliveCount = 3
        return NWParameters(tls: nil, tcp: tcp)
    }

    // Host-side auth state.
    var authorized = false
    var clientId: String?
    /// The other Mac's stable id (`NoteSync.selfID`), from its hello (0.4.140).
    var peerID: String?
    var displayName = "?"
    /// Set for a client app (its hello carries `app`): its platform. Qeepl for
    /// Windows was one; I dropped it on 23.11, copies already installed
    /// may still connect, so the privacy rules for client apps stay.
    var platform: String?

    private var buffer = Data()
    /// Bytes at the front of `buffer` already scanned and known to hold no
    /// newline: a multi-megabyte line (snapshot, clipboard image) arriving in
    /// 256 KB pieces is not rescanned from its start on every piece.
    private var scanned = 0
    private var closed = false

    /// Bytes handed to Network.framework and not yet processed. A live but
    /// slow peer (weak Wi-Fi) must not make the host buffer output forever.
    private(set) var queuedBytes = 0
    /// Host side: output was skipped for this peer while its queue was full;
    /// it gets a fresh snapshot once the queue drains.
    var outputStalled = false
    var onDrained: (() -> Void)?
    /// Host side: the snapshot just sent, still in the queue. It counts
    /// apart from the stall limit: a snapshot bigger than the limit (eleven
    /// terminals, 8.2 MB, 29.11) stalled the peer at once, the drain sent
    /// the next snapshot, and the other Mac rebuilt every window each 3 s.
    var stallAllowance = 0

    init(_ nw: NWConnection) {
        self.nw = nw
    }

    func start() {
        nw.stateUpdateHandler = { [weak self] state in
            guard let self else { return }
            switch state {
            case .ready: self.onReady?()
            case .failed, .cancelled: self.close()
            default: break
            }
        }
        receiveLoop()
        nw.start(queue: .main)
    }

    private func receiveLoop() {
        nw.receive(minimumIncompleteLength: 1, maximumLength: 262_144) { [weak self] data, _, complete, error in
            guard let self else { return }
            if let data, !data.isEmpty {
                self.buffer.append(data)
                var lineStart = self.buffer.startIndex
                var cursor = lineStart + self.scanned
                // One cut per receive, not one memmove of the remainder per
                // line: removeSubrange per line was quadratic (~23 MB moved
                // per 256 KB of small output lines).
                while let nl = self.buffer[cursor...].firstIndex(of: 0x0A) {
                    let line = self.buffer[lineStart..<nl]
                    if let obj = (try? JSONSerialization.jsonObject(with: line)) as? [String: Any] {
                        self.onMessage?(obj)
                    }
                    lineStart = nl + 1
                    cursor = lineStart
                }
                if lineStart != self.buffer.startIndex {
                    // Re-based copy of the unfinished tail only. Data() re-bases
                    // indices to zero (a slice keeps the parent's: the 0.3.9 crash).
                    self.buffer = Data(self.buffer[lineStart...])
                }
                self.scanned = self.buffer.count
                // A peer that streams garbage without newlines must not grow
                // the buffer forever. The cap must still fit the biggest real
                // lines: a snapshot of many terminals (256 KB ring each) and a
                // shipped clipboard screenshot (32 MB PNG, base64).
                if self.buffer.count > 67_108_864 { self.cancel(); return }
            }
            if complete || error != nil {
                self.close()
            } else {
                self.receiveLoop()
            }
        }
    }

    func send(_ obj: [String: Any]) {
        guard let line = Self.line(obj) else { return }
        sendLine(line)
    }

    /// One serialized line for any number of peers.
    static func line(_ obj: [String: Any]) -> Data? {
        // No "\/" escaping: base64 is full of slashes, and every JSON parser
        // reads both spellings.
        guard var data = try? JSONSerialization.data(withJSONObject: obj,
                                                     options: .withoutEscapingSlashes) else { return nil }
        data.append(0x0A)
        return data
    }

    /// `output` lines are the hot path (every pty batch): built by hand
    /// instead of a dictionary + JSONSerialization. Base64 is JSON-safe; the
    /// id is a UUID, anything else falls back to the serializer.
    static func outputLine(id: String, _ bytes: Data) -> Data? {
        guard id.utf8.allSatisfy({ $0 >= 0x20 && $0 != 0x22 && $0 != 0x5C }) else {
            return line(["event": "output", "id": id, "data": bytes.base64EncodedString()])
        }
        var out = Data(capacity: bytes.count * 4 / 3 + id.utf8.count + 48)
        out.append(contentsOf: #"{"event":"output","id":""#.utf8)
        out.append(contentsOf: id.utf8)
        out.append(contentsOf: #"","data":""#.utf8)
        out.append(bytes.base64EncodedData())
        out.append(contentsOf: "\"}\n".utf8)
        return out
    }

    func sendLine(_ data: Data) {
        let n = data.count
        queuedBytes += n
        nw.send(content: data, completion: .contentProcessed { [weak self] error in
            guard let self else { return }
            self.queuedBytes -= n
            // A send into a dead peer must kill the connection instead of
            // queueing forever; close triggers the usual reconnect path.
            if error != nil { self.close(); return }
            if self.queuedBytes == 0 {
                self.stallAllowance = 0
                self.onDrained?()
            }
        })
    }

    func cancel() {
        nw.cancel()
    }

    private func close() {
        guard !closed else { return }
        closed = true
        // Without cancel a politely-closed connection (peer EOF: the other
        // Mac relaunched on a Sparkle update) stays retained by
        // Network.framework with its socket in CLOSE_WAIT: one leaked fd
        // per reconnect cycle, forever.
        nw.cancel()
        onClosed?()
    }
}
