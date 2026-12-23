import AppKit
@preconcurrency import UserNotifications

/// What a terminal is doing, as the menu bar item, the Dock and notifications
/// see it (0.4.9). `done` and `asking` are the two "come look" states; they
/// stay until the window is visited or the person types there.
enum AgentState: String {
    case idle, working, done, asking
}

/// One place that watches every terminal on the canvas (local and mirrored)
/// and tells the person, outside Qeepl, when to come back: a count in the
/// menu bar, a Dock badge and bounce, and a notification.
///
/// Sources of truth, best first: Claude Code hooks (`qeeplctl agent-hook`,
/// exact "working", "finished", "asks you"), then the output heuristic every
/// terminal already had (a burst of output and 10 s of silence = done; output
/// streaming right now = working).
@MainActor
final class ActivityCenter: NSObject, NSMenuDelegate, UNUserNotificationCenterDelegate {
    static let shared = ActivityCenter()

    weak var controller: CanvasViewController?
    private var statusItem: NSStatusItem?
    private let menu = NSMenu()
    /// Runs only while some terminal streams output: "working" decays on its
    /// own once output stops, nothing else would refresh the count.
    private var tick: Timer?
    private var lastWorking = -1
    private var lastWaiting = -1
    private var lastUpdate: String?

    /// A staged update waiting for a restart (from the Sparkle driver).
    private(set) var updateVersion: String?
    private var installUpdate: (() -> Void)?

    static var notificationsEnabled: Bool {
        get { UserDefaults.standard.object(forKey: "AgentNotifications") as? Bool ?? true }
        set { UserDefaults.standard.set(newValue, forKey: "AgentNotifications") }
    }

    func start(controller: CanvasViewController) {
        self.controller = controller
        let item = NSStatusBar.system.statusItem(withLength: NSStatusItem.variableLength)
        item.button?.imagePosition = .imageLeading
        menu.delegate = self
        item.menu = menu
        statusItem = item
        UNUserNotificationCenter.current().delegate = self
        UNUserNotificationCenter.current().getDeliveredNotifications { delivered in
            let all = delivered.compactMap { notification -> AgentNotice? in
                let content = notification.request.content
                guard let id = content.userInfo["window"] as? String else { return nil }
                return AgentNotice(id: content.userInfo["historyID"] as? String
                    ?? "delivered-\(notification.request.identifier)-\(notification.date.timeIntervalSince1970)",
                    windowID: id, title: content.title, body: content.body, date: notification.date)
            }
            // "Finished" from before 0.4.192 leaves the Notification Center too.
            let finished = all.filter(\.isFinished).map { "qeepl-" + $0.windowID }
            if !finished.isEmpty { UNUserNotificationCenter.current().removeDeliveredNotifications(withIdentifiers: finished) }
            let notices = all.filter { !$0.isFinished }
            Task { @MainActor in NotificationHistory.shared.merge(notices) }
        }
        refresh()
    }

    // MARK: - State

    struct Entry {
        let window: CanvasWindowView
        let state: AgentState
    }

    func entries() -> [Entry] {
        guard let controller else { return [] }
        return controller.canvasWindows.compactMap { w in
            guard w.kind == .terminal || w.kind == .remote else { return nil }
            return Entry(window: w, state: w.agentState)
        }
    }

    /// Any pane printed output: keep the count live while it streams.
    func outputSeen() {
        guard tick == nil else { return }
        let t = Timer(timeInterval: 1, repeats: true) { _ in
            MainActor.assumeIsolated { ActivityCenter.shared.timerTick() }
        }
        t.tolerance = 0.3
        RunLoop.main.add(t, forMode: .common)
        tick = t
        refresh()
    }

    private func timerTick() {
        refresh()
        if !entries().contains(where: { $0.state == .working }) {
            tick?.invalidate()
            tick = nil
        }
    }

    /// A window went into or out of a "come look" state.
    func attentionChanged(_ w: CanvasWindowView, to state: AgentState?, message: String?) {
        refresh()
        // A poll, a question, a permission: a notice everywhere. "Finished"
        // stays in Qeepl's own list until the window is visited (30.11: the
        // window was red and the list empty), never in Telegram or macOS.
        // What stopped asking or was seen leaves the list.
        guard let state, state == .asking else {
            NotificationHistory.shared.resolve(windowID: w.id)
            clearNotification(windowID: w.id)
            if state == .done {
                NotificationHistory.shared.append(AgentNotice(windowID: w.id, title: w.title,
                    body: AgentNotice.body(state: .done, message: nil, host: w.hostBadge), date: Date()))
            }
            return
        }
        // Away from the Mac: the agent's word goes to Telegram too (the Telegram bot, 0.4.177).
        TelegramBot.shared.attention(w, state: state, message: message)
        let notice = AgentNotice(windowID: w.id, title: w.title,
            body: AgentNotice.body(state: state, message: message, host: w.hostBadge), date: Date())
        NotificationHistory.shared.append(notice)
        // The person is looking at Qeepl: the chip on the window is enough.
        guard !NSApp.isActive else { return }
        NSApp.requestUserAttention(.informationalRequest)
        notify(notice, state: state)
    }

    func setUpdate(version: String?, install: (() -> Void)?) {
        let isNew = version != nil && version != updateVersion
        updateVersion = version
        installUpdate = install
        refresh()
        if isNew, !NSApp.isActive { NSApp.requestUserAttention(.informationalRequest) }
    }

    func refresh() {
        sweepHistory()
        // Refresh visible status colors even when the total count is unchanged
        // (one terminal stops while another starts). Showing the map redraws it.
        controller?.minimap.contentChanged()
        let all = entries()
        let highlight = WorkingHighlight.enabled
        for e in all { e.window.showsWorking = highlight && e.state == .working }
        let working = all.filter { $0.state == .working }.count
        let waiting = all.filter { $0.state == .done || $0.state == .asking }.count
        // Only on change: every badgeLabel write redraws the Dock tile and
        // cuts a running bounce short, and refresh() runs once a second
        // while anything works.
        let badge = waiting > 0 ? "\(waiting)" : nil
        if NSApp.dockTile.badgeLabel != badge { NSApp.dockTile.badgeLabel = badge }
        guard working != lastWorking || waiting != lastWaiting || updateVersion != lastUpdate else { return }
        lastWorking = working
        lastWaiting = waiting
        lastUpdate = updateVersion
        renderStatusItem(working: working, waiting: waiting)
    }

    // MARK: - Menu bar

    /// Size and color go in one configuration: a second
    /// withSymbolConfiguration replaces the first, and the menu dots lost
    /// their color (black dots, 0.4.96).
    func symbol(_ name: String, color: NSColor? = nil, size: CGFloat = 13) -> NSImage? {
        var config = NSImage.SymbolConfiguration(pointSize: size, weight: .regular)
        if let color { config = config.applying(.init(paletteColors: [color])) }
        return NSImage(systemSymbolName: name, accessibilityDescription: nil)?
            .withSymbolConfiguration(config)
    }

    /// `[terminal] 3  [bell] 1  [arrow]`: terminals working now, terminals
    /// waiting for the person, an update ready. Nothing at all: the bare icon.
    private func renderStatusItem(working: Int, waiting: Int) {
        guard let button = statusItem?.button else { return }
        let icon = symbol("terminal.fill")
        icon?.isTemplate = true
        button.image = icon
        let title = NSMutableAttributedString()
        let font = NSFont.monospacedDigitSystemFont(ofSize: 13, weight: .medium)
        func text(_ s: String, _ color: NSColor = .labelColor) { // color: data (the menu bar follows macOS)
            title.append(NSAttributedString(string: s, attributes: [.font: font, .foregroundColor: color]))
        }
        func image(_ name: String, _ color: NSColor) {
            guard let img = symbol(name, color: color) else { return }
            let a = NSTextAttachment()
            a.image = img
            a.bounds = NSRect(x: 0, y: -2, width: img.size.width, height: img.size.height)
            title.append(NSAttributedString(attachment: a))
        }
        if working > 0 { text(" \(working)") }
        if waiting > 0 {
            text("  ")
            image("bell.fill", Palette.action)
            text(" \(waiting)", Palette.action)
        }
        if updateVersion != nil {
            text("  ")
            image("arrow.down.circle.fill", Palette.success.dark)
        }
        button.attributedTitle = title
        button.toolTip = L("Qeepl: %@ working, %@ waiting for you", "\(working)", "\(waiting)")
    }

    nonisolated func menuNeedsUpdate(_ menu: NSMenu) {
        MainActor.assumeIsolated { rebuildMenu() }
    }

    private func rebuildMenu() {
        menu.removeAllItems()
        let all = entries()
        let groups: [(String, AgentState, NSColor)] = [
            (L("Needs You"), .asking, Palette.action),
            (L("Done"), .done, Palette.alert),
            (L("Working"), .working, Palette.secondary),
        ]
        var any = false
        for (header, state, color) in groups {
            let list = all.filter { $0.state == state }
            guard !list.isEmpty else { continue }
            if any { menu.addItem(.separator()) }
            any = true
            menu.addItem(NSMenuItem.sectionHeader(title: header))
            for e in list {
                var title = e.window.title
                if let host = e.window.hostBadge { title += "  (\(host))" }
                if state == .asking, let m = e.window.agentMessage, !m.isEmpty { title += ": \(m)" }
                let item = NSMenuItem(title: String(title.prefix(90)), action: #selector(openWindow(_:)),
                                      keyEquivalent: "")
                item.target = self
                item.representedObject = e.window.id
                item.image = symbol("circle.fill", color: color, size: 8)
                menu.addItem(item)
            }
        }
        if !any {
            let idle = all.isEmpty ? L("No terminals") : L("All %d terminals idle", all.count)
            let item = NSMenuItem(title: idle, action: nil, keyEquivalent: "")
            item.isEnabled = false
            menu.addItem(item)
        }
        menu.addItem(.separator())
        if let v = updateVersion {
            let item = NSMenuItem(title: L("Restart to Update (%@)", v), action: #selector(restartToUpdate),
                                  keyEquivalent: "")
            item.target = self
            menu.addItem(item)
        } else {
            let item = NSMenuItem(title: L("Check for Updates…"), action: #selector(checkUpdates),
                                  keyEquivalent: "")
            item.target = self
            menu.addItem(item)
        }
        let notes = NSMenuItem(title: L("Notifications"), action: #selector(toggleNotifications),
                               keyEquivalent: "")
        notes.target = self
        notes.state = Self.notificationsEnabled ? .on : .off
        menu.addItem(notes)
        if !ClaudeHooks.installed {
            let hooks = NSMenuItem(title: L("Track Claude Code Exactly…"), action: #selector(installHooks),
                                   keyEquivalent: "")
            hooks.target = self
            hooks.toolTip = L("Adds Qeepl hooks to the Claude Code settings (~/.claude and every profile next to it): finished and asking states come straight from Claude Code")
            menu.addItem(hooks)
        }
        menu.addItem(.separator())
        let show = NSMenuItem(title: L("Show Qeepl"), action: #selector(showApp), keyEquivalent: "")
        show.target = self
        menu.addItem(show)
    }

    @objc private func openWindow(_ sender: NSMenuItem) {
        guard let id = sender.representedObject as? String else { return }
        focus(windowID: id)
    }

    func focus(windowID id: String) {
        showApp()
        guard let controller, let w = controller.canvasWindows.first(where: { $0.id == id }) else { return }
        controller.flyToWindow(w)
    }

    @objc private func showApp() {
        NSApp.activate(ignoringOtherApps: true)
        NSApp.windows.first { $0.contentViewController is CanvasViewController }?.makeKeyAndOrderFront(nil)
    }

    @objc private func restartToUpdate() {
        if let install = installUpdate {
            installUpdate = nil
            install()
        } else {
            // The banner was closed: a fresh check finds the staged update and installs it.
            UpdateController.shared.checkFromMenu()
        }
    }

    @objc private func checkUpdates() {
        UpdateController.shared.checkFromMenu()
    }

    @objc private func toggleNotifications() {
        Self.notificationsEnabled.toggle()
        if Self.notificationsEnabled { requestNotificationPermission() }
    }

    @objc private func installHooks() {
        do {
            try ClaudeHooks.install()
            Toast.shared.show(L("Claude Code hooks added"), kind: .success)
        } catch {
            Toast.shared.show(L("Couldn't update Claude settings", "\(error.localizedDescription)"), kind: .error)
        }
    }

    // MARK: - Notifications

    private func requestNotificationPermission() {
        UNUserNotificationCenter.current().requestAuthorization(options: [.alert, .sound, .badge]) { granted, error in
            Log.info("activity", "notification permission granted=\(granted) \(error?.localizedDescription ?? "")")
        }
    }

    /// Own soft music-box chime (0.4.57). The notification daemon looked the
    /// bundled file up through LaunchServices, which can resolve the bundle id
    /// to another Qeepl.app copy without it, and played nothing custom; a copy
    /// in ~/Library/Sounds is found by name every time (0.4.61).
    static let chime: UNNotificationSound = {
        guard let source = Bundle.main.url(forResource: "notify", withExtension: "caf") else { return .default }
        let fm = FileManager.default
        let dir = fm.homeDirectoryForCurrentUser.appendingPathComponent("Library/Sounds", isDirectory: true)
        let target = dir.appendingPathComponent("Qeepl Chime.caf")
        do {
            if fm.contentsEqual(atPath: source.path, andPath: target.path) == false {
                try fm.createDirectory(at: dir, withIntermediateDirectories: true)
                try? fm.removeItem(at: target)
                try fm.copyItem(at: source, to: target)
            }
        } catch {
            Log.error("notify", "could not install chime: \(error)")
            return UNNotificationSound(named: UNNotificationSoundName("notify.caf"))
        }
        return UNNotificationSound(named: UNNotificationSoundName("Qeepl Chime.caf"))
    }()

    private func notify(_ notice: AgentNotice, state: AgentState) {
        guard Self.notificationsEnabled, Bundle.main.bundleURL.pathExtension == "app" else { return }
        let content = UNMutableNotificationContent()
        content.title = notice.title
        content.body = notice.body
        content.sound = Self.chime
        content.userInfo = ["window": notice.windowID, "historyID": notice.id]
        // One notification per window: a newer state replaces the older one.
        let request = UNNotificationRequest(identifier: "qeepl-\(notice.windowID)", content: content, trigger: nil)
        let center = UNUserNotificationCenter.current()
        center.getNotificationSettings { settings in
            if settings.authorizationStatus == .notDetermined {
                center.requestAuthorization(options: [.alert, .sound, .badge]) { granted, _ in
                    if granted { center.add(request) }
                }
            } else {
                center.add(request)
            }
        }
        Telemetry.shared.bump("agent_notify_\(state.rawValue)", group: "activity")
    }

    private var historySweptAt = Date.distantPast

    /// Notices of windows that no longer ask leave the history (every 10 s at
    /// most, not while the canvas is being restored).
    private func sweepHistory() {
        guard let controller, !controller.isRestoring, Date().timeIntervalSince(historySweptAt) > 10 else { return }
        historySweptAt = Date()
        let byID = Dictionary(controller.canvasWindows.map { ($0.id, $0) }, uniquingKeysWith: { a, _ in a })
        NotificationHistory.shared.keepOnly(asking: { id in byID[id].map { $0.attention == .asking || $0.attention == .done } })
    }

    /// The window was visited: its notification has served its purpose.
    func clearNotification(windowID: String) {
        guard Bundle.main.bundleURL.pathExtension == "app" else { return }
        UNUserNotificationCenter.current().removeDeliveredNotifications(withIdentifiers: ["qeepl-\(windowID)"])
    }

    nonisolated func userNotificationCenter(_ center: UNUserNotificationCenter,
                                            didReceive response: UNNotificationResponse,
                                            withCompletionHandler completionHandler: @escaping () -> Void) {
        let id = response.notification.request.content.userInfo["window"] as? String
        DispatchQueue.main.async {
            if let id { ActivityCenter.shared.focus(windowID: id) }
            completionHandler()
        }
    }

    nonisolated func userNotificationCenter(_ center: UNUserNotificationCenter,
                                            willPresent notification: UNNotification,
                                            withCompletionHandler completionHandler: @escaping (UNNotificationPresentationOptions) -> Void) {
        completionHandler([.banner, .sound])
    }
}

/// Claude Code reports its own state into the Qeepl terminal it runs in:
/// hooks in its settings.json (~/.claude and every profile folder) call `qeeplctl agent-hook`, which reads
/// the hook's JSON from stdin and tags it with `QEEPL_WINDOW_ID` (set in every
/// Qeepl shell). Outside Qeepl the variable is empty and the hook does nothing.
enum ClaudeHooks {
    /// SessionStart (0.4.74) pins the conversation id the moment Claude
    /// starts, so a restart never has to guess it from transcript mtimes.
    static let events = ["SessionStart", "UserPromptSubmit", "PreToolUse", "PostToolUse", "Stop", "StopFailure", "Notification", "SessionEnd"]
    static let command = "[ -z \"$QEEPL_WINDOW_ID\" ] || qeeplctl agent-hook >/dev/null 2>&1 || true"
    /// Sync, unlike the rest: its stdout adds context to the prompt, so a
    /// linked Claude knows its partner (`qeeplctl link-context`, 0.4.66).
    /// On a Mac with a load of 30 the hook took seven seconds to start, and
    /// at three Claude had given up on it: Reply's quote was lost (0.4.450).
    static let linkTimeout = 20
    static let linkCommand = "[ -z \"$QEEPL_WINDOW_ID\" ] || qeeplctl link-context 2>/dev/null || true"
    /// Sync too: a Claude docked to a note gets the person's new answers
    /// after its steps and is held at Stop while one waits (0.4.108).
    static let noteCommand = "[ -z \"$QEEPL_WINDOW_ID\" ] || qeeplctl note-hook 2>/dev/null || true"
    /// PreToolUse (0.4.159): a step without a spinner in the note does not run.
    static let noteEvents = ["PreToolUse", "PostToolUse", "Stop"]
    /// Stop, in the background (0.4.216: «1 shell» under every
    /// docked agent, its own `qeeplctl note-watch`): Claude runs it after each
    /// turn without waiting (`asyncRewake`) and is woken by what it prints when
    /// it exits 2, the person's answers in the docked note. Its stderr is the
    /// message, so it is not thrown away.
    static let wakeCommand = "[ -z \"$QEEPL_WINDOW_ID\" ] || qeeplctl note-wake"
    static let wakeHook: [String: Any] = [
        "type": "command", "command": wakeCommand, "asyncRewake": true,
        // A day: the person may answer the next morning; Claude kills the
        // hook at its timeout, and quitting Claude kills it at once.
        "timeout": 86400,
        "rewakeSummary": "Qeepl: an answer in the note", "rewakeMessage": "Qeepl:",
    ]
    /// The first Claude Code known to run a Stop hook in the background with
    /// `asyncRewake` (its changelog fixes it in 2.1.287). An older one would
    /// run it in the Stop itself: `qeeplctl note-wake` checks the same and
    /// leaves at once there, and Qeepl does not put it into settings for one.
    static let wakeMinimumVersion = [2, 1, 287]
    /// The newest Claude Code installed by its own installer
    /// (`~/.local/share/claude/versions/<x.y.z>`); nil for other installs.
    static var installedClaudeVersion: () -> [Int]? = {
        let dir = home.appendingPathComponent(".local/share/claude/versions")
        let names = (try? FileManager.default.contentsOfDirectory(atPath: dir.path)) ?? []
        return names.compactMap(version(of:)).max { $0.lexicographicallyPrecedes($1) }
    }
    static func version(of name: String) -> [Int]? {
        let parts = name.split(separator: ".").map { Int($0) }
        guard parts.count == 3, parts.allSatisfy({ $0 != nil }) else { return nil }
        return parts.compactMap { $0 }
    }
    static var wakesInBackground: Bool {
        guard let v = installedClaudeVersion() else { return false }
        return !v.lexicographicallyPrecedes(wakeMinimumVersion)
    }

    static var home = FileManager.default.homeDirectoryForCurrentUser

    /// Every Claude settings folder on this Mac (0.4.143): ~/.claude, the
    /// profiles next to it (`~/.claude-<name>`, used as CLAUDE_CONFIG_DIR),
    /// and any other CLAUDE_CONFIG_DIR a Qeepl terminal has run Claude with.
    /// A Claude started with a profile reads only that folder's settings,
    /// so hooks in ~/.claude alone left it unknown to Qeepl: no state, no
    /// note docking, no conversation id for the restart.
    static func configDirectories() -> [URL] {
        let fm = FileManager.default
        var dirs = [home.appendingPathComponent(".claude")]
        let names = (try? fm.contentsOfDirectory(atPath: home.path)) ?? []
        for name in names.sorted() where name.hasPrefix(".claude-") {
            let dir = home.appendingPathComponent(name)
            if looksLikeConfigDirectory(dir) { dirs.append(dir) }
        }
        for path in UserDefaults.standard.stringArray(forKey: seenKey) ?? [] {
            let dir = URL(fileURLWithPath: path)
            if looksLikeConfigDirectory(dir) { dirs.append(dir) }
        }
        var seen = Set<String>()
        return dirs.filter { seen.insert($0.standardizedFileURL.resolvingSymlinksInPath().path).inserted }
    }

    /// A folder Claude has run with: it keeps settings, transcripts or sessions there.
    static func looksLikeConfigDirectory(_ dir: URL) -> Bool {
        var isDir: ObjCBool = false
        guard FileManager.default.fileExists(atPath: dir.path, isDirectory: &isDir), isDir.boolValue else { return false }
        return ["settings.json", "projects", "sessions"].contains {
            FileManager.default.fileExists(atPath: dir.appendingPathComponent($0).path)
        }
    }

    private static let seenKey = "claude.configDirectories"
    private static var noticed = Set<String>()

    /// A terminal runs Claude with this CLAUDE_CONFIG_DIR: once the person
    /// opted in to hooks anywhere, that folder gets them too.
    static func notice(configDirectory path: String) {
        guard noticed.insert(path).inserted else { return }
        let dir = URL(fileURLWithPath: path)
        guard looksLikeConfigDirectory(dir), installed else { return }
        var seen = UserDefaults.standard.stringArray(forKey: seenKey) ?? []
        if !seen.contains(path) {
            seen.append(path)
            UserDefaults.standard.set(seen, forKey: seenKey)
        }
        do { try install(into: dir.appendingPathComponent("settings.json")) }
        catch { Log.error("activity", "claude hooks into \(path) failed: \(error)") }
    }

    /// Hooks added by an older Qeepl miss newer events (StopFailure,
    /// 0.4.61) and newer settings folders (0.4.143); fill them in at
    /// launch, only where the person opted in.
    static func upgradeIfInstalled() {
        guard installed else { return }
        do { try install() } catch { Log.error("activity", "claude hooks upgrade failed: \(error)") }
    }

    /// The person opted in: some settings folder has Qeepl's hooks.
    static var installed: Bool {
        configDirectories().contains { hasHooks($0.appendingPathComponent("settings.json")) }
    }

    /// The settings folder of a Claude conversation file
    /// (`<folder>/projects/<project>/<session>.jsonl`) runs Qeepl's prompt
    /// hook, so a Reply quote reaches that Claude through it.
    static func promptHookInstalled(transcript: String) -> Bool {
        let projects = ((transcript as NSString).deletingLastPathComponent as NSString).deletingLastPathComponent
        guard (projects as NSString).lastPathComponent == "projects" else { return false }
        let settings = ((projects as NSString).deletingLastPathComponent as NSString).appendingPathComponent("settings.json")
        guard let text = try? String(contentsOfFile: settings, encoding: .utf8) else { return false }
        return text.contains("qeeplctl link-context")
    }

    static func hasHooks(_ url: URL) -> Bool {
        guard let data = try? Data(contentsOf: url),
              let text = String(data: data, encoding: .utf8) else { return false }
        return text.contains("qeeplctl agent-hook")
    }

    /// Hooks into every Claude settings folder; the first error is thrown
    /// after the other folders are done. Returns the folders written.
    @discardableResult
    static func install() throws -> [URL] {
        var firstError: Error?
        var done: [URL] = []
        for dir in configDirectories() {
            do {
                try install(into: dir.appendingPathComponent("settings.json"))
                done.append(dir)
            } catch {
                Log.error("activity", "claude hooks into \(dir.path) failed: \(error)")
                if firstError == nil { firstError = error }
            }
        }
        if let firstError { throw firstError }
        return done
    }

    /// The status line that hands Claude's numbers to Qeepl inside a Qeepl
    /// terminal and runs the person's own command (if any) outside it; nil
    /// when it is already ours.
    static func statusLine(wrapping current: [String: Any]?) -> [String: Any]? {
        var old = (current?["command"] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        if old.contains("qeeplctl statusline") {
            // Ours, maybe an older form: get the person's own command back.
            let parts = old.components(separatedBy: " ")
            if let i = parts.firstIndex(of: "--then"), i + 1 < parts.count,
               let data = Data(base64Encoded: parts[i + 1].trimmingCharacters(in: CharacterSet(charactersIn: ";"))) {
                old = String(decoding: data, as: UTF8.self)
            } else {
                old = ""
            }
        }
        // `||`: a Qeepl too old for `statusline` fails it, and the person's
        // own line runs as before; a new one exits 0 and takes the numbers.
        let command = old.isEmpty
            ? "[ -z \"$QEEPL_WINDOW_ID\" ] || qeeplctl statusline 2>/dev/null || true"
            : "[ -n \"$QEEPL_WINDOW_ID\" ] && qeeplctl statusline --then \(Data(old.utf8).base64EncodedString()) 2>/dev/null || \(old)"
        // Claude draws the line again on its own events only: a quiet
        // conversation kept limits and days from hours ago.
        // A person's own interval stays.
        let refresh = current?["refreshInterval"] == nil
        if current?["command"] as? String == command, !refresh { return nil }
        var status = current ?? [:]
        status["type"] = "command"
        status["command"] = command
        if refresh { status["refreshInterval"] = statusRefresh }
        return status
    }

    /// Seconds between Claude's own redraws of the status line.
    static let statusRefresh = 60

    /// Adds one async hook per event, keeping everything already there.
    /// The prompt hook an older Qeepl installed, with today's timeout; nil
    /// when nothing has to change. One the person made longer stays.
    static func withLinkTimeout(_ groups: [[String: Any]]) -> [[String: Any]]? {
        var changed = false
        let out = groups.map { group -> [String: Any] in
            guard let hooks = group["hooks"] as? [[String: Any]] else { return group }
            var group = group
            group["hooks"] = hooks.map { hook -> [String: Any] in
                guard (hook["command"] as? String)?.contains("qeeplctl link-context") == true,
                      let now = hook["timeout"] as? Int, now < linkTimeout else { return hook }
                var hook = hook
                hook["timeout"] = linkTimeout
                changed = true
                return hook
            }
            return group
        }
        return changed ? out : nil
    }

    /// Idempotent; the first run leaves a backup next to the file.
    static func install(into url: URL) throws {
        var root: [String: Any] = [:]
        if let data = try? Data(contentsOf: url), !data.isEmpty {
            guard let obj = try JSONSerialization.jsonObject(with: data) as? [String: Any] else {
                throw NSError(domain: "Qeepl", code: 1,
                              userInfo: [NSLocalizedDescriptionKey: "settings.json is not a JSON object"])
            }
            root = obj
            let backup = url.appendingPathExtension("before-qeepl")
            if !FileManager.default.fileExists(atPath: backup.path) {
                try data.write(to: backup)
            }
        } else {
            try FileManager.default.createDirectory(at: url.deletingLastPathComponent(),
                                                    withIntermediateDirectories: true)
        }
        var hooks = root["hooks"] as? [String: Any] ?? [:]
        var added = false
        for event in events {
            var groups = hooks[event] as? [[String: Any]] ?? []
            let present = groups.contains { group in
                (group["hooks"] as? [[String: Any]] ?? []).contains {
                    ($0["command"] as? String)?.contains("qeeplctl agent-hook") == true
                }
            }
            guard !present else { continue }
            groups.append(["matcher": "",
                           "hooks": [["type": "command", "command": command, "async": true, "timeout": 5]]])
            hooks[event] = groups
            added = true
        }
        var prompt = hooks["UserPromptSubmit"] as? [[String: Any]] ?? []
        let hasLink = prompt.contains { group in
            (group["hooks"] as? [[String: Any]] ?? []).contains {
                ($0["command"] as? String)?.contains("qeeplctl link-context") == true
            }
        }
        if !hasLink {
            prompt.append(["matcher": "", "hooks": [["type": "command", "command": linkCommand, "timeout": linkTimeout]]])
            hooks["UserPromptSubmit"] = prompt
            added = true
        } else if let longer = withLinkTimeout(prompt) {
            hooks["UserPromptSubmit"] = longer
            added = true
        }
        for event in noteEvents {
            var groups = hooks[event] as? [[String: Any]] ?? []
            let present = groups.contains { group in
                (group["hooks"] as? [[String: Any]] ?? []).contains {
                    ($0["command"] as? String)?.contains("qeeplctl note-hook") == true
                }
            }
            guard !present else { continue }
            groups.append(["matcher": "", "hooks": [["type": "command", "command": noteCommand, "timeout": 3]]])
            hooks[event] = groups
            added = true
        }
        if wakesInBackground {
            var stop = hooks["Stop"] as? [[String: Any]] ?? []
            let present = stop.contains { group in
                (group["hooks"] as? [[String: Any]] ?? []).contains {
                    ($0["command"] as? String)?.contains("qeeplctl note-wake") == true
                }
            }
            if !present {
                stop.append(["matcher": "", "hooks": [wakeHook]])
                hooks["Stop"] = stop
                added = true
            }
        }
        // Claude's status line goes to Qeepl in its terminals (0.4.200) and
        // stays the person's own everywhere else.
        if let status = statusLine(wrapping: root["statusLine"] as? [String: Any]) {
            root["statusLine"] = status
            added = true
        }
        guard added else { return }
        root["hooks"] = hooks
        let out = try JSONSerialization.data(withJSONObject: root,
                                             options: [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes])
        try out.write(to: url, options: .atomic)
        Log.info("activity", "claude hooks installed into \(url.path)")
    }
}
