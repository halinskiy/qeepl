import Foundation

/// A named server-side terminal survives a Qeepl/SSH reconnect. It uses a
/// separate tmux socket and no user config, status bar, prefix or mouse grabs.
enum SSHSession {
    static let marker = "# qeepl-session:"
    /// tmux draws on the alternate screen by default: the Qeepl pane then has no
    /// scrollback and the wheel turns into arrow keys, paging through Claude's
    /// prompt history. Without smcup/rmcup the output scrolls into the pane's own
    /// history like a local terminal (0.4.52).
    static let tmuxStart = "exec tmux -u -L qeepl -f /dev/null"
    static let mainScreen = "set-option -sa terminal-overrides ',*:smcup@:rmcup@' \\;"

    static func remoteCommand(id: String, directory: String? = nil, start: String? = nil) -> String {
        let name = "qeepl-" + id.lowercased().filter { $0.isLetter || $0.isNumber || $0 == "-" }
        let entry = start ?? "exec \"$SHELL\" -l"
        let launch = "export PATH=\"$HOME/.local/bin:$PATH\"; "
            + (directory.map { "cd " + TerminalPane.shellQuote($0) + " && " } ?? "")
        // -A attaches without re-running entry when this session already
        // exists. The login shell resolves the remote user's actual PATH.
        let shell = "\"$SHELL\" -lc " + TerminalPane.shellQuote(launch + entry)
        return """
        \(marker)\(name)
        if command -v tmux >/dev/null 2>&1; then
          \(tmuxStart) \(mainScreen) new-session -A -s \(TerminalPane.shellQuote(name)) -e LC_QEEPL=1 \(TerminalPane.shellQuote(shell)) \\; set-option status off \\; set-option prefix None \\; set-option prefix2 None \\; set-option mouse off \\; set-option -s escape-time 0 \\; set-option -w allow-passthrough on
        else
          \(shell)
        fi
        """
    }

    static func command(host: String, directory: String?, id: String = UUID().uuidString) -> String {
        ["ssh", "-t", host, remoteCommand(id: id, directory: directory)]
            .map(TerminalPane.shellQuote).joined(separator: " ")
    }

    /// Upgrade old saved interactive SSH commands once. Remote jobs such as
    /// `ssh host deploy.sh`, forwarding-only and control commands stay intact.
    static func upgradeSavedCommand(_ command: String, windowID: String) -> String {
        guard let argv = shellWords(command), canManage(argv), let connection = connectionArguments(argv) else { return command }
        let remote = argv.dropFirst(connection.count).joined(separator: " ")
        if remote.hasPrefix(marker) {
            // Sessions saved before 0.4.52 still start tmux on the alternate screen.
            guard !remote.contains("smcup@"), remote.contains(tmuxStart + " new-session") else { return command }
            let fixed = remote.replacingOccurrences(of: tmuxStart + " new-session",
                                                    with: tmuxStart + " " + mainScreen + " new-session")
            return (connection + [fixed]).map(TerminalPane.shellQuote).joined(separator: " ")
        }
        var args = connection
        if !args.contains("-t") && !args.contains("-tt") { args.insert("-t", at: 1) }
        args.append(remoteCommand(id: windowID, start: remote.isEmpty ? nil : remote))
        return args.map(TerminalPane.shellQuote).joined(separator: " ")
    }

    static func canManage(_ argv: [String]) -> Bool {
        guard let connection = connectionArguments(argv), isInteractive(connection) else { return false }
        let remote = argv.dropFirst(connection.count).joined(separator: " ")
        if remote.isEmpty || remote.hasPrefix(marker) { return true }
        for shell in ["exec $SHELL -l", "exec \"$SHELL\" -l"] {
            if remote == shell { return true }
            let suffix = " && " + shell
            if remote.hasPrefix("cd "), remote.hasSuffix(suffix),
               let directory = shellWords(String(remote.dropFirst(3).dropLast(suffix.count))),
               directory.count == 1 { return true }
        }
        return false
    }

    private static func isInteractive(_ connection: [String]) -> Bool {
        // Both -o RemoteCommand=... and -oRemoteCommand=... conflict with
        // an explicit command and must retain the user's original job.
        if connection.contains(where: { $0.lowercased().contains("remotecommand") }) { return false }
        let valued = Set("BbcDEeFIiJLlmOoPpQRSWw")
        var skip = false
        for arg in connection.dropFirst().dropLast() {
            if skip { skip = false; continue }
            guard arg.hasPrefix("-") else { continue }
            let flags = Array(arg.dropFirst())
            for (index, flag) in flags.enumerated() {
                if "NTOWfs".contains(flag) { return false }
                if valued.contains(flag) { skip = index == flags.count - 1; break }
            }
        }
        return true
    }

    /// Tokenize only the quoted argv serialization used by session saves.
    /// Anything requiring shell expansion is left for the user's shell.
    private static func shellWords(_ source: String) -> [String]? {
        var words: [String] = [], word = "", quote: Character?, escaped = false, started = false
        for c in source {
            if escaped { word.append(c); escaped = false; started = true; continue }
            if c == "\\", quote != "'" { escaped = true; started = true; continue }
            if let q = quote {
                if c == q { quote = nil } else { word.append(c) }
                continue
            }
            if c == "\"" { return nil } // not part of shellQuote's argv serialization
            if c == "'" { quote = c; started = true }
            else if c.isWhitespace {
                if started { words.append(word); word = ""; started = false }
            } else if ";|&<>`$*?()".contains(c) { return nil }
            else { word.append(c); started = true }
        }
        guard quote == nil, !escaped else { return nil }
        if started { words.append(word) }
        return words
    }

    /// Preserve all connection flags, but never mistake an option's argument
    /// for the destination. No shell evaluation or parsing of remote code.
    static func connectionArguments(_ argv: [String]) -> [String]? {
        guard let first = argv.first, URL(fileURLWithPath: first).lastPathComponent == "ssh" else { return nil }
        let valued = Set("BbcDEeFIiJLlmOoPpQRSWw")
        var i = 1
        while i < argv.count {
            let arg = argv[i]
            if arg == "--" {
                guard i + 1 < argv.count else { return nil }
                return Array(argv.prefix(i + 2))
            }
            if !arg.hasPrefix("-") { return Array(argv.prefix(i + 1)) }
            guard arg.count > 1 else { return nil }
            let flags = Array(arg.dropFirst())
            if let index = flags.firstIndex(where: { valued.contains($0) }), index == flags.count - 1 { i += 1 }
            i += 1
        }
        return nil
    }

    /// The options of `connectionArguments` (without "ssh"), less port
    /// forwarding: -L, -R, -D, -W and the *Forward keywords of -o (26.12). A
    /// second, quiet ssh beside the terminal's own must not bind its ports
    /// again, and -W would turn it into a pipe to another host instead of
    /// running its command. Flags in one word keep the rest ("-NL 80:h:80"
    /// stays "-N"). The destination and what follows it stay as they are.
    static func withoutForwarding(_ args: [String]) -> [String] {
        let valued = Set("BbcDEeFIiJLlmOoPpQRSWw"), forwarding = Set("LRDW")
        let keywords: Set<String> = ["localforward", "remoteforward", "dynamicforward"]
        var out: [String] = []
        var i = 0
        while i < args.count {
            let arg = args[i]
            guard arg != "--", arg.hasPrefix("-"), arg.count > 1 else {
                out += args[i...]
                break
            }
            let flags = Array(arg.dropFirst())
            guard let at = flags.firstIndex(where: { valued.contains($0) }) else {
                out.append(arg)
                i += 1
                continue
            }
            let inline = at < flags.count - 1
            let value = inline ? String(flags[(at + 1)...]) : (i + 1 < args.count ? args[i + 1] : "")
            let keyword = value.prefix { $0 != "=" && !$0.isWhitespace }.lowercased()
            if forwarding.contains(flags[at]) || (flags[at] == "o" && keywords.contains(keyword)) {
                if at > 0 { out.append("-" + String(flags[..<at])) }
            } else {
                out.append(arg)
                if !inline, i + 1 < args.count { out.append(args[i + 1]) }
            }
            i += inline ? 1 : 2
        }
        return out
    }
}

struct SSHAgentSession {
    let id: String
    let cwd: String
    let profile: String?
    let skipPermissions: Bool
    let permissionMode: String?

    init?(event: [String: Any]) {
        guard let id = event["session_id"] as? String, UUID(uuidString: id) != nil,
              let cwd = event["cwd"] as? String, cwd.hasPrefix("/") else { return nil }
        self.id = id
        self.cwd = cwd
        profile = event["claude_config_dir"] as? String
        skipPermissions = event["skip_permissions"] as? Bool == true
        permissionMode = (event["permission_mode"] as? String).flatMap {
            ["default", "acceptEdits", "bypassPermissions", "plan", "auto", "dontAsk"].contains($0) ? $0 : nil
        }
    }

    var command: String {
        var args = ["claude", "--resume", id]
        if skipPermissions { args.append("--dangerously-skip-permissions") }
        if let permissionMode { args += ["--permission-mode", permissionMode] }
        let prefix = profile.map { "CLAUDE_CONFIG_DIR=" + TerminalPane.shellQuote($0) + " " } ?? ""
        return prefix + args.map(TerminalPane.shellQuote).joined(separator: " ") + "; exec \"$SHELL\" -l"
    }
}
