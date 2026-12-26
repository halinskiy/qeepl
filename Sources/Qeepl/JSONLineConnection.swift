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
    /// The link itself runs TLS over these (`RemoteTLS.parameters`, 26.12).
    static func tcpOptions() -> NWProtocolTCP.Options {
        let tcp = NWProtocolTCP.Options()
        tcp.noDelay = true
        tcp.enableKeepalive = true
        tcp.keepaliveIdle = 30
        tcp.keepaliveInterval = 10
        tcp.keepaliveCount = 3
        return tcp
    }

    /// Plain TCP, for a knock that sends nothing (is the other Mac there?).
    static func tcpParameters() -> NWParameters {
        NWParameters(tls: nil, tcp: tcpOptions())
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

    /// Host side: told no (or done) and closed in a moment, so the reply
    /// gets out first; nothing it sends meanwhile is read (26.12).
    var closing = false

    /// Host side: the longest line a peer may send before its hello is
    /// accepted (26.12: anyone on the network could make the host keep
    /// 64 MB per connection). Nil: the usual 64 MB.
    var unauthorizedLineLimit: Int?
    static let lineLimit = 67_108_864
    private let dropped = DropLog()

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

    /// The TLS session's own secret (`RemoteTLS.binding`), from `.ready`;
    /// tests set it by hand on connections never started.
    var sessionBinding: Data?
    /// Why the TLS handshake failed, when it did.
    private(set) var tlsFailure: OSStatus?
    private(set) var isReady = false

    init(_ nw: NWConnection) {
        self.nw = nw
    }

    func start() {
        nw.stateUpdateHandler = { [weak self] state in
            guard let self else { return }
            switch state {
            case .ready:
                self.isReady = true
                if self.sessionBinding == nil { self.sessionBinding = RemoteTLS.binding(of: self.nw) }
                self.onReady?()
            case .failed(let error):
                self.noteFailure(error)
                self.close()
            case .waiting(let error):
                // A failed TLS handshake waits for a better network that
                // would not help; anything else may (a route coming back).
                guard case .tls = error else { break }
                self.noteFailure(error)
                self.close()
            case .cancelled: self.close()
            default: break
            }
        }
        receiveLoop()
        nw.start(queue: .main)
    }

    private func noteFailure(_ error: NWError) {
        if case .tls(let status) = error, tlsFailure == nil { tlsFailure = status }
        if error == PlainHello.error { saidPlainHello = true }
    }

    /// Host side: the peer's first bytes were the hello of a Qeepl from
    /// before the encrypted link (`PlainHello`).
    private(set) var saidPlainHello = false

    private func receiveLoop() {
        nw.receive(minimumIncompleteLength: 1, maximumLength: 262_144) { [weak self] data, _, complete, error in
            guard let self else { return }
            if let data, !data.isEmpty {
                guard self.take(data) else { return }
            }
            if complete || error != nil {
                // A failed handshake often ends the read before the state does.
                if let error { self.noteFailure(error) }
                self.close()
            } else {
                self.receiveLoop()
            }
        }
    }

    /// The longest line the peer may send now.
    private var currentLineLimit: Int { authorized ? Self.lineLimit : (unauthorizedLineLimit ?? Self.lineLimit) }

    /// Bytes from the peer: every whole line goes to `onMessage`. False when
    /// the connection was closed for a line too long.
    func take(_ data: Data) -> Bool {
        buffer.append(data)
        var lineStart = buffer.startIndex
        var cursor = lineStart + scanned
        // One cut per receive, not one memmove of the remainder per
        // line: removeSubrange per line was quadratic (~23 MB moved
        // per 256 KB of small output lines).
        while let nl = buffer[cursor...].firstIndex(of: 0x0A) {
            let line = buffer[lineStart..<nl]
            // Checked per line: a hello accepted mid-receive lifts the limit
            // for the lines after it.
            if line.count > currentLineLimit { return tooLong(line.count) }
            let parsed = try? JSONSerialization.jsonObject(with: line, options: .fragmentsAllowed)
            if let obj = parsed as? [String: Any] {
                onMessage?(obj)
            } else if !line.isEmpty {
                let reason = parsed == nil ? "not JSON" : "not an object"
                dropped.note { "dropped a line from \(self.displayName): \(reason), \(line.count) bytes" }
            }
            // Cancelled by the handler: `closed` turns true only later, when
            // the state comes; the lines after it in this piece go unread.
            if closed || cancelRequested { return false }
            lineStart = nl + 1
            cursor = lineStart
        }
        if lineStart != buffer.startIndex {
            // Re-based copy of the unfinished tail only. Data() re-bases
            // indices to zero (a slice keeps the parent's: the 0.3.9 crash).
            buffer = Data(buffer[lineStart...])
        }
        scanned = buffer.count
        // A peer that streams garbage without newlines must not grow
        // the buffer forever. The cap must still fit the biggest real
        // lines: a snapshot of many terminals (256 KB ring each) and a
        // shipped clipboard screenshot (32 MB PNG, base64). Before its
        // hello is accepted a peer gets 4 KB (26.12).
        if buffer.count > currentLineLimit { return tooLong(buffer.count) }
        return true
    }

    private func tooLong(_ bytes: Int) -> Bool {
        Log.warn("remote", "closed the connection of \(displayName): a line of \(bytes) bytes"
                 + (authorized ? "" : " before its hello was accepted"))
        buffer = Data()
        scanned = 0
        close()
        return false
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

    /// Every line handed to the network: tests read what a connection that
    /// was never started would have sent.
    var onSend: ((Data) -> Void)?

    func sendLine(_ data: Data) {
        onSend?(data)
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
        cancelRequested = true
        nw.cancel()
    }

    /// `cancel` was called (tests watch it on a connection never started).
    private(set) var cancelRequested = false

    /// The peer's address without its port (the pairing cool-down goes by it).
    var remoteHost: String? {
        if case .hostPort(let host, _) = nw.endpoint { return "\(host)" }
        return nil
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

/// One short line in the log for input that was dropped, at most every
/// 10 s per source, with how many went since (C9, 26.12): never the content.
final class DropLog {
    private var count = 0
    private var loggedAt = Date.distantPast
    private let every: TimeInterval

    init(every: TimeInterval = 10) { self.every = every }

    /// True when the line was written.
    @discardableResult
    func note(now: Date = Date(), _ line: () -> String) -> Bool {
        count += 1
        guard now.timeIntervalSince(loggedAt) >= every else { return false }
        loggedAt = now
        Log.warn("remote", line() + (count > 1 ? " (\(count) since the last note)" : ""))
        count = 0
        return true
    }
}
