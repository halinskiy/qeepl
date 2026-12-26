import AppKit

final class AppDelegate: NSObject, NSApplicationDelegate, NSWindowDelegate, NSMenuDelegate {
    var window: NSWindow!
    var canvas: CanvasViewController!
    private var heartbeatTimer: Timer?
    private let profilesMenu = NSMenu(title: L("Profiles"))
    private let sshMenu = NSMenu(title: L("New Terminal On"))
    @MainActor private lazy var quitHold = HoldToQuitController(
        onProgress: { [weak self] in self?.canvas?.quitProgress.progress = $0 },
        onQuit: { [weak self] in
            let active = self?.canvas?.canvasWindows.first(where: { $0.isActiveWindow })
            Lifecycle.quitReason = "hold ⌘Q for 2s, Qeepl frontmost"
                + (active.map { ", active window \($0.id.prefix(8)) \"\($0.title)\"" } ?? "")
            AppDelegate.quitConfirmed = true
            NSApp.terminate(nil)
        })

    /// Set by the paths that already are a deliberate quit (hold ⌘Q, the
    /// Sparkle install). Anything else that asks Qeepl to quit (a ⌘Q tap
    /// from the menu, an agent's `quit app`, another app's Apple Event)
    /// gets a confirmation first: a quit drops every running agent.
    static var quitConfirmed = false
    /// Set by the Sparkle install: the quit is a restart.
    static var quittingForUpdate = false

    func applicationShouldTerminate(_ sender: NSApplication) -> NSApplication.TerminateReply {
        let event = NSAppleEventManager.shared().currentAppleEvent
        let senderPID = event?.attributeDescriptor(forKeyword: keySenderPIDAttr)?.int32Value ?? 0
        var senderName = "?"
        if senderPID > 0 {
            senderName = NSRunningApplication(processIdentifier: senderPID)?.localizedName
                ?? Self.processName(senderPID)
        }
        Log.info("app", "quit requested, confirmed=\(Self.quitConfirmed); "
                 + Lifecycle.describeQuit(event: event, canvas: canvas))
        if Self.quitConfirmed { return .terminateNow }
        // Logout, restart and shutdown carry a quit reason: never block them.
        if event?.paramDescriptor(forKeyword: kAEQuitReason) != nil { return .terminateNow }
        let working = canvas?.canvasWindows.filter {
            switch $0.agentState { case .working, .asking: return true; default: return false }
        }.count ?? 0
        let alert = NSAlert()
        alert.messageText = L("Quit Qeepl?")
        var info = working == 1 ? L("1 agent is working.") + " " : working > 1 ? L("%d agents are working.", working) + " " : ""
        // 0.4.195: the shells stay with the keeper and come back.
        if PtyKeeper.shared.enabled { info += L("Terminals keep running and come back when Qeepl opens.") + " " }
        if senderPID > 0, senderPID != getpid() { info += L("Asked by %@ (pid %d).", senderName, Int(senderPID)) }
        alert.informativeText = info
        alert.addButton(withTitle: L("Cancel"))
        alert.addButton(withTitle: L("Quit"))
        NSApp.activate(ignoringOtherApps: true)
        let quit = alert.runModal() == .alertSecondButtonReturn
        Log.info("app", quit ? "quit confirmed by user" : "quit cancelled by user")
        if quit {
            Self.quitConfirmed = true
            Lifecycle.quitReason = "confirmed in the Quit dialog (asked by \(senderPID > 0 ? senderName : "⌘Q or menu"))"
        }
        return quit ? .terminateNow : .terminateCancel
    }

    private static func processName(_ pid: pid_t) -> String {
        var path = [CChar](repeating: 0, count: 4 * Int(MAXPATHLEN))
        guard proc_pidpath(pid, &path, UInt32(path.count)) > 0 else { return "?" }
        return URL(fileURLWithPath: String(cString: path)).lastPathComponent
    }

    @MainActor func handleQuitHold(_ event: NSEvent) -> Bool {
        guard canvas != nil else { return false }
        return quitHold.handle(event)
    }

    static var versionString: String {
        Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? "dev"
    }
    static var buildString: String {
        Bundle.main.object(forInfoDictionaryKey: "CFBundleVersion") as? String ?? "0"
    }

    func applicationWillFinishLaunching(_ notification: Notification) {
        Lifecycle.launchEvent = NSAppleEventManager.shared().currentAppleEvent
    }

    func applicationDidFinishLaunching(_ notification: Notification) {
        VisibleRectThrottle.install()
        NSWorkspace.shared.notificationCenter.addObserver(forName: NSWorkspace.willPowerOffNotification, object: nil, queue: .main) { _ in
            TerminalPane.powerOffAt = Date()
        }
        DisplayTrace.install()
        // A peer that hangs up before we answer (a hook with a timeout, a
        // killed qeeplctl) turns write() into SIGPIPE, whose default action
        // kills the whole app silently. Ignore it: write() returns EPIPE.
        signal(SIGPIPE, SIG_IGN)
        // Hover hands work while another app is in front (0.4.200).
        if !BackgroundCursor.enable() { Log.info("cursor", "hands only while Qeepl is active") }
        Telemetry.shared.start(app: "Qeepl",
                               version: Self.versionString, build: Self.buildString,
                               endpoint: TelemetryConfig.endpoint,
                               ingestKey: TelemetryConfig.ingestKey,
                               tester: TelemetryConfig.tester)
        // Free or Pro before any window reads a switch Pro opens.
        Licensing.shared.load()
        let os = ProcessInfo.processInfo.operatingSystemVersionString
        let host = Host.current().localizedName ?? "?"
        Log.info("app", "launch Qeepl \(Self.versionString) (\(Self.buildString)) on \(os), host \(host)")
        Telemetry.shared.track("host", ["name": host])
        Lifecycle.appWillLaunch()
        Lifecycle.start()

        // A fresh install gets the first-run look before the canvas loads.
        Onboarding.prepareAtLaunch()
        canvas = CanvasViewController()

        // Fill the visible screen (not fullscreen-space) on every launch; no
        // frame autosave, it kept resurrecting a stale small frame.
        let screen = NSScreen.main?.visibleFrame ?? NSRect(x: 0, y: 0, width: 1440, height: 900)
        window = CanvasAppWindow(
            contentRect: screen,
            styleMask: [.titled, .closable, .miniaturizable, .resizable, .fullSizeContentView],
            backing: .buffered, defer: false)
        window.title = "Qeepl"
        window.appearance = NSAppearance(named: .darkAqua)
        window.titlebarAppearsTransparent = true
        window.titleVisibility = .hidden
        applyTransparency()
        window.minSize = NSSize(width: 700, height: 480)
        window.collectionBehavior = [.fullScreenPrimary]
        window.contentViewController = canvas
        window.delegate = self
        window.isReleasedWhenClosed = false
        // Setting contentViewController resized the window to the view
        // controller's view (1440x900); reassert the full-screen frame last.
        window.setFrame(screen, display: false)
        // No system titlebar to grab: the invisible titlebar strip still
        // dragged the whole canvas (and macOS tiled it to half the screen)
        // when a canvas window's titlebar sat under it.
        window.isMovable = false
        hideWindowButtons()
        NotificationCenter.default.addObserver(
            forName: NSApplication.didChangeScreenParametersNotification, object: nil, queue: .main
        ) { _ in MainActor.assumeIsolated { (NSApp.delegate as? AppDelegate)?.fillScreen() } }
        let backgroundRelaunch = UserDefaults.standard.bool(forKey: "update.relaunchInBackground")
        UserDefaults.standard.removeObject(forKey: "update.relaunchInBackground")
        if backgroundRelaunch {
            window.orderBack(nil)
        } else {
            window.makeKeyAndOrderFront(nil)
            NSApp.activate(ignoringOtherApps: true)
        }

        buildMenu()
        canvas.bootstrap()

        RemoteBridge.shared.controller = canvas
        // the Telegram bot: Qeepl from Telegram, on the Mac that has the bot (0.4.177).
        TelegramBot.shared.controller = canvas
        TelegramBot.shared.start()
        RemoteClient.shared.controller = canvas
        RemoteRunHost.shared.controller = canvas
        // Notes shared with the other Mac (0.4.125): its notes come back
        // from the copy here at once, gray until it connects.
        NoteSync.shared.controller = canvas
        NoteJournal.shared.onEntry = { id, entry in NoteSync.shared.ownHistory(id, entry) }
        NoteJournal.shared.onTimesChanged = { [weak self] id in
            if let w = self?.canvas?.canvasWindows.first(where: { $0.id == id }) { NoteSync.shared.ownChanged(w) }
        }
        NoteArchive.shared.onChange = { NoteSync.shared.ownArchiveChanged() }
        NoteSync.shared.restoreMirrors()
        RemoteBridge.shared.startIfEnabled()
        RemoteClient.shared.startDiscovery()
        Licensing.shared.startApplying()
        ClaudeHooks.upgradeIfInstalled()
        AgyHooks.installIfPresent()
        // Claude knows Qeepl by itself: the qeepl skill and MCP.
        QeeplSkill.installEverywhere()
        QeeplMCP.registerEverywhere()

        if let content = window.contentView {
            UpdateBanner.shared.attach(to: content)
            UpdateBanner.shared.onLayoutChange = { [weak self] in self?.canvas.bannerChanged() }
            Toast.shared.attach(to: content)
            Toast.shared.chrome = { [weak self] in self?.canvas?.toastChrome() ?? [] }
        }
        UpdateController.shared.start()
        canvas.announceUpdateIfNeeded()
        ActivityCenter.shared.start(controller: canvas)

        heartbeatTimer = Timer.scheduledTimer(withTimeInterval: 300, repeats: true) { [weak self] _ in
            guard let self else { return }
            Telemetry.shared.heartbeat(["windows": self.canvas.canvasWindows.count,
                                        "zoom": Double(self.canvas.camera().zoom)])
            let working = self.canvas.canvasWindows.filter {
                switch $0.agentState { case .working, .asking: return true; default: return false }
            }.count
            MainActor.assumeIsolated {
                Lifecycle.logStats(windows: self.canvas.canvasWindows.count, working: working)
            }
        }
        // Late heartbeats are fine; let the system coalesce the wakeup.
        heartbeatTimer?.tolerance = 30
    }

    /// Back in Qeepl: the window in focus has been seen.
    func applicationDidBecomeActive(_ notification: Notification) {
        guard let canvas else { return }
        if window?.isVisible == true, window?.attachedSheet == nil {
            window.makeKey()
        }
        for w in canvas.canvasWindows where w.isActiveWindow {
            if w.needsAttention { w.needsAttention = false }
            // Qeepl coming up after a restart is not the person looking.
            if Date().timeIntervalSince(w.bornAt) > 60 { w.personSaw() }
        }
        ActivityCenter.shared.refresh()
    }

    @objc func newSSHTerminal(_ sender: NSMenuItem) {
        guard let command = sender.representedObject as? String else { return }
        canvas.addTerminal(command: command, title: sender.title)
    }

    @objc func editSSHConfig() {
        let url = FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent(".ssh/config")
        NSWorkspace.shared.open([url], withApplicationAt: URL(fileURLWithPath: "/System/Applications/TextEdit.app"),
                                configuration: NSWorkspace.OpenConfiguration())
    }

    @objc func checkForUpdates() {
        UpdateController.shared.checkFromMenu()
    }

    func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool { true }

    func applicationWillTerminate(_ notification: Notification) {
        Log.info("app", "terminate")
        if Self.quittingForUpdate {
            TelegramBot.shared.restartingForUpdate()
        } else {
            TelegramBot.shared.statusGone(B("Qeepl закрыт на «\(RemoteBridge.advertisedName)»", "Qeepl closed on “\(RemoteBridge.advertisedName)”"), wait: true)
        }
        Lifecycle.didTerminate()
        RemoteTalk.stopAll()
        canvas.shutdown()
    }

    /// No close/minimize/zoom dots on the canvas (0.4.12): I use the
    /// shortcuts, the dots only sat on top of the canvas. AppKit brings them
    /// back after full screen, so this runs again then.
    private func hideWindowButtons() {
        for kind: NSWindow.ButtonType in [.closeButton, .miniaturizeButton, .zoomButton] {
            window.standardWindowButton(kind)?.isHidden = true
        }
    }

    func windowDidExitFullScreen(_ notification: Notification) {
        hideWindowButtons()
        fillScreen()
    }

    /// The canvas always covers its screen's visible area (0.4.17): window
    /// tiling, Move & Resize or a display change snap straight back.
    func fillScreen() {
        guard let window, !window.styleMask.contains(.fullScreen),
              let visible = (window.screen ?? NSScreen.main)?.visibleFrame,
              window.frame != visible else { return }
        window.setFrame(visible, display: true)
    }

    func windowDidResize(_ notification: Notification) { fillScreen() }
    func windowDidMove(_ notification: Notification) { fillScreen() }
    func windowDidChangeScreen(_ notification: Notification) { fillScreen() }
    func windowDidEnterFullScreen(_ notification: Notification) { hideWindowButtons() }

    /// Closing the canvas window quits the app, so it goes through the
    /// same confirmation; the shutdown runs in applicationWillTerminate.
    func windowShouldClose(_ sender: NSWindow) -> Bool {
        NSApp.terminate(nil)
        return false
    }

    // MARK: - Menu

    func buildMenu() {
        let main = NSMenu()

        // App
        let appItem = NSMenuItem()
        main.addItem(appItem)
        let appMenu = NSMenu()
        appItem.submenu = appMenu
        appMenu.addItem(withTitle: L("About Qeepl"), action: #selector(showAbout), keyEquivalent: "")
        appMenu.addItem(withTitle: L("Check for Updates…"), action: #selector(checkForUpdates), keyEquivalent: "")
        appMenu.addItem(.separator())
        // Everything set once in a while (menus
        // "Minimum"): canvas look, sleep, presets, Macs, Telegram, file access.
        appMenu.addItem(withTitle: L("Settings…"), action: #selector(showSettings), keyEquivalent: ",")
        appMenu.addItem(.separator())
        appMenu.addItem(withTitle: L("Hide Qeepl"), action: #selector(NSApplication.hide(_:)), keyEquivalent: "h")
        appMenu.addItem(.separator())
        appMenu.addItem(withTitle: L("Quit Qeepl"), action: #selector(NSApplication.terminate(_:)), keyEquivalent: "q")

        // File
        let fileItem = NSMenuItem()
        main.addItem(fileItem)
        let fileMenu = NSMenu(title: L("File"))
        fileItem.submenu = fileMenu
        fileMenu.addItem(withTitle: L("New Terminal"), action: #selector(CanvasViewController.newTerminalAction(_:)), keyEquivalent: "t")
        // Cmd+N is a new terminal too (my habit from other apps); notes moved to Option+Cmd+N.
        let terminalN = NSMenuItem(title: L("New Terminal"), action: #selector(CanvasViewController.newTerminalAction(_:)), keyEquivalent: "n")
        terminalN.isHidden = true
        terminalN.allowsKeyEquivalentWhenHidden = true
        fileMenu.addItem(terminalN)
        let note = NSMenuItem(title: L("New Note"), action: #selector(CanvasViewController.newNoteAction(_:)), keyEquivalent: "n")
        note.keyEquivalentModifierMask = [.command, .option]
        fileMenu.addItem(note)
        // The other Mac and ssh hosts in one place (the Remote menu is gone).
        let onItem = NSMenuItem(title: L("New Terminal On"), action: nil, keyEquivalent: "")
        sshMenu.delegate = self
        onItem.submenu = sshMenu
        fileMenu.addItem(onItem)
        fileMenu.addItem(.separator())
        // Profiles are canvases, like documents (the Profiles menu is gone).
        let profilesItem = NSMenuItem(title: L("Profile"), action: nil, keyEquivalent: "")
        profilesMenu.autoenablesItems = false
        profilesMenu.delegate = self
        profilesItem.submenu = profilesMenu
        fileMenu.addItem(profilesItem)
        fileMenu.addItem(.separator())
        fileMenu.addItem(withTitle: L("Close Window"), action: #selector(CanvasViewController.closeActiveWindowAction(_:)), keyEquivalent: "w")
        let closeAll = NSMenuItem(title: L("Close All Windows…"),
                                  action: #selector(CanvasViewController.closeAllWindowsAction(_:)),
                                  keyEquivalent: "w")
        closeAll.keyEquivalentModifierMask = [.command, .option]
        fileMenu.addItem(closeAll)
        // ⌘⇧T, as in a browser (0.4.203); the canvas monitor handles the key.
        fileMenu.addItem(withTitle: L("Reopen Closed Window"), action: #selector(CanvasViewController.reopenClosedWindowAction(_:)),
                         keyEquivalent: "T")

        // Edit
        let editItem = NSMenuItem()
        main.addItem(editItem)
        let editMenu = NSMenu(title: L("Edit"))
        editItem.submenu = editMenu
        editMenu.addItem(withTitle: L("Undo"), action: Selector(("undo:")), keyEquivalent: "z")
        editMenu.addItem(withTitle: L("Redo"), action: Selector(("redo:")), keyEquivalent: "Z")
        editMenu.addItem(.separator())
        editMenu.addItem(withTitle: L("Cut"), action: #selector(NSText.cut(_:)), keyEquivalent: "x")
        editMenu.addItem(withTitle: L("Copy"), action: #selector(NSText.copy(_:)), keyEquivalent: "c")
        editMenu.addItem(withTitle: L("Paste"), action: #selector(NSText.paste(_:)), keyEquivalent: "v")
        editMenu.addItem(withTitle: L("Select All"), action: #selector(NSText.selectAll(_:)), keyEquivalent: "a")
        editMenu.addItem(.separator())
        editMenu.addItem(withTitle: L("Copy Window Image"), action: #selector(CanvasViewController.copyWindowImageAction(_:)), keyEquivalent: "C")
        editMenu.addItem(withTitle: L("Find Window…"), action: #selector(CanvasViewController.findWindowAction(_:)), keyEquivalent: "f")

        // View
        let viewItem = NSMenuItem()
        main.addItem(viewItem)
        let viewMenu = NSMenu(title: L("View"))
        viewItem.submenu = viewMenu
        viewMenu.addItem(withTitle: L("Zoom In"), action: #selector(CanvasViewController.zoomInAction(_:)), keyEquivalent: "=")
        viewMenu.addItem(withTitle: L("Zoom Out"), action: #selector(CanvasViewController.zoomOutAction(_:)), keyEquivalent: "-")
        viewMenu.addItem(withTitle: L("Actual Size"), action: #selector(CanvasViewController.zoomActualAction(_:)), keyEquivalent: "0")
        viewMenu.addItem(withTitle: L("Overview"), action: #selector(CanvasViewController.overviewAction(_:)), keyEquivalent: "9")
        viewMenu.addItem(.separator())
        let next = NSMenuItem(title: L("Next Window"), action: #selector(CanvasViewController.nextWindowAction(_:)), keyEquivalent: "`")
        viewMenu.addItem(next)
        let prev = NSMenuItem(title: L("Previous Window"), action: #selector(CanvasViewController.previousWindowAction(_:)), keyEquivalent: "~")
        viewMenu.addItem(prev)
        // Edge Glow, tools, minimap, note look and the old View Settings
        // sliders live in Settings since 0.4.229.
        // Full screen keeps its shortcuts without a menu row of its own (0.4.51);
        // AppKit's automatic "Enter Full Screen" is off in main.swift.
        for mods: NSEvent.ModifierFlags in [[.control, .command], [.function]] {
            let fs = NSMenuItem(title: L("Toggle Full Screen"), action: #selector(NSWindow.toggleFullScreen(_:)), keyEquivalent: "f")
            fs.keyEquivalentModifierMask = mods
            fs.isHidden = true
            fs.allowsKeyEquivalentWhenHidden = true
            viewMenu.addItem(fs)
        }

        // No native-window menu: this fixed canvas has its own window controls.
        NSApp.windowsMenu = nil

        // Help
        let helpItem = NSMenuItem()
        main.addItem(helpItem)
        let helpMenu = NSMenu(title: L("Help"))
        helpItem.submenu = helpMenu
        helpMenu.addItem(withTitle: L("Controls"), action: #selector(showControls), keyEquivalent: "/")
        helpMenu.addItem(withTitle: L("What's New"), action: #selector(showWhatsNew), keyEquivalent: "")

        // Field editors can detach from the controller's
        // responder chain. Menu clicks must have the same explicit owner as keys.
        for menu in [fileMenu, editMenu, viewMenu] {
            for item in menu.items {
                if let action = item.action, canvas.responds(to: action) { item.target = canvas }
            }
        }
        NSApp.mainMenu = main
    }

    // MARK: - Profiles menu

    func menuNeedsUpdate(_ menu: NSMenu) {
        if menu === sshMenu {
            menu.removeAllItems()
            // The other Mac first (it was in the Remote menu).
            if let host = RemoteClient.shared.connectedHost {
                let item = NSMenuItem(title: host, action: #selector(newRemoteTerminalAction), keyEquivalent: "")
                item.target = self
                item.image = Lucide.image("laptop-minimal", size: 16)
                menu.addItem(item)
                menu.addItem(.separator())
            }
            let hosts = SSHHost.load()
            for h in hosts {
                let title = h.directory.map { "\(h.alias)  (\($0))" } ?? h.alias
                let item = NSMenuItem(title: title, action: #selector(newSSHTerminal(_:)), keyEquivalent: "")
                item.target = self
                item.toolTip = h.target
                item.representedObject = h.command
                menu.addItem(item)
            }
            if hosts.isEmpty {
                let none = NSMenuItem(title: L("No hosts in ~/.ssh/config"), action: nil, keyEquivalent: "")
                none.isEnabled = false
                menu.addItem(none)
            }
            menu.addItem(.separator())
            let edit = NSMenuItem(title: L("Edit ~/.ssh/config…"), action: #selector(editSSHConfig), keyEquivalent: "")
            edit.target = self
            menu.addItem(edit)
            return
        }
        guard menu === profilesMenu else { return }
        menu.removeAllItems()
        for p in canvas.session.profiles {
            let item = NSMenuItem(title: p.name,
                                  action: #selector(switchProfileAction(_:)),
                                  keyEquivalent: "")
            item.target = self
            item.representedObject = p.id
            item.state = p.id == canvas.session.activeProfileID ? .on : .off
            menu.addItem(item)
        }
        menu.addItem(.separator())
        let newItem = NSMenuItem(title: L("New Profile…"),
                                 action: #selector(newProfileAction), keyEquivalent: "")
        newItem.target = self
        menu.addItem(newItem)
        let renameItem = NSMenuItem(title: L("Rename Profile…"),
                                    action: #selector(renameProfileAction), keyEquivalent: "")
        renameItem.target = self
        menu.addItem(renameItem)
        let deleteItem = NSMenuItem(title: L("Delete Profile…"),
                                    action: #selector(deleteProfileAction), keyEquivalent: "")
        deleteItem.target = self
        deleteItem.isEnabled = canvas.session.profiles.count > 1
        menu.addItem(deleteItem)
    }

    @objc private func switchProfileAction(_ sender: NSMenuItem) {
        guard let id = sender.representedObject as? String else { return }
        canvas.switchProfile(to: id)
    }

    @objc private func newRemoteTerminalAction() {
        RemoteClient.shared.requestNewTerminal()
    }

    @objc private func newProfileAction() { canvas.showSettings(.newProfile) }

    @objc private func renameProfileAction() { canvas.showSettings(.renameProfile) }

    @objc private func deleteProfileAction() { canvas.showSettings(.deleteProfile) }

    /// Reads one listing from each protected folder off the main thread (the
    /// calls block while the system prompt is on screen), then reports which
    /// are readable.
    static func touchProtectedFolders(completion: (([String]) -> Void)? = nil) {
        DispatchQueue.global(qos: .userInitiated).async {
            let fm = FileManager.default
            let home = fm.homeDirectoryForCurrentUser
            var granted: [String] = []
            for name in ["Desktop", "Documents", "Downloads"] {
                let url = home.appendingPathComponent(name)
                if (try? fm.contentsOfDirectory(atPath: url.path)) != nil {
                    granted.append(name)
                }
            }
            Log.info("tcc", "folder access: \(granted.joined(separator: ","))")
            if let completion {
                DispatchQueue.main.async { completion(granted) }
            }
        }
    }

    // MARK: - Appearance

    private var blurView: CanvasFrostView?

    func applyBlur(animated: Bool = false) {
        let level = CanvasBackgroundAppearance.level()
        // Solid (0.4.200): an opaque window on the picked ground without dots
        // (0.4.210, 0.4.453). Clicks pass through the background only with Empty
        // (29.11): with Blur or Solid nothing behind is clear enough to aim at,
        // a click stays on the canvas as with Option.
        let solid = level == CanvasBackgroundAppearance.solid
        window.isOpaque = solid
        window.backgroundColor = solid ? Wallpaper.current.tone : .clear
        canvas.grid.isTransparent = !solid
        canvas.grid.isSolid = solid
        canvas.showWallpaper(animated: animated)
        clickThrough.isEnabled = ClickThrough.passesClicks(background: level)
        guard level > 0, !solid else {
            blurView?.removeFromSuperview()
            blurView = nil
            return
        }
        let view = blurView ?? {
            let view = CanvasFrostView(frame: canvas.view.bounds)
            canvas.view.addSubview(view, positioned: .below, relativeTo: canvas.grid)
            blurView = view
            return view
        }()
        view.setLevel(level)
    }

    private lazy var clickThrough = ClickThrough(window: window, canvas: canvas)

    func applyTransparency() {
        // The shadow of a clear window outlines every pane oddly; the panes keep their own.
        window.hasShadow = false
        applyBlur()
        window.invalidateShadow()
    }

    @objc private func showAbout() {
        NSApp.orderFrontStandardAboutPanel(options: [
            .applicationName: "Qeepl",
            .credits: NSAttributedString(
                string: L("An endless canvas for terminals and notes."),
                attributes: [.foregroundColor: NSApp.effectiveAppearance.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua
                                ? Palette.ink.withAlphaComponent(0.55) : Palette.shade.withAlphaComponent(0.5),
                             .font: NSFont.systemFont(ofSize: 11)]),
        ])
    }

    /// The Settings panel at the right edge; ⌘, again closes it.
    @objc func showSettings() { canvas?.toggleSettings() }

    /// The update history panel (0.4.120).
    @objc private func showWhatsNew() { canvas?.showWhatsNew() }

    /// Help > Controls: the keys and gestures, a page of Settings.
    @objc private func showControls() { canvas?.showSettings(.controls) }
}
