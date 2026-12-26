import Foundation
import SystemConfiguration

/// What never goes into the log, and what never leaves the Mac with
/// telemetry (26.12 review, S10 and 26). The log is read back by agents
/// (`qeeplctl logs`) and its errors go out as telemetry: a bot token, a
/// license or the text of a command there was in the open.
enum Redact {
    // MARK: IPC requests in the log

    /// Keys whose values are secrets: not written at all, not even their length.
    static func isSecretKey(_ key: String) -> Bool {
        let k = key.lowercased()
        return ["token", "key", "license", "secret", "password", "passwd", "credential", "auth"].contains { k.contains($0) }
    }

    /// Keys whose values are what someone typed, wrote or ran: only their length.
    static let payloadKeys: Set<String> = [
        "text", "command", "input", "prompt", "message", "messages", "comment", "lesson", "last", "data", "body",
        "words", "reply", "answer",
    ]

    /// One IPC request as its log line: `cmd key=value …`, sorted, short
    /// values; secrets hidden, typed text and commands as their length.
    static func ipcLine(_ cmd: String, _ request: [String: Any]) -> String {
        let args = request.filter { $0.key != "cmd" }.map { "\($0.key)=\(ipcValue($0.key, $0.value))" }
            .sorted().joined(separator: " ")
        return args.isEmpty ? cmd : "\(cmd) \(args)"
    }

    static func ipcValue(_ key: String, _ value: Any) -> String {
        if isSecretKey(key) { return "<hidden>" }
        if payloadKeys.contains(key.lowercased()) {
            let bytes = (value as? String)?.utf8.count ?? "\(value)".utf8.count
            return "<\(bytes) bytes>"
        }
        if let d = value as? [String: Any] {
            return "{" + d.map { "\($0.key)=\(ipcValue($0.key, $0.value))" }.sorted().joined(separator: " ") + "}"
        }
        // One line, short values (0.4.160): a whole note's text went into
        // the log with each `note` request, 23.11 a 220 KB meeting.
        var v = secrets(in: "\(value)").replacingOccurrences(of: "\n", with: "\u{23CE}")
        if v.count > 160 { v = String(v.prefix(160)) + "\u{2026} (\(v.utf8.count) bytes)" }
        return v
    }

    // MARK: Secrets in any text (every log line)

    private static func regex(_ pattern: String) -> NSRegularExpression {
        // swiftlint:disable:next force_try
        try! NSRegularExpression(pattern: pattern)
    }

    /// A Telegram bot token (`123456789:AA…`), also inside an address
    /// (`/bot<token>/`, `/file/bot<token>/…`).
    private static let botToken = regex("(?<![0-9])[0-9]{6,12}:[A-Za-z0-9_-]{30,}")
    /// `token=…`, `"password": "…"`, `api_key: …`.
    private static let keyValue = regex("(?i)\\b(token|secret|password|passwd|api[_-]?key|license)([\"']?\\s*[:=]\\s*[\"']?)([^\\s\"'&,;]+)")
    /// A signed token of two long base64url parts (a Qeepl license, a JWT's tail).
    private static let signed = regex("[A-Za-z0-9_-]{20,}\\.[A-Za-z0-9_-]{20,}(\\.[A-Za-z0-9_-]{10,})?")

    /// The text with tokens and keys taken out. Cheap enough for every log line.
    static func secrets(in text: String) -> String {
        guard text.count >= 20 else { return text }
        var s = text
        s = replace(botToken, in: s, with: "<token>")
        s = replace(keyValue, in: s, with: "$1$2<hidden>")
        s = replace(signed, in: s, with: "<token>")
        return s
    }

    private static func replace(_ re: NSRegularExpression, in s: String, with template: String) -> String {
        re.stringByReplacingMatches(in: s, range: NSRange(s.startIndex..., in: s), withTemplate: template)
    }

    // MARK: Telemetry

    /// What this Mac and its person are called, found once.
    struct Names {
        var home: String
        var users: [String]
        var hosts: [String]

        static let current: Names = {
            var users = [NSUserName(), NSFullUserName()]
            // A full name's parts too ("Konstantin" of "Konstantin H."), not initials.
            users += NSFullUserName().split(whereSeparator: { $0 == " " || $0 == "." }).map(String.init).filter { $0.count >= 3 }
            var hosts: [String] = []
            if let name = SCDynamicStoreCopyComputerName(nil, nil) as String? { hosts.append(name) }
            if let local = SCDynamicStoreCopyLocalHostName(nil) as String? { hosts += [local, local + ".local"] }
            var buffer = [CChar](repeating: 0, count: 256)
            if gethostname(&buffer, buffer.count) == 0 { hosts.append(String(cString: buffer)) }
            return Names(home: NSHomeDirectory(), users: users, hosts: hosts)
        }()
    }

    private static let usersPath = regex("/Users/[^/\\s\"'`]+")
    private static let email = regex("[A-Za-z0-9._%+-]+@[A-Za-z0-9.-]+\\.[A-Za-z]{2,}")
    /// "Kostya’s MacBook Pro", "Kostyas-MacBook-Air.local": another Mac's name.
    private static let macName = regex("[^\\s\"'`/]+[’']s\\s(MacBook(\\s(Pro|Air))?|iMac|Mac(\\s(mini|Studio|Pro))?)|[A-Za-z0-9-]+-(MacBook|iMac|Mac)[A-Za-z0-9-]*(\\.local)?")
    /// A long random run (a key, a token): small and capital letters and
    /// digits mixed. Not a UUID or a hash (one case), not a symbol of a
    /// backtrace (`$s5Qeepl…`, `__CFRUNLOOP_…`).
    private static let longToken = regex("(?<![A-Za-z0-9_+/=$-])(?=[A-Za-z0-9_+/=-]*[a-z])(?=[A-Za-z0-9_+/=-]*[A-Z])(?=[A-Za-z0-9_+/=-]*[0-9])[A-Za-z0-9_+/=-]{32,}")

    /// Text that leaves the Mac (telemetry): the secrets, home folders, the
    /// person's and the Macs' names, emails and long tokens taken out. The
    /// promise in `Telemetry`: no file paths, no names.
    static func forTelemetry(_ text: String, names: Names = .current) -> String {
        var s = secrets(in: text)
        if names.home.count > 1 { s = s.replacingOccurrences(of: names.home, with: "~") }
        s = replace(usersPath, in: s, with: "/Users/<user>")
        s = replace(email, in: s, with: "<email>")
        for host in Set(names.hosts) where host.count >= 3 {
            s = s.replacingOccurrences(of: host, with: "<mac>", options: .caseInsensitive)
        }
        s = replace(macName, in: s, with: "<mac>")
        for user in Set(names.users).sorted(by: { $0.count > $1.count }) where user.count >= 3 {
            let word = "(?<![\\p{L}\\p{N}])" + NSRegularExpression.escapedPattern(for: user) + "(?![\\p{L}\\p{N}])"
            if let re = try? NSRegularExpression(pattern: word, options: .caseInsensitive) {
                s = replace(re, in: s, with: "<user>")
            }
        }
        s = replace(longToken, in: s, with: "<token>")
        return s
    }
}
