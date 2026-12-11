import Foundation

/// Servers for File > New SSH Terminal (0.4.14): the `Host` entries of
/// ~/.ssh/config (no wildcards). A `# qeepl-dir: /path` comment inside a
/// Host block makes the terminal start in that directory on the server.
/// The terminal runs a plain `ssh`, so a Qeepl restart reconnects it
/// (`TerminalPane.resumableCommand`).
struct SSHHost {
    let alias: String
    let target: String
    let directory: String?

    /// Every new SSH window owns a persistent remote terminal.
    var command: String { SSHSession.command(host: alias, directory: directory) }

    static func load() -> [SSHHost] {
        let url = FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent(".ssh/config")
        guard let text = try? String(contentsOf: url, encoding: .utf8) else { return [] }
        var hosts: [SSHHost] = []
        var aliases: [String] = []
        var hostName: String?
        var user: String?
        var dir: String?
        func flush() {
            for a in aliases where !a.contains("*") && !a.contains("?") {
                let target = [user, hostName ?? a].compactMap { $0 }.joined(separator: "@")
                hosts.append(SSHHost(alias: a, target: target, directory: dir))
            }
            aliases = []; hostName = nil; user = nil; dir = nil
        }
        for raw in text.components(separatedBy: .newlines) {
            let line = raw.trimmingCharacters(in: .whitespaces)
            if line.lowercased().hasPrefix("# qeepl-dir:") {
                dir = line.dropFirst("# qeepl-dir:".count).trimmingCharacters(in: .whitespaces)
                continue
            }
            if line.isEmpty || line.hasPrefix("#") { continue }
            let parts = line.split(maxSplits: 1, whereSeparator: { $0 == " " || $0 == "\t" || $0 == "=" })
            guard parts.count == 2 else { continue }
            let key = parts[0].lowercased()
            let value = parts[1].trimmingCharacters(in: .whitespaces)
            switch key {
            case "host":
                flush()
                aliases = value.split(separator: " ").map(String.init)
            case "match":
                flush()
            case "hostname": hostName = value
            case "user": user = value
            default: break
            }
        }
        flush()
        return hosts
    }
}
