import AppKit

extension Notification.Name {
    /// A setting changed: from the Settings window, an agent (IPC `settings`) or a note.
    static let qeeplSettingsChanged = Notification.Name("qeeplSettingsChanged")
}

/// Everything in Qeepl > Settings… (one page with a
/// search field), in one place for the window, the IPC `settings` command
/// and the agents' MCP tool: what a person can change there, an agent can too.
/// Each value lives where it always did (UserDefaults keys of 0.4.x); this
/// only reads, writes and applies them.
enum QeeplSettings {
    /// Empty is the clear canvas, Blur the light frost (the first notch of the
    /// old slider), Solid the flat grey (three, no slider).
    enum Background: String, CaseIterable {
        case empty, blur, solid
        var title: String { rawValue.capitalized }
        var level: Int {
            switch self {
            case .empty: return 0
            case .blur: return 1
            case .solid: return CanvasBackgroundAppearance.solid
            }
        }
        init(level: Int) {
            self = level == 0 ? .empty : level == CanvasBackgroundAppearance.solid ? .solid : .blur
        }
    }

    private static var app: AppDelegate? { NSApp?.delegate as? AppDelegate }
    private static var canvas: CanvasViewController? { app?.canvas }

    static var background: Background {
        get { Background(level: CanvasBackgroundAppearance.level()) }
        set {
            CanvasBackgroundAppearance.setLevel(Double(newValue.level))
            app?.applyBlur()
            changed()
        }
    }

    /// What lies under the windows with Solid: an id of `Wallpaper.all`.
    static var wallpaper: String {
        get { Wallpaper.current.id }
        set {
            guard let paper = Wallpaper.all.first(where: { $0.id == newValue }) else { return }
            Wallpaper.current = paper
            app?.applyBlur(animated: true)
            changed()
        }
    }

    /// Takes a picture of the person's own as the ground; false when it could not be kept.
    static func useOwnWallpaper(_ picture: (image: CGImage, tone: String)) -> Bool {
        guard Wallpaper.adopt(picture) else { return false }
        app?.applyBlur(animated: true)
        changed()
        return true
    }

    /// Blur (points) and Dim (0…0.7) of the person's own picture.
    static var wallpaperBlur: Double {
        get { Wallpaper.blur }
        set { Wallpaper.blur = newValue; canvas?.showWallpaper(animated: false); changed() }
    }

    static var wallpaperDim: Double {
        get { Wallpaper.dim }
        set { Wallpaper.dim = newValue; canvas?.showWallpaper(animated: false); changed() }
    }

    static var windowGap: Int {
        get { Int(CanvasGrid.chosenGap.rounded()) }
        set {
            let gap = CGFloat(min(16, max(0, newValue)))
            if let canvas { canvas.setGridGap(gap) } else { CanvasGrid.gap = gap }
            changed()
        }
    }

    /// The gap in Nodes mode (0.4.514), 40…88 pt (0.4.516); Window Gap edits it
    /// while Nodes is on.
    static var nodeGap: Int {
        get { Int(CanvasGrid.nodeGap.rounded()) }
        set {
            let gap = CanvasGrid.clampNodeGap(CGFloat(newValue))
            if let canvas { canvas.setNodeGap(gap) } else { CanvasGrid.nodeGap = gap }
            changed()
        }
    }

    /// Adjacent or Nodes (0.4.480): how windows dock.
    static var dockMode: DockMode {
        get { DockMode.current }
        set {
            if let canvas { canvas.setDockMode(newValue) } else { DockMode.current = newValue }
            changed()
        }
    }

    static var showTools: Bool {
        get { CanvasChrome.showsTools }
        set { CanvasChrome.showsTools = newValue; canvas?.applyCanvasChrome(); changed() }
    }

    static var showMinimap: Bool {
        get { CanvasChrome.showsMinimap }
        set { CanvasChrome.showsMinimap = newValue; canvas?.applyCanvasChrome(); changed() }
    }

    static var edgeGlow: Bool {
        get { EdgeGlow.enabled }
        set { EdgeGlow.enabled = newValue; canvas?.updateEdgeGlow(); changed() }
    }

    static var notifications: Bool {
        get { CanvasChrome.showsNotifications }
        set { CanvasChrome.showsNotifications = newValue; canvas?.applyCanvasChrome(); changed() }
    }

    /// Index into `SleepAfter.steps` (30 min … 6 h, never).
    static var sleepAfter: Int {
        get { SleepAfter.step() }
        set { SleepAfter.setStep(Double(newValue)); changed() }
    }

    static var sleepingOpacity: Double {
        get { Double(LockedWindowAppearance.opacity()) }
        set {
            if let canvas { canvas.setLockedWindowOpacity(newValue) } else { LockedWindowAppearance.setOpacity(newValue) }
            changed()
        }
    }

    /// Every note dark, the default since 28.11; switched from a note's card.
    static var darkNotes: Bool {
        get { NotePane.darkNotes }
        set { NotePane.darkNotes = newValue; changed() }
    }

    static var lightTerminals: Bool {
        get { TerminalAppearance.light }
        set { TerminalAppearance.light = newValue; TerminalThemeColors.refresh(); changed() }
    }

    /// Claude terminals show prompts and answers without the commands (0.4.241).
    static var simpleClaude: Bool {
        get { TerminalPane.simpleEnabled }
        set { TerminalPane.simpleEnabled = newValue; changed() }
    }

    /// A picture over a terminal that is waking up, and which one (0.4.477).
    static var loadingScreen: Bool {
        get { LoadingScreen.enabled }
        set { LoadingScreen.enabled = newValue; changed() }
    }

    static var loadingAnimation: String {
        get { LoadingScreen.current.rawValue }
        set {
            guard let style = LoadingScreen(rawValue: newValue) else { return }
            LoadingScreen.current = style
            changed()
        }
    }

    static var allowRemote: Bool {
        get { RemoteBridge.shared.enabled }
        set { RemoteBridge.shared.enabled = newValue; changed() }
    }

    /// A working window's title in the theme's primary color with three dots (Settings > Theme).
    static var highlightWorking: Bool {
        get { WorkingHighlight.enabled }
        set { WorkingHighlight.enabled = newValue; MainActor.assumeIsolated { ActivityCenter.shared.refresh() }; changed() }
    }

    /// The color theme (`ColorTheme.all`): every accent of the app follows it.
    static var colorTheme: String {
        get { ColorTheme.current.id }
        set {
            let old = ColorTheme.current
            ColorTheme.current = ColorTheme.named(newValue)
            if ColorTheme.current != old {
                // Colors a program wrote are mapped as they come: the programs draw again in the new ones.
                MainActor.assumeIsolated {
                    for w in canvas?.canvasWindows ?? [] where !w.isMirror { (w.contentPane as? TerminalPane)?.redrawProgram() }
                    RemoteClient.shared.requestRedrawOfMirrors()
                }
            }
            changed()
        }
    }

    private static func changed() {
        NotificationCenter.default.post(name: .qeeplSettingsChanged, object: nil)
    }

    // MARK: For agents

    /// The settings as an agent sees them, with the choices it may set.
    static func values() -> [String: Any] {
        [
            "background": background.rawValue,
            "backgroundChoices": Background.allCases.map(\.rawValue),
            "wallpaper": wallpaper,
            "wallpaperChoices": Wallpaper.all.map(\.id),
            "wallpaperBlur": wallpaperBlur,
            "wallpaperDim": wallpaperDim,
            "windowGap": windowGap,
            "nodeGap": nodeGap,
            "dockMode": dockMode.rawValue,
            "showTools": showTools,
            "showMinimap": showMinimap,
            "edgeGlow": edgeGlow,
            "sleepAfter": SleepAfter.name(sleepAfter),
            "sleepAfterChoices": SleepAfter.steps.indices.map { SleepAfter.name($0) },
            "sleepingOpacity": (sleepingOpacity * 100).rounded() / 100,
            "darkNotes": darkNotes,
            "lightTerminals": lightTerminals,
            "simpleClaude": simpleClaude,
            "loadingScreen": loadingScreen,
            "loadingAnimation": loadingAnimation,
            "loadingAnimationChoices": LoadingScreen.allCases.map(\.rawValue),
            "allowRemote": allowRemote,
            "highlightWorking": highlightWorking,
            "colorTheme": colorTheme,
            "colorThemeChoices": ColorTheme.all.map(\.id),
            "access": Licensing.pro ? "pro" : "free",
        ]
    }

    /// Sets one value; nil when it took, else why not.
    static func set(_ key: String, to value: Any) -> String? {
        func bool() -> Bool? { (value as? Bool) ?? (value as? NSNumber)?.boolValue ?? (value as? String).flatMap { ["true", "on", "yes", "1"].contains($0.lowercased()) ? true : ["false", "off", "no", "0"].contains($0.lowercased()) ? false : nil } }
        func number() -> Double? { (value as? NSNumber)?.doubleValue ?? (value as? String).flatMap(Double.init) }
        switch key {
        case "background":
            guard let s = value as? String, let b = Background(rawValue: s.lowercased()) else {
                return "background is one of: " + Background.allCases.map(\.rawValue).joined(separator: ", ")
            }
            background = b
        case "wallpaper":
            guard let s = value as? String else { return "wallpaper is an id from wallpaperChoices or a path to a picture" }
            if let paper = Wallpaper.all.first(where: { $0.id == s.lowercased() }) {
                wallpaper = paper.id
            } else if s.hasPrefix("/") || s.hasPrefix("~/") {
                guard let picture = Wallpaper.read(URL(fileURLWithPath: (s as NSString).expandingTildeInPath)) else {
                    return "wallpaper: no picture Qeepl can read at \(s)"
                }
                guard useOwnWallpaper(picture) else { return "wallpaper: the picture could not be kept" }
            } else {
                return "wallpaper is one of: " + Wallpaper.all.map(\.id).joined(separator: ", ") + " (or a path to a picture)"
            }
            // It shows only on the Solid canvas.
            if background != .solid { background = .solid }
        case "wallpaperBlur":
            guard let n = number() else { return "wallpaperBlur is a number of points, 0…80 (your own picture only)" }
            wallpaperBlur = n
        case "wallpaperDim":
            guard let n = number() else { return "wallpaperDim is 0…0.7 (your own picture only)" }
            wallpaperDim = n > 1 ? n / 100 : n
        case "windowGap":
            guard let n = number() else { return "windowGap is a number of points, 0…16" }
            windowGap = Int(n.rounded())
        case "nodeGap":
            guard let n = number() else { return "nodeGap is a number of points, 40…88" }
            nodeGap = Int(n.rounded())
        case "dockMode":
            guard let m = (value as? String).flatMap({ $0.lowercased() == "default" ? .adjacent : DockMode(rawValue: $0.lowercased()) }) else {
                return "dockMode is default (adjacent) or nodes"
            }
            dockMode = m
        case let k where !Licensing.pro && ["lightTerminals", "simpleClaude", "allowRemote"].contains(k):
            return Licensing.proOnly(key == "lightTerminals" ? .lightTerminals : key == "simpleClaude" ? .simpleTerminals : .macs)
        case "colorTheme":
            guard let id = (value as? String)?.lowercased(), ColorTheme.all.contains(where: { $0.id == id }) else {
                return "colorTheme is one of: " + ColorTheme.all.map(\.id).joined(separator: ", ")
            }
            colorTheme = id
        case "loadingAnimation":
            guard let id = (value as? String)?.lowercased(), LoadingScreen(rawValue: id) != nil else {
                return "loadingAnimation is one of: " + LoadingScreen.allCases.map(\.rawValue).joined(separator: ", ")
            }
            loadingAnimation = id
        case "highlightWorking":
            guard let b = bool() else { return "highlightWorking is true or false" }
            highlightWorking = b
        case "showTools", "showMinimap", "edgeGlow", "darkNotes", "lightTerminals", "simpleClaude", "loadingScreen", "allowRemote":
            guard let b = bool() else { return "\(key) is true or false" }
            switch key {
            case "showTools": showTools = b
            case "showMinimap": showMinimap = b
            case "edgeGlow": edgeGlow = b
            case "darkNotes": darkNotes = b
            case "lightTerminals": lightTerminals = b
            case "simpleClaude": simpleClaude = b
            case "loadingScreen": loadingScreen = b
            default:
                // On only with the person's yes on screen (26.12): any program
                // can reach this command; `remote-allow` asks first.
                if b, !allowRemote { return "allowRemote: turning Remote on needs the person's yes on screen; run `qeeplctl remote-allow`, which asks them" }
                allowRemote = b
            }
        case "sleepAfter":
            let names = SleepAfter.steps.indices.map { SleepAfter.name($0) }
            if let s = value as? String, let i = names.firstIndex(where: { $0.caseInsensitiveCompare(s) == .orderedSame }) {
                sleepAfter = i
            } else if let n = number(), let i = SleepAfter.steps.firstIndex(of: Int(n)) {
                sleepAfter = i   // minutes, 0 = never
            } else {
                return "sleepAfter is one of: " + names.joined(separator: ", ") + " (or minutes: "
                    + SleepAfter.steps.map(String.init).joined(separator: ", ") + ")"
            }
        case "sleepingOpacity":
            guard let n = number() else { return "sleepingOpacity is 0.05…1" }
            sleepingOpacity = min(1, max(0.05, n > 1 ? n / 100 : n))
        default:
            return "unknown setting \(key); known: background, wallpaper, wallpaperBlur, wallpaperDim, windowGap, nodeGap, dockMode, colorTheme, highlightWorking, showTools, showMinimap, edgeGlow, sleepAfter, sleepingOpacity, darkNotes, lightTerminals, allowRemote"
        }
        return nil
    }
}
