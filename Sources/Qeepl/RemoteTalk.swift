import Foundation

/// Claude's conversation on a server reached over ssh, copied to this Mac
/// (10.12: ssh terminals never got the simple view, its file is on the
/// server). A second quiet ssh to the same host follows the file with
/// `tail -F` into a local copy; the simple view, the prompt marks and a
/// linked partner read the copy like any local conversation file.
final class RemoteTalk {
    struct Target: Equatable {
        /// `ssh` and its options up to the host, as the window's ssh runs.
        var connection: [String]
        /// The persistent session's tmux name: the Claude inside it is found by
        /// its pid, so the copy follows /clear and a new conversation, and lets
        /// go when Claude quits.
        var tmuxSession: String?
        /// From the server's hooks or `claude --resume`, for an ssh without tmux.
        var sessionID: String?
        var configDirectory: String?
    }

    /// A request of the server's note tool: its answer goes back under `name`.
    struct Request: Equatable {
        var name: String
        var body: String
    }

    private(set) var target: Target?
    /// The local copy; nil until the server names the file, and after Claude quit.
    private(set) var copy: String?
    /// Told on the main thread whenever `copy` changes.
    var onCopy: ((String?) -> Void)?
    /// A message the agent on the server left for the docked terminal, on main.
    var onMessage: ((String) -> Void)?
    /// What its note tool (`ServerNotes.tool`) asked, on main: answered with `reply`.
    var onRequest: ((Request) -> Void)?
    /// What the agent there is told of the windows docked to this one and how
    /// to write to them; nil with nothing docked. A change goes down the open
    /// connection, the follower is not started again for it.
    var link: String? { didSet { if link != oldValue { sendLink() } } }
    /// Whether the server's Claude has Qeepl's hook that reads `link` before
    /// each prompt; nil until the server says.
    private(set) var readsLink: Bool?
    /// The server Claude's agents still at work, from their meta files
    /// (`SubagentMeta`), and when that Claude started: its jobs chip.
    private(set) var agents: [SubagentMeta] = []
    private(set) var claudeStarted: Date?

    private let label: String
    /// Where the copies go; Qeepl's own folder unless a test gives one.
    private let folder: URL?
    private var process: Process?
    /// What goes to the script there. Written off the main thread: a slow
    /// connection fills the pipe.
    private var input: FileHandle?
    private let sending = DispatchQueue(label: "qeepl.remote-talk.input")
    private var writer: CopyWriter?
    private var startedAt = Date.distantPast
    private var failures = 0
    private var retryAt = Date.distantPast
    private static let retryDelays: [TimeInterval] = [5, 15, 60, 300]
    private static var clearedOldCopies = false

    init(label: String, folder: URL? = nil) {
        self.label = label
        self.folder = folder
        Self.all.add(self)
    }

    private static let all = NSHashTable<RemoteTalk>.weakObjects()

    /// Qeepl quits: no ssh of its own stays behind.
    static func stopAll() {
        for talk in all.allObjects { talk.stop() }
    }

    deinit {
        process?.terminationHandler = nil
        process?.terminate()
        writer?.close()
    }

    /// Follows this conversation; a dead follower starts again after a pause.
    func follow(_ wanted: Target) {
        if wanted != target {
            stop()
            target = wanted
        }
        guard process == nil, Date() >= retryAt else { return }
        start()
    }

    func stop() {
        target = nil
        failures = 0
        retryAt = .distantPast
        if let p = process {
            p.terminationHandler = nil
            (p.standardOutput as? Pipe)?.fileHandleForReading.readabilityHandler = nil
            (p.standardError as? Pipe)?.fileHandleForReading.readabilityHandler = nil
            if p.isRunning { p.terminate() }
        }
        process = nil
        input = nil
        readsLink = nil
        writer?.close()
        writer = nil
        agents = []
        claudeStarted = nil
        setCopy(nil)
    }

    private func sendLink() {
        if let link { send("link - " + Data(link.utf8).base64EncodedString()) } else { send("unlink - -") }
    }

    /// The answer to a request of the server's note tool.
    func reply(to request: Request, _ text: String) {
        send("reply \(request.name) " + Data(text.utf8).base64EncodedString())
    }

    private func send(_ line: String) {
        guard let input else { return }
        sending.async { try? input.write(contentsOf: Data((line + "\n").utf8)) }
    }

    /// The `GS` frame of the server's script: its Claude's start (seconds
    /// since 1970, empty when unknown) and "hook" when Claude there reads the
    /// link before each prompt, then a line per unfinished meta file,
    /// "<its time> <its JSON>".
    static func agents(from text: String) -> (started: Date?, hook: Bool, agents: [SubagentMeta]) {
        var lines = text.components(separatedBy: "\n")
        let first = (lines.isEmpty ? "" : lines.removeFirst()).split(separator: " ")
        let started = first.first.flatMap { Double($0) }.map { Date(timeIntervalSince1970: $0 - 5) }
        let metas = lines.compactMap { line -> SubagentMeta? in
            guard let space = line.firstIndex(of: " "), let t = Double(line[..<space]) else { return nil }
            return SubagentMeta(json: Data(line[line.index(after: space)...].utf8), at: Date(timeIntervalSince1970: t))
        }
        return (started, first.contains("hook"), metas)
    }

    private func setCopy(_ path: String?) {
        guard path != copy else { return }
        copy = path
        onCopy?(path)
    }

    private func start() {
        guard let target, let ssh = target.connection.first else { return }
        let directory = folder ?? SessionStore.directory.appendingPathComponent("ssh-talk", isDirectory: true)
        // Copies left by a Qeepl that did not quit properly.
        if folder == nil, !Self.clearedOldCopies {
            Self.clearedOldCopies = true
            try? FileManager.default.removeItem(at: directory)
        }
        try? FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        if writer == nil {
            let fresh = CopyWriter(directory: directory, label: label)
            // A copy named after `stop` belongs to a follower already gone.
            fresh.named = { [weak self, weak fresh] path in
                DispatchQueue.main.async {
                    guard let self, let fresh, self.writer === fresh else { return }
                    self.setCopy(path)
                }
            }
            writer = fresh
        }
        guard let writer else { return }

        let p = Process()
        p.executableURL = URL(fileURLWithPath: "/usr/bin/env")
        p.arguments = [ssh] + Self.options(target.connection) + [Self.remoteCommand(target)]
        let into = Pipe()
        // A server gone while something is being written is an error here,
        // not a signal that ends Qeepl.
        _ = fcntl(into.fileHandleForWriting.fileDescriptor, F_SETNOSIGPIPE, 1)
        p.standardInput = into
        let out = Pipe(), err = Pipe()
        p.standardOutput = out
        p.standardError = err
        out.fileHandleForReading.readabilityHandler = { handle in
            let data = handle.availableData
            if data.isEmpty { handle.readabilityHandler = nil } else { writer.take(data) }
        }
        let complaint = Complaint()
        err.fileHandleForReading.readabilityHandler = { [weak self] handle in
            let data = handle.availableData
            if data.isEmpty { handle.readabilityHandler = nil; return }
            let messages = complaint.add(data)
            let agents = complaint.takeAgents()
            let requests = complaint.takeRequests()
            guard !messages.isEmpty || !requests.isEmpty || agents != nil else { return }
            DispatchQueue.main.async {
                guard let self, self.process === p else { return }
                if let agents {
                    let read = Self.agents(from: agents)
                    self.agents = read.agents
                    self.claudeStarted = read.started
                    self.readsLink = read.hook
                }
                for m in messages { self.onMessage?(m) }
                for r in requests { self.onRequest?(r) }
            }
        }
        p.terminationHandler = { [weak self] ended in
            DispatchQueue.main.async { self?.ended(ended, saying: complaint.text) }
        }
        do {
            try p.run()
            process = p
            input = into.fileHandleForWriting
            startedAt = Date()
            if link != nil { sendLink() }
            Log.info("simple", "\(label) following Claude's file on \(target.connection.last ?? "?")")
        } catch {
            retryAt = Date().addingTimeInterval(Self.retryDelays.last ?? 300)
            Log.info("simple", "\(label) no ssh for Claude's file: \(error.localizedDescription)")
        }
    }

    /// The follower's ssh options and destination: the terminal's own, less
    /// its tty and any port forwarding (26.12: its -L/-R bound the same ports
    /// again, -W made it a pipe to another host; ClearAllForwardings also
    /// drops the forwards of ~/.ssh/config, as scp does).
    static func options(_ connection: [String]) -> [String] {
        ["-T", "-o", "BatchMode=yes", "-o", "ConnectTimeout=10", "-o", "ServerAliveInterval=15",
         "-o", "ServerAliveCountMax=3", "-o", "ClearAllForwardings=yes"]
            + SSHSession.withoutForwarding(Array(connection.dropFirst())).filter { $0 != "-t" && $0 != "-tt" }
    }

    private func ended(_ ended: Process, saying: String) {
        guard ended === process else { return }
        process = nil
        input = nil
        // A follower that ran a while had worked: a dropped network starts
        // the count again. One that dies at once (no key, no host) waits longer each time.
        failures = Date().timeIntervalSince(startedAt) > 60 ? 0 : failures + 1
        let delay = Self.retryDelays[min(failures, Self.retryDelays.count - 1)]
        retryAt = Date().addingTimeInterval(delay)
        Log.info("simple", "\(label) ssh for Claude's file ended (\(ended.terminationStatus))"
                 + (saying.isEmpty ? "" : ": \(saying)") + ", again in \(Int(delay)) s")
    }

    /// The script on the server: every 2 s it finds the conversation and, when
    /// it is another file, prints `RS path LF` and the file's tail and what
    /// Claude adds to it. The dot on stderr finds a closed connection: the
    /// shell gets SIGPIPE and takes its `tail` with it. What Qeepl sends
    /// comes on stdin, a line each: `link - base64`, `unlink - -` and
    /// `reply NAME base64` for the note tool the script leaves in
    /// ~/.qeepl/bin.
    static func remoteCommand(_ target: Target) -> String {
        let script = """
        c=${3:-$HOME/.claude}
        case $c in "~/"*) c=$HOME/${c#"~/"};; esac
        cur=-; tp=; o=; lk=; in=; rd=
        if [ -n "$2" ]; then
          o=$HOME/.qeepl/outbox/$2; lk=$HOME/.qeepl/link/$2.md; in=$HOME/.qeepl/inbox/$2
          rm -rf "$in" "$lk" "$lk".[0-9]*
          mkdir -p "$o" "$in" "$HOME/.qeepl/link" "$HOME/.qeepl/bin"
          printf "%s\\n" "$4" > "$HOME/.qeepl/bin/qeepl-note.$$" && chmod +x "$HOME/.qeepl/bin/qeepl-note.$$" \
            && mv -f "$HOME/.qeepl/bin/qeepl-note.$$" "$HOME/.qeepl/bin/qeepl-note"
        fi
        trap 'kill $tp $rd 2>/dev/null; [ -n "$lk" ] && rm -f "$lk" "$lk.$$"' EXIT
        trap "exit" HUP INT TERM PIPE
        exec 3<&0
        if [ -n "$lk" ]; then
          while IFS=" " read -r w n b <&3; do
            case $w in
              link) printf %s "$b" | base64 -d > "$lk.$$.new" && cp "$lk.$$.new" "$lk.$$" && mv -f "$lk.$$.new" "$lk";;
              unlink) rm -f "$lk.$$" "$lk";;
              reply) printf %s "$b" | base64 -d > "$in/$n.new" && mv -f "$in/$n.new" "$in/$n";;
            esac
          done &
          rd=$!
        fi
        # What the agent left for Qeepl: words for a docked terminal (US) and
        # requests of its note tool (FS, with the name the answer goes under).
        post() {
          [ -n "$o" ] || return 0
          for m in "$o"/*; do
            [ -f "$m" ] || continue
            z=$(($(wc -c < "$m")))
            case $m in
              *.tmp) continue;;
              *.note) [ $z -le 1500000 ] && printf "\\034%s %s\\n" "${m##*/}" "$(base64 < "$m" | tr -d "\\n")" >&2;;
              *) [ $z -le 200000 ] && printf "\\037%s\\n" "$(base64 < "$m" | tr -d "\\n")" >&2;;
            esac
            rm -f "$m"
          done
        }
        nap=0.5; naps=4
        sleep $nap 2>/dev/null || { nap=1; naps=2; }
        under() {
          x=$1; n=0
          while [ "${x:-0}" -gt 1 ] && [ $n -lt 16 ]; do
            [ "$x" = "$2" ] && return 0
            x=$(ps -o ppid= -p "$x" 2>/dev/null | tr -d " "); n=$((n+1))
          done
          return 1
        }
        la=-; skp=-; st=
        while :; do
          k=; f=; p=; kp=
          [ -n "$2" ] && p=$(tmux -L qeepl list-panes -t "=$2" -F "#{pane_pid}" 2>/dev/null | head -n 1)
          if [ -n "$p" ] && [ -d "$c/sessions" ]; then
            for j in "$c"/sessions/*.json; do
              q=${j##*/}; q=${q%.json}
              case $q in ""|*[!0-9]*) continue;; esac
              kill -0 "$q" 2>/dev/null && under "$q" "$p" && k=$(sed -n "s/.*\\"sessionId\\": *\\"\\([^\\"]*\\)\\".*/\\1/p" "$j") && kp=$q
            done
          else
            k=$1
          fi
          if [ -n "$k" ]; then
            for g in "$c"/projects/*/"$k".jsonl; do [ -f "$g" ] && f=$g; done
          fi
          if [ "$f" != "$cur" ]; then
            [ -n "$tp" ] && kill "$tp" 2>/dev/null; tp=
            cur=$f
            printf "\\036%s\\n" "$f"
            if [ -n "$f" ]; then tail -c \(tailBytes) -F "$f" 2>/dev/null & tp=$!; fi
          fi
          # A follower before this one, ending, takes the note away with it.
          [ -n "$lk" ] && [ -f "$lk.$$" ] && [ ! -f "$lk" ] && cp "$lk.$$" "$lk"
          # The agents still at work, any depth, from Claude's meta files.
          a=
          if [ -n "$f" ] && [ -d "${f%.jsonl}/subagents" ]; then
            for m in "${f%.jsonl}"/subagents/*.meta.json; do
              [ -f "$m" ] || continue
              grep -q '"finished": *true' "$m" && continue
              a="$a$(stat -c %Y "$m" 2>/dev/null || stat -f %m "$m" 2>/dev/null) $(tr -d "\\n" < "$m")
        "
            done
          fi
          if [ "$kp" != "$skp" ]; then
            skp=$kp; st=
            e=$(ps -o etimes= -p "$kp" 2>/dev/null | tr -d " ")
            case $e in ""|*[!0-9]*) ;; *) st=$(( $(date +%s) - e ));; esac
          fi
          hk=; grep -q qeepl-context.sh "$c/settings.json" 2>/dev/null && hk=" hook"
          a="$st$hk
        $a"
          if [ "$a" != "$la" ]; then
            la=$a
            printf "\\035%s\\n" "$(printf "%s" "$a" | base64 | tr -d "\\n")" >&2
          fi
          printf . >&2
          i=0
          while [ $i -lt $naps ]; do post; sleep $nap; i=$((i+1)); done
        done
        """
        return ["sh", "-c", script, "qeepl-talk", target.sessionID ?? "", target.tmuxSession ?? "", target.configDirectory ?? "", ServerNotes.tool]
            .map(TerminalPane.shellQuote).joined(separator: " ")
    }

    /// The file's tail sent first: the simple view wants the last 13 prompts,
    /// and a conversation with screenshots holds few of them in a megabyte.
    static let tailBytes = 8_000_000
}

/// Writes what the server sends into the local copy, starting a new copy at
/// each `RS path LF`. Called on the pipe's reading queue; `close` comes from main.
final class CopyWriter: @unchecked Sendable {
    private let directory: URL
    private let label: String
    /// Told the local copy's path (nil: no conversation), on the reading queue.
    var named: (String?) -> Void = { _ in }
    private let lock = NSLock()
    private var handle: FileHandle?
    private(set) var path: String?
    private var marker: Data?
    private var closed = false

    init(directory: URL, label: String) {
        self.directory = directory
        self.label = label
    }

    func take(_ data: Data) {
        lock.lock()
        defer { lock.unlock() }
        guard !closed else { return }
        var i = data.startIndex
        while i < data.endIndex {
            if marker != nil {
                guard let end = data[i...].firstIndex(of: 0x0A) else {
                    marker?.append(data[i...])
                    return
                }
                marker?.append(data[i..<end])
                let remote = String(decoding: marker ?? Data(), as: UTF8.self)
                marker = nil
                i = end + 1
                begin(remote)
            } else if let rs = data[i...].firstIndex(of: 0x1E) {
                write(data[i..<rs])
                marker = Data()
                i = rs + 1
            } else {
                write(data[i...])
                i = data.endIndex
            }
        }
    }

    func close() {
        lock.lock()
        defer { lock.unlock() }
        closed = true
        drop()
    }

    private func write(_ bytes: Data) {
        guard !bytes.isEmpty, let handle else { return }
        try? handle.write(contentsOf: bytes)
    }

    private func begin(_ remote: String) {
        drop()
        guard !remote.isEmpty else { return named(nil) }
        let name = label + "-" + (remote as NSString).lastPathComponent
        let url = directory.appendingPathComponent(name)
        FileManager.default.createFile(atPath: url.path, contents: nil)
        handle = try? FileHandle(forWritingTo: url)
        path = handle == nil ? nil : url.path
        named(path)
    }

    private func drop() {
        try? handle?.close()
        handle = nil
        if let path { try? FileManager.default.removeItem(atPath: path) }
        path = nil
    }
}

/// The last words ssh said on stderr, without the script's dots, for the log.
/// What the follower says on stderr: its heartbeat dots, the messages the
/// agent on the server left (`US base64 LF`), and ssh's complaints, the last
/// of which are kept for the log.
final class Complaint: @unchecked Sendable {
    private let lock = NSLock()
    private var bytes = Data()
    private var frame: Data?
    private var frameKind: UInt8 = 0
    private var agents: String?
    private var requests: [RemoteTalk.Request] = []

    /// Takes a chunk; gives back the messages that ended in it.
    func add(_ data: Data) -> [String] {
        lock.lock()
        defer { lock.unlock() }
        var words = Data(), messages: [String] = []
        for byte in data {
            if var f = frame {
                if byte == 0x0A {
                    frame = nil
                    var name = ""
                    if frameKind == 0x1C, let space = f.firstIndex(of: UInt8(ascii: " ")) {
                        name = String(decoding: f[..<space], as: UTF8.self)
                        f = Data(f[(space + 1)...])
                    }
                    let text = Data(base64Encoded: f).flatMap { String(data: $0, encoding: .utf8) }
                    if frameKind == 0x1D {
                        agents = text ?? ""
                    } else if frameKind == 0x1C {
                        // The name becomes a file there again: nothing but what the tool makes.
                        if !name.isEmpty, name.allSatisfy({ $0.isASCII && ($0.isLetter || $0.isNumber || "-_.".contains($0)) }) {
                            requests.append(.init(name: name, body: text ?? ""))
                        }
                    } else if let text, !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                        messages.append(text)
                    }
                } else if f.count < 2_100_000 {
                    f.append(byte)
                    frame = f
                }
            } else if byte == 0x1F || byte == 0x1D || byte == 0x1C {
                frame = Data()
                frameKind = byte
            } else if byte != UInt8(ascii: ".") {
                words.append(byte)
            }
        }
        if !words.isEmpty {
            bytes.append(words)
            if bytes.count > 400 { bytes = bytes.suffix(400) }
        }
        return messages
    }

    /// The last `GS` frame (the server's agents) since asked, once.
    func takeAgents() -> String? {
        lock.lock()
        defer { lock.unlock() }
        let a = agents
        agents = nil
        return a
    }

    /// What the server's note tool asked since the last time, once.
    func takeRequests() -> [RemoteTalk.Request] {
        lock.lock()
        defer { lock.unlock() }
        let r = requests
        requests = []
        return r
    }

    var text: String {
        lock.lock()
        defer { lock.unlock() }
        return String(decoding: bytes, as: UTF8.self).trimmingCharacters(in: .whitespacesAndNewlines)
            .replacingOccurrences(of: "\n", with: " ")
    }
}
