import AppKit

/// Claude knows Qeepl by itself ("Qeepl puts it in by
/// itself"): at every launch the `qeepl` skill goes into every Claude
/// settings folder (`skills/qeepl/SKILL.md`, rewritten only when it changed)
/// and Qeepl's MCP server is added where it is missing (Claude Code per
/// profile, Codex). The skill is the memo (what Qeepl is, the tour of its
/// features), the MCP the hands (windows, notes, settings).
enum QeeplSkill {
    static let markdown = """
---
name: qeepl
description: Qeepl is the macOS canvas app this terminal runs in (the environment has QEEPL_WINDOW_ID). Use when the person asks what Qeepl is or where they are, how anything in Qeepl works (canvas, windows, notes, docking, settings, two Macs, Telegram), wants a tour of its features, or when you open, arrange or write Qeepl windows and notes.
---

# Qeepl

You are running in a terminal window of Qeepl, an endless zoomable canvas for terminals and notes on the Mac, laid over the desktop. People run many agents at once in it, each in its own window, and keep their tasks in notes next to them. Qeepl values simplicity: almost no interface, things happen by themselves, there is no manual. You are the manual.

## When the person asks "what is Qeepl?" or "where am I?"

Answer in the person's language, warmly and short (4 to 6 sentences): an endless canvas over the desktop where terminals with agents and notes live side by side; how to make a new window (the plus on an empty canvas, Option and right click elsewhere); that a note docked to this terminal becomes our shared task board; that everything else is quiet until needed. Then offer: "Want me to walk you through all of Qeepl's features?" If they say yes, go through the list below a few points at a time and ask whether to go on. Never paste the whole list at once.

## Features

1. **Canvas.** Endless and zoomable. Two-finger scroll pans, pinch or Cmd+scroll zooms, a two-finger double tap on the background switches between the overview and 100%. Option+scroll scrolls the window under the pointer; Option+drag on the background pans. The background is your desktop as is, frosted, or Solid (Settings). Solid has its own Wallpaper page: eleven blurred pictures, ten plain shades, or a picture of the person's own with Blur and Dim.
2. **New windows.** On an empty canvas a plus waits in the middle: it makes a terminal. Next to windows, hold Option near a window and pluses show in the free cells around it. Option+right click on the canvas opens a card: Terminal or Note right there. Cmd+T makes a terminal, Option+Cmd+N a note.
3. **New terminal.** It offers the subscriptions found on this Mac (Claude and each Claude profile, Codex, Gemini, Kimi) in their colors: a digit runs one at once, Esc keeps a plain shell. File > New Terminal On opens one on the other Mac or an ssh host.
4. **Windows.** They sit on a grid. Drag one by its title bar; dropping it on another window swaps them; resize by the edges in whole cells. Cmd+Z undoes moves and closes, Cmd+Shift+T brings back the last closed window. A double click on the title flies the camera to it. Right click opens a small card (Lock Window, text size, light terminals; for notes their color, light or dark, sharing).
5. **Notes.** Task boards for the person and agents: each task has a circle and a field under it where the person answers. Agents add tasks, spin the one they work on, ask questions as polls with clickable choices, and close tasks with a one-line result. Done tasks fold into Done. A note can be shared by link and commented on from the web.
6. **Docking.** Put a note next to a terminal and click the link knob on the seam between them. The agent in that terminal then keeps its tasks in that note, and wakes up when the person answers there, even after its turn ended. A dock holds the windows' size: undock first to make a docked window smaller (the knob in the way flashes red).
7. **Agents that wait.** A window whose agent waits gets a chip in its title bar; Claude's questions and permission menus also appear as cards at the bottom left, answerable with a click. Edge Glow lights the screen edge toward waiting windows off screen.
8. **Terminal extras.** Ticks on the right edge mark the person's prompts (click one to glide there), the prompt being answered stays pinned on top while reading back, copying Claude's text from the terminal keeps its paragraphs whole instead of broken screen lines, Claude's status line shows the model, context and subscription limits.
9. **Sleep.** Idle windows fall asleep after a while (Settings) and fade; a right click wakes them. Lock Window puts one to sleep at once.
10. **Two Macs.** Qeepl on another Mac of the person's on the same network shows its windows here as mirrors on one shared canvas; notes sync both ways (Settings > Macs).
11. **Phone.** A Telegram bot tells the person when an agent waits and lets them answer from the phone (Settings > Telegram Bot).
12. **Profiles.** Separate canvases for separate work (File > Profile).
13. **Settings.** Cmd+, opens a panel at the right edge of the canvas: background and wallpaper, window gap, tools, minimap, Edge Glow, sleep, other Macs. Terminal presets, the Telegram bot, note sharing, folder access, profiles and the keys are its deeper pages: each comes in as a card over the last, with an arrow back.
14. **Nothing gets lost.** Terminals keep running when Qeepl restarts or updates; windows, notes and conversations come back.

## Working in Qeepl yourself

- Use the `qeepl` MCP tools (`qeepl_*`) when they are there; otherwise the `qeeplctl` command (in PATH of every Qeepl terminal, `qeeplctl help`). Everything the person can do, you can: windows, notes, docking, settings (`qeepl_settings`).
- Create windows without taking focus and never move the person's camera unless asked.
- When this terminal is docked to a note, follow the note rules that come with the MCP server: one task per piece of work, spin the one you are on, close each with a one-line result, ask in the note with polls.

\(signature)
"""

    /// Marks the file as Qeepl's: only such a file is replaced, a person's
    /// own skill of the same name stays.
    static let signature = "_Qeepl keeps this file up to date by itself; edits here are replaced._"


    /// The skill into every Claude settings folder.
    /// Only folders that exist: a Mac without Claude gets no ~/.claude
    /// (the terminal presets would then offer a Claude that is not there).
    static func installEverywhere(dirs: [URL] = ClaudeHooks.configDirectories()) {
        for dir in dirs where FileManager.default.fileExists(atPath: dir.path) { install(into: dir) }
    }

    @discardableResult
    static func install(into dir: URL) -> Bool {
        let folder = dir.appendingPathComponent("skills/qeepl")
        let file = folder.appendingPathComponent("SKILL.md")
        let data = Data(markdown.utf8)
        if let old = try? Data(contentsOf: file) {
            if old == data { return false }
            guard String(data: old, encoding: .utf8)?.contains(signature) == true else { return false }
        }
        do {
            try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
            try data.write(to: file, options: .atomic)
            Log.info("skill", "qeepl skill into \(dir.lastPathComponent)")
            return true
        } catch {
            Log.error("skill", "qeepl skill into \(dir.path) failed: \(error)")
            return false
        }
    }
}

/// Qeepl's MCP server added to Claude Code (user scope, per profile) and
/// Codex where it is missing, through their own CLIs (they own their config
/// files). Only from the installed app: a test copy must not point the
/// person's agents at itself.
enum QeeplMCP {
    static var ctlPath: String { Bundle.main.bundleURL.appendingPathComponent("Contents/MacOS/qeeplctl").path }
    static var fromApplications: Bool { Bundle.main.bundleURL.path.hasPrefix("/Applications/") }

    /// The user config of a Claude profile: ~/.claude.json for ~/.claude,
    /// `<dir>/.claude.json` for the others.
    static func claudeConfig(for dir: URL, home: URL = FileManager.default.homeDirectoryForCurrentUser) -> URL {
        dir.standardizedFileURL.path == home.appendingPathComponent(".claude").standardizedFileURL.path
            ? home.appendingPathComponent(".claude.json") : dir.appendingPathComponent(".claude.json")
    }

    static func hasQeepl(claudeConfig url: URL) -> Bool {
        guard let data = try? Data(contentsOf: url),
              let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else { return false }
        return (json["mcpServers"] as? [String: Any])?["qeepl"] != nil
    }

    static func hasQeepl(codexConfig url: URL) -> Bool {
        guard let text = try? String(contentsOf: url, encoding: .utf8) else { return false }
        return text.contains("[mcp_servers.qeepl]")
    }

    /// A CLI where installers put it (the app's PATH is the bare system one).
    static func binary(_ name: String, home: URL = FileManager.default.homeDirectoryForCurrentUser) -> String? {
        let candidates = [home.appendingPathComponent(".local/bin/\(name)").path, "/opt/homebrew/bin/\(name)",
                          "/usr/local/bin/\(name)", home.appendingPathComponent(".claude/local/\(name)").path]
        return candidates.first { FileManager.default.isExecutableFile(atPath: $0) }
    }

    static func registerEverywhere() {
        guard fromApplications else { return }
        let home = FileManager.default.homeDirectoryForCurrentUser
        let dirs = ClaudeHooks.configDirectories()
        DispatchQueue.global(qos: .utility).async {
            if let claude = binary("claude") {
                for dir in dirs where !hasQeepl(claudeConfig: claudeConfig(for: dir)) {
                    var env = ProcessInfo.processInfo.environment
                    env["CLAUDE_CONFIG_DIR"] = dir.lastPathComponent == ".claude" ? nil : dir.path
                    run(claude, ["mcp", "add", "--scope", "user", "qeepl", "--", ctlPath, "mcp"], env: env, what: dir.lastPathComponent)
                }
            }
            let codexConfig = home.appendingPathComponent(".codex/config.toml")
            if FileManager.default.fileExists(atPath: home.appendingPathComponent(".codex").path),
               !hasQeepl(codexConfig: codexConfig), let codex = binary("codex") {
                run(codex, ["mcp", "add", "qeepl", "--", ctlPath, "mcp"], env: ProcessInfo.processInfo.environment, what: "codex")
            }
            // agy keeps its servers in ~/.gemini/config/mcp_config.json (0.4.372).
            if AgyHooks.present, !AgyHooks.hasQeeplMCP(), let agy = binary("agy") {
                run(agy, ["mcp", "add", "qeepl", ctlPath, "mcp"], env: ProcessInfo.processInfo.environment, what: "agy")
            }
        }
    }

    private static func run(_ tool: String, _ args: [String], env: [String: String], what: String) {
        let p = Process()
        p.executableURL = URL(fileURLWithPath: tool)
        p.arguments = args
        var env = env
        for key in env.keys where key.hasPrefix("CLAUDECODE") || key.hasPrefix("CLAUDE_CODE") { env[key] = nil }
        p.environment = env
        p.standardOutput = FileHandle.nullDevice
        p.standardError = FileHandle.nullDevice
        do {
            try p.run()
            p.waitUntilExit()
            if p.terminationStatus == 0 { Log.info("skill", "qeepl MCP added to \(what)") }
            else { Log.error("skill", "qeepl MCP into \(what) exited \(p.terminationStatus)") }
        } catch {
            Log.error("skill", "qeepl MCP into \(what) failed: \(error)")
        }
    }
}
