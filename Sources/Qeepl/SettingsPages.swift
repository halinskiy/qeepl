import AppKit

/// The pages of the Settings panel. The root has every setting that is a
/// switch, a choice or a slider; what needs a page of its own (the presets,
/// the bot, sharing, folder access, profiles, the keys) opens from a row.
extension SettingsPanel {
    func pageView(for page: SettingsPage) -> SettingsPageView {
        SettingsPageView(blocks(for: page), width: max(260, bounds.width - Self.peekRoom))
    }

    func blocks(for page: SettingsPage) -> [SettingsBlock] {
        switch page {
        case .root: return rootBlocks()
        case .wallpaper: return wallpaperBlocks()
        case .theme: return themeBlocks()
        case .loading: return loadingBlocks()
        case .presets: return presetsBlocks()
        case .preset(let i): return presetBlocks(i)
        case .bot: return botBlocks()
        case .sharing: return sharingBlocks()
        case .canvasSharing: return canvasSharingBlocks()
        case .folders: return folderBlocks()
        case .profiles: return profilesBlocks()
        case .newProfile: return newProfileBlocks()
        case .renameProfile: return renameProfileBlocks()
        case .deleteProfile: return deleteProfileBlocks()
        case .controls: return controlsBlocks()
        case .pro: return proBlocks()
        case .admin: return adminBlocks()
        }
    }

    // MARK: Root

    private func rootBlocks() -> [SettingsBlock] {
        let profile = canvas?.session.activeProfileName ?? ""
        // On Free what Pro opens stays in its place, quiet and locked; a
        // click opens the Pro page (05.12).
        let pro = Licensing.shared.isPro
        let toPro: () -> Void = { [weak self] in self?.push(.pro) }
        func gate(_ title: String, _ row: () -> SettingsRow) -> SettingsRow { pro ? row() : .locked(title, action: toPro) }
        var blocks: [SettingsBlock] = [
            .section(nil, [.page(L("Plan"), value: Self.planValue) { [weak self] in self?.push(.pro) }]),
            .section(L("Canvas"), [
                // In Nodes the slider edits the Nodes gap (0.4.514): the
                // Default one, 0…16, is never used there.
                DockMode.isNodes
                    ? .slider(L("Window Gap"), range: Double(CanvasGrid.nodeGapRange.lowerBound)...Double(CanvasGrid.nodeGapRange.upperBound),
                              step: 8, format: { L("%d pt", Int($0.rounded())) },
                              get: { Double(QeeplSettings.nodeGap) }, set: { QeeplSettings.nodeGap = Int($0.rounded()) })
                    : .slider(L("Window Gap"), range: 0...16, step: 1, format: { L("%d pt", Int($0.rounded())) },
                              get: { Double(QeeplSettings.windowGap) }, set: { QeeplSettings.windowGap = Int($0.rounded()) }),
                .segmented(L("Docking"), choices: DockMode.allCases.map { L($0.title) },
                           get: { DockMode.allCases.firstIndex(of: QeeplSettings.dockMode) ?? 0 },
                           set: { [weak self] in
                               QeeplSettings.dockMode = DockMode.allCases[$0]
                               // The slider above takes the mode's gap, once the click is over.
                               DispatchQueue.main.async { self?.rebuildGround(pages: [.root]) }
                           }),
                .toggle(L("Show Tools"), get: { QeeplSettings.showTools }, set: { QeeplSettings.showTools = $0 }),
                .toggle(L("Show Minimap"), get: { QeeplSettings.showMinimap }, set: { QeeplSettings.showMinimap = $0 }),
                .toggle(L("Edge Glow"), get: { QeeplSettings.edgeGlow }, set: { QeeplSettings.edgeGlow = $0 }),
                .toggle(L("Notifications"), get: { QeeplSettings.notifications }, set: { QeeplSettings.notifications = $0 }),
                gate(L("Profile")) { .page(L("Profile"), value: profile) { [weak self] in self?.push(.profiles) } },
            ]),
            // Everything about the look in one place (26.12, Kostya: "Wallpaper
            // and Animation into Theme, and Theme renamed Appearance"). Each
            // row that comes and goes stays under its switch.
            .section(L("Appearance"), [
                .page(L("Color Theme"), value: ColorTheme.current.name, theme: ColorTheme.current) { [weak self] in self?.push(.theme) },
                .segmented(L("Background"), choices: QeeplSettings.Background.allCases.map { L($0.title) },
                           get: { QeeplSettings.Background.allCases.firstIndex(of: QeeplSettings.background) ?? 0 },
                           set: { [weak self] in
                               QeeplSettings.background = QeeplSettings.Background.allCases[$0]
                               // Wallpaper comes and goes with Solid, once the click is over.
                               DispatchQueue.main.async { self?.rebuildGround(pages: [.root]) }
                           }),
            ] + (QeeplSettings.background == .solid ? [
                .page(L("Wallpaper"), value: Wallpaper.current.name, wallpaper: .current) { [weak self] in self?.push(.wallpaper) },
            ] : []) + [
                .toggle(L("Loading Screen"), get: { QeeplSettings.loadingScreen }, set: { [weak self] in
                    QeeplSettings.loadingScreen = $0
                    // Animation comes and goes with it, once the click is over.
                    DispatchQueue.main.async { self?.rebuildGround(pages: [.root]) }
                }),
            ] + (QeeplSettings.loadingScreen ? [
                .page(L("Animation"), value: LoadingScreen.current.name, loading: .current) { [weak self] in self?.push(.loading) },
            ] : []) + [
                .toggle(L("Highlight Working"), get: { QeeplSettings.highlightWorking }, set: { QeeplSettings.highlightWorking = $0 }),
            ]),
            .section(L("Windows"), [
                .slider(L("Sleep Idle Windows After"), range: 0...Double(SleepAfter.steps.count - 1), step: 1,
                        format: { SleepAfter.name(Int($0.rounded())) },
                        get: { Double(QeeplSettings.sleepAfter) }, set: { QeeplSettings.sleepAfter = Int($0.rounded()) }),
                .slider(L("Sleeping Window Opacity"), range: 0.05...1, step: 0.01, format: { "\(Int(($0 * 100).rounded()))%" },
                        get: { QeeplSettings.sleepingOpacity }, set: { QeeplSettings.sleepingOpacity = $0 }),
            ]),
            .section(L("Terminals"), [
                gate(L("New Terminal Presets")) {
                    .page(L("New Terminal Presets"), value: "\(TerminalPresets.shared.presets.count)") { [weak self] in self?.push(.presets) }
                },
                gate(L("Light Terminals")) {
                    .toggle(L("Light Terminals"), get: { QeeplSettings.lightTerminals }, set: { QeeplSettings.lightTerminals = $0 })
                },
                gate(L("Simple Terminals")) {
                    .toggle(L("Simple Terminals"), get: { QeeplSettings.simpleClaude }, set: { QeeplSettings.simpleClaude = $0 })
                },
                Self.hasFullDiskAccess
                    ? .page(L("Folder Access"), check: true) { [weak self] in self?.push(.folders) }
                    : .page(L("Folder Access"), value: L("Not yet")) { [weak self] in self?.push(.folders) },
            ]),
            .section(L("Macs"), pro
                ? macRows() + [.toggle(L("Allow Other Macs to Connect"), get: { QeeplSettings.allowRemote }, set: { QeeplSettings.allowRemote = $0 })]
                    + allowedMacRows()
                : [.locked(L("Connect to Another Mac"), action: toPro), .locked(L("Allow Other Macs to Connect"), action: toPro)]),
            .section(L("Integrations"), pro
                ? (TelegramBot.available ? [botRow()] : []) + [sharingRow(), canvasSharingRow()]
                : (TelegramBot.available ? [.locked(Self.botTitle, action: toPro)] : [])
                    + [.locked(L("Note Sharing"), action: toPro), .locked(L("Canvas Sharing"), action: toPro)]),
            .section(L("Help"), [
                .page(L("Controls")) { [weak self] in self?.push(.controls) },
            ]),
        ]
        if Licensing.shared.isAdmin {
            blocks.append(.section(L("Admin"), [
                .page(L("Act As"), value: L(Licensing.shared.actAs.title)) { [weak self] in self?.push(.admin) },
            ]))
        }
        return blocks
    }

    private func themeBlocks() -> [SettingsBlock] {
        [.section(nil, ColorTheme.all.map { theme in
            .theme(theme, chosen: theme == ColorTheme.current) { [weak self] in
                QeeplSettings.colorTheme = theme.id
                self?.rebuild { $0 == .theme || $0 == .root }
            }
        })]
    }

    static var planValue: String {
        switch Licensing.shared.access {
        case .free: return L("Free")
        case .trial(let days): return days == 1 ? L("Pro Trial, last day") : L("Pro Trial, %d days", days)
        case .beta: return L("Pro, free in beta")
        // The Pro page of a license holder is only Remove License: the year
        // of updates shows here.
        case .pro(let until, _): return L("Pro, updates until %@", Licensing.dayText(until))
        case .admin: return L("Admin")
        }
    }

    // MARK: Qeepl Pro

    func proBlocks() -> [SettingsBlock] {
        let licensing = Licensing.shared
        var out: [SettingsBlock] = []
        // With a license there is nothing to buy: whose it is, what it opens, and the way to give it back.
        let removeLicense = SettingsBlock.section(nil, [.danger(L("Remove License"), detail: L("This Mac goes back to Free")) { [weak self] in
            Licensing.shared.removeLicense()
            self?.proStatus = nil
            self?.rebuild { $0 == .pro || $0 == .root }
        }])
        // An admin looking at Free or the trial sees what such a person sees.
        var licensed = false
        switch licensing.access {
        case .pro, .admin: licensed = licensing.license != nil
        default: break
        }
        if licensed, let license = licensing.license {
            // Whose it is and how long new versions come with it: the page said only how to give it back.
            let day = DateFormatter.localizedString(from: license.until, dateStyle: .medium, timeStyle: .none)
            let who = license.kind == .admin ? L("Admin License") : L("Pro License")
            out.append(.section(nil, [.value(who, value: license.email), .value(L("Updates Until"), value: day)]))
            // What the license opens, and right under it the way to give it back (no heading of its own).
            out.append(.section(L("Pro opens"), ProFeature.shown.map { SettingsRow.value(L($0.title), value: "") }))
            out.append(removeLicense)
            if let proStatus { out.append(.text(proStatus, .quiet)) }
            return out
        }
        // The plan as a row, as everywhere in Settings (26.12: no status lines).
        out.append(.section(nil, [.value(L("Plan"), value: Self.planValue)]))
        out.append(.section(L("Pro opens"), ProFeature.shown.map { SettingsRow.value(L($0.title), value: "") }))
        let buying: Bool
        switch licensing.access {
        case .free, .trial: buying = true
        default: buying = false
        }
        if buying {
            let buy = PressButton(L("Buy Pro")) { [weak self] in
                guard let self else { return }
                Licensing.shared.onStatus = { [weak self] status in
                    self?.proStatus = status
                    self?.rebuild { $0 == .pro || $0 == .root }
                }
                Licensing.shared.buy()
                self.proStatus = L("Finish the payment in the browser: Pro turns on by itself.")
                self.rebuild { $0 == .pro }
            }
            out.append(.buttons([buy]))
        }
        if licensing.license == nil {
            let field = SettingsField(text: "", placeholder: L("License key"), monospaced: true)
            let activate = PressButton(L("Activate")) { [weak self, weak field] in self?.activateLicense(field?.stringValue ?? "") }
            activate.isEnabled = !proBusy
            field.onEnter = { [weak self] text in self?.activateLicense(text) }
            out.append(.fieldWithButton(field, activate))
        }
        if let proStatus { out.append(.text(proStatus, .quiet)) }
        if licensing.license != nil { out.append(removeLicense) }
        return out
    }

    private func activateLicense(_ key: String) {
        guard !key.trimmingCharacters(in: .whitespaces).isEmpty, !proBusy else { return }
        proBusy = true
        proStatus = L("Checking the key…")
        rebuild { $0 == .pro }
        Task { @MainActor [weak self] in
            do {
                try await Licensing.shared.activate(key: key)
                self?.proStatus = L("Qeepl Pro is on.")
            } catch {
                self?.proStatus = L("Couldn't activate: %@", error.localizedDescription)
            }
            self?.proBusy = false
            self?.rebuild { $0 == .pro || $0 == .root }
        }
    }

    // MARK: Admin

    /// Only on a Mac with an admin license: see Qeepl as a Free, Trial or Pro
    /// person does, and run the trial out.
    private func adminBlocks() -> [SettingsBlock] {
        let cases = Licensing.ActAs.allCases
        return [
            .text(L("Only this Mac changes; nobody else sees it."), .quiet),
            .section(nil, [
                .segmented(L("Act As"), choices: cases.map { L($0.title) },
                           get: { cases.firstIndex(of: Licensing.shared.actAs) ?? 0 },
                           set: { [weak self] i in
                               Licensing.shared.actAs = cases[i]
                               self?.rebuild { $0 == .root || $0 == .pro }
                           }),
            ]),
            .buttons([
                PressButton(L("Start Trial Over")) { [weak self] in
                    UserDefaults.standard.set(Date(), forKey: Licensing.trialKey)
                    Licensing.shared.refresh()
                    self?.rebuild { $0 == .root || $0 == .pro }
                },
                PressButton(L("End Trial")) { [weak self] in
                    UserDefaults.standard.set(Date().addingTimeInterval(-Double(Licensing.trialDays + 1) * 86_400), forKey: Licensing.trialKey)
                    Licensing.shared.refresh()
                    self?.rebuild { $0 == .root || $0 == .pro }
                },
            ]),
        ]
    }

    /// The other Macs on the network or over Tailscale, each with its button.
    private func macRows() -> [SettingsRow] {
        let client = RemoteClient.shared
        let connected = client.connectedHost
        var names = client.discovered.map(\.name)
        for n in client.awayHosts where !names.contains(n) { names.append(n) }
        if let connected, !names.contains(connected) { names.insert(connected, at: 0) }
        if names.isEmpty { return [.note(L("No other Mac with Qeepl found"))] }
        return names.map { name in
            let isOn = name == connected
            let away = !client.discovered.contains { $0.name == name }
            return .button(name, detail: isOn ? L("Connected") : away ? L("Over Tailscale") : L("On this network"),
                           dot: isOn ? Palette.success.dark : nil, title: isOn ? L("Disconnect") : L("Connect")) {
                if isOn {
                    client.disconnectAndForget()
                } else if let endpoint = client.endpoint(for: name) {
                    client.connect(to: endpoint, name: name)
                }
            }
        }
    }

    /// The Macs allowed to control this canvas, under the switch (26.12):
    /// Remove takes the approval back and closes that Mac's connection. A
    /// Mac allowed before the link was encrypted pairs again.
    private func allowedMacRows() -> [SettingsRow] {
        RemoteBridge.shared.approvedMacs.map { mac in
            .button(mac.name, detail: mac.needsPairing ? L("Needs pairing again")
                        : mac.connected ? L("Allowed, connected now") : L("Allowed to connect"),
                    dot: mac.connected ? Palette.success.dark : nil, title: L("Remove")) { [weak self] in
                RemoteBridge.shared.revoke(mac.id)
                self?.rebuild { $0 == .root }
            }
        }
    }

    /// Telegram Bot: Connected with a green dot and Disconnect, or Off
    /// and Connect; Disconnect stops it and keeps its token and owner. The
    /// row opens the bot's page; not set up yet, that page sets it up. On
    /// the bot's own page the row opens nothing (no second copy of the page).
    private func botRow(opening: Bool = true) -> SettingsRow {
        let open: () -> Void = { [weak self] in self?.push(.bot) }
        guard Self.botIsSetUp else { return .page(Self.botTitle, detail: L("Not set up"), action: open) }
        let on = TelegramBot.Settings.enabled
        let row = SettingsRow.button(Self.botTitle, detail: Self.botDetail, dot: on && Self.botRunning ? Palette.success.dark : nil,
                                     title: on ? L("Disconnect") : L("Connect")) { [weak self] in
            TelegramBot.shared.setEnabled(!TelegramBot.Settings.enabled)
            self?.rebuild { $0 == .root || $0 == .bot }
        }
        return opening ? row.opensPage(open) : row
    }

    /// Note Sharing looks and works as the bot's row: Connected with a green
    /// dot and Disconnect, or Off and Connect; Disconnect keeps the key and
    /// the links. Share Note that waits for sharing goes on after Connect.
    private func sharingRow(opening: Bool = true) -> SettingsRow {
        let open: () -> Void = { [weak self] in self?.push(.sharing) }
        let share = NoteShare.shared
        guard share.isSetUp else { return .page(L("Note Sharing"), detail: L("Not set up"), action: open) }
        let on = share.isEnabled
        let row = SettingsRow.button(L("Note Sharing"), detail: on ? L("Connected") : L("Off"), dot: on ? Palette.success.dark : nil,
                                     title: on ? L("Disconnect") : L("Connect")) { [weak self] in
            share.setEnabled(!share.isEnabled)
            self?.rebuild { $0 == .root || $0 == .sharing }
            if share.isEnabled, let done = self?.sharingDone {
                self?.sharingDone = nil
                done(true)
            }
        }
        return opening ? row.opensPage(open) : row
    }

    // MARK: Terminal presets

    private func presetsBlocks() -> [SettingsBlock] {
        var out: [SettingsBlock] = [.text(L("A new terminal offers these. Drag a row to reorder."), .quiet)]
        if !presets.rows.isEmpty {
            let list = PresetListView(presets.rows)
            list.onOpen = { [weak self] i in
                guard let self, self.presets.ids.indices.contains(i) else { return }
                self.push(.preset(self.presets.ids[i]))
            }
            list.onMove = { [weak self] from, to in
                guard let self else { return }
                self.presets.move(IndexSet(integer: from), to: to > from ? to + 1 : to)
                self.rebuild { $0 == .presets }
            }
            out.append(.presetList(list))
        }
        out.append(.buttons([PressButton(L("Add Preset")) { [weak self] in
            guard let self else { return }
            self.push(.preset(self.presets.ids[self.presets.addRow()]))
        }]))
        return out
    }

    /// The page of the preset with this id (`PresetsEditor.ids`): each edit
    /// finds its row again, so a list changed meanwhile never gets it.
    private func presetBlocks(_ id: Int) -> [SettingsBlock] {
        guard let i = presets.index(ofID: id) else { return [.text(L("This preset is gone."), .quiet)] }
        let p = presets.rows[i]
        let editor = presets
        func edit(_ column: String, saving: Bool) -> (String) -> Void {
            { text in
                guard let row = editor.index(ofID: id) else { return }
                if saving { editor.set(text, column: column, row: row) } else { editor.update(text, column: column, row: row) }
            }
        }
        let name = SettingsField(text: p.name, placeholder: L("Claude"))
        name.onChange = { [weak self] text in
            guard let self else { return }
            edit("name", saving: false)(text)
            if let card = self.cards.last(where: { $0.page == .preset(id) }) { card.title = self.title(of: .preset(id)) }
        }
        name.onEnd = edit("name", saving: true)
        let command = CommandField(text: p.command, placeholder: L("claude"))
        command.onChange = edit("command", saving: false)
        command.onEnd = edit("command", saving: true)
        return [
            .field(L("Name"), name, lines: 1),
            .field(L("Command"), command, lines: 3),
            .text(L("A new terminal types this command into its shell."), .quiet),
            .section(nil, [.danger(L("Remove Preset")) { [weak self] in
                guard let self else { return }
                self.endEditing()
                if let row = self.presets.index(ofID: id) { self.presets.remove(row: row) }
                self.back()
            }]),
        ]
    }

    // MARK: Telegram Bot

    private func botBlocks() -> [SettingsBlock] {
        let bot = TelegramBot.shared
        let intro = SettingsBlock.text(L("Answer agents from your phone."), .quiet)
        let connected = TelegramBot.Settings.owner != nil && TelegramBot.Keychain.get() != nil
        bot.onPaired = { [weak self] in
            self?.forgetBotSetup()
            self?.rebuild { $0 == .bot || $0 == .root }
        }
        if connected {
            // No status line over the row (26.12, Kostya: "Connected. Press
            // Agents in the chat." over a row that says Connected is slop).
            return [
                intro,
                .section(nil, [botRow(opening: false)]),
                .section(nil, [.danger(L("Turn Off"), detail: L("Forgets the token")) { [weak self] in
                    TelegramBot.shared.turnOff()
                    self?.forgetBotSetup()
                    self?.rebuild { $0 == .bot || $0 == .root }
                }]),
            ]
        }
        // Three rows, one per step, each with its own button or state
        // (26.12, the look Kostya picked from five).
        let openFather: () -> Void = { [weak self] in
            NSWorkspace.shared.open(Self.telegramURL(domain: "BotFather"))
            self?.botOpened = true
            self?.rebuild { $0 == .bot }
        }
        let father: SettingsRow = botOpened
            ? .status(L("Open @BotFather"), check: true)
            : .button(L("Open @BotFather"), title: L("Open"), action: openFather)
        if botOpened { father.onClick = openFather }
        let pasteToken: () -> Void = { [weak self] in
            guard let self else { return }
            if let token = Self.pastedToken(matching: "[0-9]{5,}:[A-Za-z0-9_-]{30,}") {
                self.botToken = token
                self.botError = nil
            } else {
                self.botError = L("No bot token in the clipboard.")
            }
            self.rebuild { $0 == .bot }
        }
        let tokenRow: SettingsRow = botToken.map { .status(L("Copy the token"), value: Self.masked($0)) }
            ?? .button(L("Copy the token"), title: L("Paste"), action: pasteToken)
        // Once checked the token is the bot's: no pasting another over it.
        if botToken != nil, botLink == nil, !botChecking { tokenRow.onClick = pasteToken }
        let start: SettingsRow
        if botChecking {
            start = .status(L("Start the bot"), detail: L("Checking the token"), spinning: true)
        } else if let link = botLink {
            let name = botName.map { "@\($0)" }
            let openBot: () -> Void = { [weak self] in
                NSWorkspace.shared.open(link)
                self?.botWaiting = true
                self?.rebuild { $0 == .bot }
            }
            if botWaiting {
                start = .status(L("Start the bot"), detail: name, value: L("Waiting"), spinning: true)
                start.onClick = openBot
            } else {
                start = .button(L("Start the bot"), detail: name, title: L("Open"), action: openBot)
            }
        } else {
            start = .button(L("Start the bot"), title: L("Connect")) { [weak self] in
                self?.connectBot(self?.botToken ?? "")
            }
            (start.control as? NSButton)?.isEnabled = botToken != nil
        }
        var out: [SettingsBlock] = [intro, .section(nil, [father, tokenRow, start])]
        if let botError { out.append(.text(botError, .error)) }
        if bot.pairingCode != nil {
            out.append(.section(nil, [.danger(L("Turn Off")) { [weak self] in
                TelegramBot.shared.turnOff()
                self?.forgetBotSetup()
                self?.rebuild { $0 == .bot }
            }]))
        }
        if !TelegramBot.mayRun {
            out.append(.text(L("A test copy does not run the bot."), .quiet))
        }
        return out
    }

    /// Back to the first step: nothing opened, no token kept.
    func forgetBotSetup() {
        botLink = nil
        botOpened = false
        botToken = nil
        botChecking = false
        botName = nil
        botWaiting = false
        botError = nil
    }

    /// The Telegram app when it is here (`tg:` opens the chat at once),
    /// else the same chat on t.me in the browser.
    static func telegramURL(domain: String) -> URL {
        let app = URL(string: "tg://resolve?domain=\(domain)")!
        return NSWorkspace.shared.urlForApplication(toOpen: app) != nil ? app : URL(string: "https://t.me/\(domain)")!
    }

    /// A token copied from the page or the chat: found in whatever was
    /// copied (BotFather's whole message too). Read only when Paste is
    /// pressed, never in the background, and never written to the log.
    static func pastedToken(matching pattern: String) -> String? {
        guard let text = NSPasteboard.general.string(forType: .string),
              let range = text.range(of: pattern, options: .regularExpression) else { return nil }
        return String(text[range])
    }

    /// A token on screen: only its last four characters.
    static func masked(_ token: String) -> String { "••••" + token.suffix(4) }

    private func connectBot(_ raw: String) {
        let token = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard token.contains(":"), token.count > 20, !botChecking else { return }
        botChecking = true
        botError = nil
        rebuild { $0 == .bot }
        Task { @MainActor [weak self] in
            do {
                let me = try await TelegramAPI(token: token).call("getMe", [:]) as? [String: Any]
                guard let username = me?["username"] as? String else { throw TelegramAPI.Failure.api("no bot name") }
                self?.botLink = TelegramBot.shared.beginPairing(token: token, username: username)
                self?.botName = username
                Log.info("telegram", "token checked, waiting for Start")
            } catch {
                self?.botError = L("Telegram did not accept the token: %@", "\(error.localizedDescription)")
            }
            self?.botChecking = false
            self?.rebuild { $0 == .bot }
        }
    }

    // MARK: Note Sharing

    private func sharingBlocks() -> [SettingsBlock] {
        guard NoteShare.shared.isSetUp else { return cloudflareBlocks(L("Share notes as web pages."), on: .sharing) }
        return [
            .text(L("Share Note in a note's menu gives it a public link."), .quiet),
            .section(nil, [sharingRow(opening: false)]),
        ]
    }

    // MARK: Canvas Sharing

    /// Windows live by link (26.12): Share Window waits for this switch, and
    /// what guests may do beyond looking is switched here. One Cloudflare key
    /// with Note Sharing: set up on either page, it is set up on both.
    private func canvasSharingBlocks() -> [SettingsBlock] {
        guard NoteShare.shared.isSetUp else { return cloudflareBlocks(L("Share windows live by link."), on: .canvasSharing) }
        func allow(_ title: String, _ a: CanvasShare.Allow) -> SettingsRow {
            .toggle(title, get: { CanvasShare.allows(a) }, set: { CanvasShare.shared.set(a, $0) })
        }
        return [
            .text(L("Share Window in a window's menu gives a live link."), .quiet),
            .section(nil, [canvasSharingRow(opening: false)]),
            .section(L("Guests"), [
                allow(L("Type in Terminals"), .type),
                allow(L("Edit Notes"), .edit),
                allow(L("Scroll Back"), .scroll),
                allow(L("See My Pointer"), .pointer),
            ]),
        ]
    }

    /// As Note Sharing's row: Connected with a green dot and Disconnect, or
    /// Off and Connect. Disconnect ends the link that is on.
    private func canvasSharingRow(opening: Bool = true) -> SettingsRow {
        let open: () -> Void = { [weak self] in self?.push(.canvasSharing) }
        guard NoteShare.shared.isSetUp else { return .page(L("Canvas Sharing"), detail: L("Not set up"), action: open) }
        let on = CanvasShare.enabled
        let row = SettingsRow.button(L("Canvas Sharing"), detail: on ? L("Connected") : L("Off"), dot: on ? Palette.success.dark : nil,
                                     title: on ? L("Disconnect") : L("Connect")) { [weak self] in
            CanvasShare.shared.setEnabled(!CanvasShare.enabled)
            self?.rebuild { $0 == .root || $0 == .canvasSharing }
            if CanvasShare.enabled, let done = self?.sharingDone {
                self?.sharingDone = nil
                done(true)
            }
        }
        return opening ? row.opensPage(open) : row
    }

    // MARK: Cloudflare

    /// Open Cloudflare, paste the token, connect: the bot's three rows
    /// (26.12), for Note Sharing and Canvas Sharing alike.
    private func cloudflareBlocks(_ intro: String, on page: SettingsPage) -> [SettingsBlock] {
        let redraw: () -> Void = { [weak self] in self?.rebuild { $0 == .sharing || $0 == .canvasSharing } }
        let openPage: () -> Void = { [weak self] in
            NSWorkspace.shared.open(CloudflareShare.tokenPage)
            self?.sharingOpened = true
            redraw()
        }
        let opened: SettingsRow = sharingOpened
            ? .status(L("Open Cloudflare"), check: true)
            : .button(L("Open Cloudflare"), title: L("Open"), action: openPage)
        if sharingOpened { opened.onClick = openPage }
        let pasteToken: () -> Void = { [weak self] in
            guard let self, !self.sharingBusy else { return }
            if let token = Self.pastedToken(matching: "[A-Za-z0-9_-]{32,}") {
                self.sharingToken = token
                self.sharingError = nil
            } else {
                self.sharingError = L("No Cloudflare token in the clipboard.")
            }
            redraw()
        }
        let tokenRow: SettingsRow = sharingToken.map { .status(L("Copy the token"), value: Self.masked($0)) }
            ?? .button(L("Copy the token"), title: L("Paste"), action: pasteToken)
        if sharingToken != nil { tokenRow.onClick = pasteToken }
        let setUp: SettingsRow
        if sharingBusy {
            setUp = .status(L("Set up sharing"), detail: sharingStatus, spinning: true)
        } else {
            setUp = .button(L("Set up sharing"), title: L("Connect")) { [weak self] in
                self?.connectSharing(self?.sharingToken ?? "", from: page)
            }
            (setUp.control as? NSButton)?.isEnabled = sharingToken != nil
        }
        var out: [SettingsBlock] = [.text(intro, .quiet), .section(nil, [opened, tokenRow, setUp])]
        if let sharingError { out.append(.text(sharingError, .error)) }
        return out
    }

    /// Set up from Canvas Sharing, the canvas is on too: that is what the
    /// person came for.
    private func connectSharing(_ raw: String, from page: SettingsPage) {
        let token = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !token.isEmpty, !sharingBusy else { return }
        sharingBusy = true
        sharingError = nil
        sharingStatus = nil
        rebuild { $0 == .sharing || $0 == .canvasSharing }
        Task { @MainActor [weak self] in
            do {
                try await CloudflareShare.connect(token: token) { step in
                    self?.sharingStatus = step
                    self?.rebuild { $0 == .sharing || $0 == .canvasSharing }
                }
                self?.sharingBusy = false
                self?.sharingStatus = nil
                self?.sharingToken = nil
                self?.sharingOpened = false
                if page == .canvasSharing { CanvasShare.shared.setEnabled(true) }
                self?.rebuild { $0 == .sharing || $0 == .canvasSharing || $0 == .root }
                let done = self?.sharingDone
                self?.sharingDone = nil
                done?(true)
            } catch {
                self?.sharingBusy = false
                self?.sharingStatus = nil
                self?.sharingError = error.localizedDescription
                self?.rebuild { $0 == .sharing || $0 == .canvasSharing }
            }
        }
    }

    // MARK: Folder Access

    private func folderBlocks() -> [SettingsBlock] {
        let openSettings = PressButton(L("Open Full Disk Access Settings")) {
            if let url = URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_AllFiles") {
                NSWorkspace.shared.open(url)
            }
        }
        if Self.hasFullDiskAccess {
            return [.section(nil, [.status(L("Full Disk Access"), check: true)]), .buttons([openSettings])]
        }
        var out: [SettingsBlock] = []
        if let readable = readableFolders {
            out.append(.section(nil, [.value(L("Readable Now"), value: readable.isEmpty ? L("None yet") : readable.joined(separator: ", "))]))
        }
        out.append(.text(L("Turn on Full Disk Access to stop folder prompts."), .quiet))
        out.append(.buttons([PressButton(L("Request Access")) { [weak self] in self?.requestFolders() }, openSettings]))
        return out
    }

    /// Every per-folder prompt of macOS at once (Desktop, Documents,
    /// Downloads), then what is readable.
    func requestFolders() {
        AppDelegate.touchProtectedFolders { [weak self] granted in
            MainActor.assumeIsolated {
                self?.readableFolders = granted
                self?.rebuild { $0 == .folders }
            }
        }
    }

    // MARK: Profiles

    private func profilesBlocks() -> [SettingsBlock] {
        guard let session = canvas?.session else { return [] }
        let rows: [SettingsRow] = session.profiles.map { p in
            guard p.id != session.activeProfileID else { return .value(p.name, value: L("Current")) }
            return .button(p.name, title: L("Switch")) { [weak self] in
                guard let self, self.canvas?.switchProfile(to: p.id) == true else { return }
                self.rebuild { $0 == .profiles || $0 == .root }
            }
        }
        let name = session.activeProfileName
        let delete: SettingsRow = session.profiles.count > 1
            ? .danger(L("Delete “%@”…", name)) { [weak self] in self?.push(.deleteProfile) }
            : .note(L("Delete Profile"), detail: L("The only profile cannot be deleted."))
        return [
            .text(L("A profile is a whole canvas with its windows."), .quiet),
            .section(nil, rows),
            .section(nil, [
                .page(L("New Profile")) { [weak self] in self?.push(.newProfile) },
                .page(L("Rename “%@”", name)) { [weak self] in self?.push(.renameProfile) },
                delete,
            ]),
        ]
    }

    private func newProfileBlocks() -> [SettingsBlock] {
        let count = canvas?.session.profiles.count ?? 0
        let field = SettingsField(text: "Profile \(count + 1)", placeholder: L("Name"))
        let create = { [weak self, weak field] in
            guard let self, let name = field?.stringValue.trimmingCharacters(in: .whitespaces), !name.isEmpty else { return }
            self.canvas?.createProfile(named: name)
            self.back()
        }
        field.onEnter = { _ in create() }
        return [
            .text(L("Starts as a copy of the current canvas."), .quiet),
            .field(L("Name"), field, lines: 1),
            .buttons([PressButton(L("Create")) { create() }]),
        ]
    }

    private func renameProfileBlocks() -> [SettingsBlock] {
        let field = SettingsField(text: canvas?.session.activeProfileName ?? "", placeholder: L("Name"))
        let rename = { [weak self, weak field] in
            guard let self, let name = field?.stringValue.trimmingCharacters(in: .whitespaces), !name.isEmpty else { return }
            self.canvas?.session.renameActiveProfile(to: name)
            self.back()
        }
        field.onEnter = { _ in rename() }
        return [
            .field(L("Name"), field, lines: 1),
            .buttons([PressButton(L("Rename")) { rename() }]),
        ]
    }

    private func deleteProfileBlocks() -> [SettingsBlock] {
        let name = canvas?.session.activeProfileName ?? ""
        guard (canvas?.session.profiles.count ?? 0) > 1 else { return [.text(L("The only profile cannot be deleted."), .quiet)] }
        return [
            .text(L("Delete profile “%@”?", name), .plain),
            .text(L("Its windows close, the canvas moves to another profile."), .quiet),
            .section(nil, [.danger(L("Delete “%@”", name)) { [weak self] in
                guard let self, self.canvas?.deleteActiveProfile() == true else { return }
                self.back()
            }]),
        ]
    }

    // MARK: Controls

    private func controlsBlocks() -> [SettingsBlock] {
        [
            .section(nil, [
                .keys(L("Pan"), detail: L("Two-finger scroll, or Option and drag"), []),
                .keys(L("Zoom"), detail: L("Pinch, or the keys (⌘0 is 100%)"), ["⌘=", "⌘−"]),
                .keys(L("Fly to a window"), detail: L("Double-tap it with two fingers"), []),
                .keys(L("Overview of everything"), ["⌘9"]),
                .keys(L("Next and previous window"), ["⌘`", "⌘⇧`"]),
            ]),
            .section(nil, [
                .keys(L("New terminal"), ["⌘T"]),
                .keys(L("New note"), ["⌥⌘N"]),
                .keys(L("Close window"), ["⌘W"]),
                .keys(L("Move a window"), detail: L("Drag its title bar"), []),
                .keys(L("Resize"), detail: L("Drag its edges"), []),
                .keys(L("Undo a move or a close"), ["⌘Z"]),
                .keys(L("Settings"), ["⌘,"]),
            ]),
            .text(L("Agents use qeeplctl and the qeepl MCP tools."), .quiet),
        ]
    }
}

extension CanvasViewController {
    /// Settings at the right edge, on `page` (its path from the root).
    func showSettings(_ page: SettingsPage = .root, sharingDone: ((Bool) -> Void)? = nil, animated: Bool = true) {
        CardMenu.current?.close()
        let panel = settingsPanel
        panel.canvas = self
        panel.open(page.path, in: view, animated: animated)
        if let sharingDone { panel.sharingDone = sharingDone }
    }

    /// ⌘, opens it and closes it again.
    func toggleSettings() {
        if settingsPanel.isOpen { settingsPanel.close() } else { showSettings() }
    }
}
