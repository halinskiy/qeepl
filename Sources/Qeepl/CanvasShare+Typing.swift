import AppKit

/// A guest types into a terminal of the shared canvas (0.4.478). A terminal is
/// the whole Mac, so this is the narrowest permission of all: one guest, one
/// window, given by the owner by hand, never saved, with no command an agent
/// could call. It ends with the guest, the link, the window, the lock screen
/// or half an hour without a key. The page sends words and names of keys;
/// which bytes they become is decided here.
extension CanvasShare {
    struct Typing: Equatable {
        let guest: String, window: String
        /// The last key, or when it was allowed.
        var at: Date
    }

    enum Part: Equatable {
        case words(String), paste(String), key(String)
    }

    static let typingIdle: TimeInterval = 30 * 60
    /// Enter right behind words reads as a paste to Claude, which makes a new
    /// line of it: it goes this much later.
    static let enterGap: TimeInterval = 0.2
    static let pasteLimit = 16_000

    /// Who may type now, while everything that allowed it still stands.
    var typist: Guest? {
        typing.flatMap { t in guests.first { $0.id == t.guest } }
    }

    func typist(of w: CanvasWindowView) -> Guest? { typing?.window == w.id ? typist : nil }

    static func takesTyping(_ w: CanvasWindowView) -> Bool {
        guard w.liveTerminal != nil, !w.isLocked, !w.isOfflineMirror, !w.isClosing else { return false }
        guard let local = w.contentPane as? TerminalPane else { return true }
        return !local.isFrozen && local.openPresetPicker == nil
    }

    func letType(_ guest: String, in w: CanvasWindowView) {
        guard Self.allows(.type), guests.contains(where: { $0.id == guest }), shownWindows().contains(where: { $0 === w }), Self.takesTyping(w) else { return }
        stopTyping()
        typing = Typing(guest: guest, window: w.id, at: Date())
        Log.info("share", "a guest may type in \(w.id.prefix(8))")
        typingChanged()
    }

    /// `why`: it ended by itself, and the owner is told.
    func stopTyping(_ why: String? = nil) {
        guard typing != nil else { return }
        typing = nil
        typingQueue = []
        typingTimer?.invalidate()
        typingTimer = nil
        Log.info("share", "guest typing is off\(why.map { ": \($0)" } ?? "")")
        typingChanged()
        if let why { Toast.shared.show(why, kind: .info, duration: 4) }
    }

    /// Ends what no longer stands. Asked before every key too.
    @discardableResult
    func checkTyping(now: Date = Date()) -> CanvasWindowView? {
        guard let t = typing else { return nil }
        guard Self.allows(.type) else { stopTyping(L("Guest typing is off")); return nil }
        guard guests.contains(where: { $0.id == t.guest }) else { stopTyping(L("The guest left, typing is off")); return nil }
        guard let w = shownWindows().first(where: { $0.id == t.window }), Self.takesTyping(w) else {
            stopTyping(L("Guest typing is off"))
            return nil
        }
        guard now.timeIntervalSince(t.at) < Self.typingIdle else {
            stopTyping(L("Guest typing is off after 30 minutes without a key"))
            return nil
        }
        return w
    }

    func typed(_ m: [String: Any], by guest: Guest, now: Date = Date()) {
        guard let t = typing, t.guest == guest.id, m["win"] as? String == t.window, checkTyping(now: now) != nil else { return }
        let parts = Self.parts(m["parts"])
        guard !parts.isEmpty, typingQueue.count < 400 else { return }
        typing?.at = now
        typingQueue += parts
        sendTyped()
    }

    static func parts(_ v: Any?) -> [Part] {
        (v as? [[String: Any]] ?? []).prefix(64).compactMap { p in
            if let s = p["s"] as? String {
                let s = clean(s, lines: false)
                return s.isEmpty ? nil : .words(s)
            }
            if let s = p["p"] as? String {
                let s = clean(String(s.prefix(pasteLimit)), lines: true)
                return s.isEmpty ? nil : .paste(s)
            }
            if let k = p["k"] as? String, modal.contains(k) || bytes(key: k) != nil { return .key(k) }
            return nil
        }
    }

    /// No control characters in words: an Esc among them would be a command to
    /// the terminal, or close the paste early.
    static func clean(_ s: String, lines: Bool) -> String {
        let whole = s.replacingOccurrences(of: "\r\n", with: "\n").replacingOccurrences(of: "\r", with: "\n")
        return String(String.UnicodeScalarView(whole.unicodeScalars.filter {
            $0.properties.generalCategory != .control || (lines && ($0 == "\n" || $0 == "\t"))
        }))
    }

    /// Keys whose bytes depend on the program: the terminal view knows them.
    static let modal: Set<String> = ["up", "down", "left", "right", "home", "end"]

    /// The other keys a guest has; nil: not one of them. Ctrl+V is not: for Claude
    /// it reads the picture on the owner's own clipboard.
    static func bytes(key: String) -> [UInt8]? {
        let csi = "\u{1B}["
        let keys = ["enter": "\r", "shift+enter": "\u{1B}\r", "alt+enter": "\u{1B}\r", "tab": "\t", "shift+tab": csi + "Z", "escape": "\u{1B}",
                    "backspace": "\u{7F}", "alt+backspace": "\u{1B}\u{7F}", "delete": csi + "3~",
                    "alt+left": "\u{1B}b", "alt+right": "\u{1B}f", "pageup": csi + "5~", "pagedown": csi + "6~"]
        if let s = keys[key] { return Array(s.utf8) }
        guard key.hasPrefix("ctrl+"), key.utf8.count == 6, let c = key.utf8.last, (97...122).contains(c), c != 118 else { return nil }
        return [c - 96]
    }

    private func sendTyped() {
        guard typingTimer == nil else { return }
        while let part = typingQueue.first {
            guard let w = checkTyping(), let view = w.liveTerminal else { return }
            let wait = Self.enterGap - Date().timeIntervalSince(wordsAt)
            if case .key("enter") = part, wait > 0 {
                let t = Timer(timeInterval: wait, repeats: false) { [weak self] _ in
                    MainActor.assumeIsolated {
                        self?.typingTimer = nil
                        self?.sendTyped()
                    }
                }
                RunLoop.main.add(t, forMode: .common)
                typingTimer = t
                return
            }
            typingQueue.removeFirst()
            // Through the terminal view, the way the owner's own keys go: the
            // window knows it is in use, and the order holds.
            switch part {
            case .words(let s):
                wordsAt = Date()
                view.send(txt: s)
            case .paste(let s):
                wordsAt = Date()
                view.send(txt: view.terminalStateSnapshot().bracketedPasteMode ? "\u{1B}[200~\(s)\u{1B}[201~" : s.replacingOccurrences(of: "\n", with: "\r"))
            case .key("up"): view.sendKeyUp()
            case .key("down"): view.sendKeyDown()
            case .key("left"): view.sendKeyLeft()
            case .key("right"): view.sendKeyRight()
            case .key("home"): view.sendKeyHome()
            case .key("end"): view.sendKeyEnd()
            case .key(let k): if let bytes = Self.bytes(key: k) { view.send(bytes) }
            }
        }
    }

    /// The mark in the header, and the guests' pages.
    private func typingChanged() {
        controller?.refreshGuestTyping()
        onChange?()
    }
}

extension CanvasViewController {
    func refreshGuestTyping() {
        let share = CanvasShare.shared
        for w in canvasWindows { w.typingGuest = share.typist(of: w).map { (share.name(of: $0), GuestPointersView.color($0.id)) } }
    }

    /// The rows of a shared terminal's card: every guest who is here by name,
    /// or the one who types.
    func typingCardItems(for w: CanvasWindowView) -> [CardItem] {
        let share = CanvasShare.shared
        guard CanvasShare.takesTyping(w) else { return [] }
        if let g = share.typist(of: w) { return [stopTypingItem(g)] }
        guard CanvasShare.allows(.type) else {
            return [CardItem(title: L("Let a Guest Type"), symbol: "keyboard", enabled: false, tip: L("Guest typing is off")) {}]
        }
        guard !share.guests.isEmpty else {
            return [CardItem(title: L("Let a Guest Type (nobody is here)"), symbol: "keyboard", enabled: false) {}]
        }
        return share.guests.prefix(6).map { g in
            CardItem(title: L("Let %@ Type…", share.label(of: g)), symbol: "keyboard") { [weak self, weak w] in
                if let w { self?.askToLetType(g, in: w) }
            }
        }
    }

    func stopTypingItem(_ g: CanvasShare.Guest) -> CardItem {
        CardItem(title: L("Stop %@ Typing", CanvasShare.shared.label(of: g)), symbol: "xmark") { CanvasShare.shared.stopTyping() }
    }

    private func askToLetType(_ g: CanvasShare.Guest, in w: CanvasWindowView) {
        guard let window = view.window else { return }
        let alert = NSAlert(), name = CanvasShare.shared.label(of: g)
        alert.messageText = L("Let %@ type in “%@”?", name, w.title)
        alert.informativeText = L("A terminal is your whole Mac: they can run any command, read your files and answer the agent for you. Only this guest, only this window. It ends when they leave, when your screen locks, or with a click on their name in the window's header.")
        alert.addButton(withTitle: L("Let Type"))
        alert.addButton(withTitle: L("Cancel"))
        alert.beginSheetModal(for: window) { [weak w] r in
            if r == .alertFirstButtonReturn, let w { CanvasShare.shared.letType(g.id, in: w) }
        }
    }
}
