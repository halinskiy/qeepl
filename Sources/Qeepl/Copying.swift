import AppKit

/// Where Qeepl's own copies go (pictures, the simple view's words, Claude's
/// box): the person's pasteboard; tests put one of their own here.
enum CopyTarget {
    nonisolated(unsafe) static var pasteboard: NSPasteboard = .general

    /// The one way words get onto the clipboard by the person's hand: they are
    /// read back, and a toast says whether they are there. Copies used to write
    /// the pasteboard each on its own and said nothing, so a copy that missed
    /// showed only at the paste.
    @MainActor @discardableResult
    static func put(_ words: String, said: String? = nil, duration: TimeInterval = 1.6, quiet: Bool = false) -> Bool {
        guard !words.isEmpty else { return false }
        pasteboard.clearContents()
        let ok = pasteboard.setString(words, forType: .string) && pasteboard.string(forType: .string) == words
        told = pasteboard.changeCount
        if !ok { Log.error("copy", "\(words.utf16.count) characters did not reach the clipboard") }
        if !quiet || !ok { tell(ok, said: said, duration: duration) }
        return ok
    }

    @MainActor
    static func tell(_ ok: Bool, said: String? = nil, duration: TimeInterval = 1.6) {
        Toast.shared.show(ok ? said ?? L("Copied") : L("Couldn't copy"), kind: ok ? .success : .error, duration: ok ? duration : 3)
    }

    /// Cut: the words go onto the clipboard, then out of their text. They stay
    /// where they are when the clipboard did not take them, and the toast says
    /// what came of it: a text that kept them (an agent's line in a note) was
    /// only copied.
    @MainActor @discardableResult
    static func cut(_ words: String, takeOut: () -> Bool) -> Bool {
        guard put(words, quiet: true) else { return false }
        let gone = takeOut()
        tell(true, said: gone ? L("Cut") : nil)
        return gone
    }

    @MainActor @discardableResult
    static func cut(from text: NSTextView) -> Bool {
        guard text.isEditable, let words = selected(in: text) else { return false }
        let before = text.string
        return cut(words) {
            text.delete(nil)
            return text.string != before
        }
    }

    /// A copy or a cut AppKit makes itself (a field of the settings, a title
    /// in edit): the toast follows once the clipboard has changed.
    @MainActor @discardableResult
    static func watching<T>(cut: Bool = false, _ copy: () -> T) -> T {
        let before = pasteboard.changeCount
        let out = copy()
        let now = pasteboard.changeCount
        if now != before, now != told {
            told = now
            tell(true, said: cut ? L("Cut") : nil)
        }
        return out
    }

    /// The change of the clipboard a toast already spoke of.
    @MainActor private static var told = -1

    /// The words selected in a text, as plain text; nil without a selection.
    @MainActor
    static func selected(in text: NSTextView) -> String? {
        let ns = text.string as NSString
        let picked = text.selectedRanges.map(\.rangeValue).filter { $0.length > 0 && NSMaxRange($0) <= ns.length }
        guard !picked.isEmpty else { return nil }
        let out = picked.map { ns.substring(with: $0) }.joined(separator: "\n").replacingOccurrences(of: "\u{FFFC}", with: "")
        return out.isEmpty ? nil : out
    }

    /// Copy Link puts what the person sees: an address for a mail link, a
    /// number for a phone one, not "mailto:" in front of it.
    static func linkText(_ url: URL) -> String {
        // A file's link copies its path, as it was written.
        if url.isFileURL { return (url.path as NSString).abbreviatingWithTildeInPath }
        if let file = RemoteFiles.parse(url) { return file.path }
        guard let scheme = url.scheme?.lowercased(), ["mailto", "tel", "sms", "facetime"].contains(scheme) else {
            return url.absoluteString
        }
        var rest = String(url.absoluteString.dropFirst(scheme.count + 1))
        if rest.hasPrefix("//") { rest.removeFirst(2) }
        if let query = rest.firstIndex(of: "?") { rest = String(rest[..<query]) }
        rest = rest.removingPercentEncoding ?? rest
        return rest.isEmpty ? url.absoluteString : rest
    }

    @MainActor @discardableResult
    static func copyLink(_ url: URL) -> Bool {
        put(linkText(url), said: url.isFileURL || RemoteFiles.parse(url) != nil ? L("Path copied") : L("Link copied"))
    }

    /// A shared note's link: on the clipboard, and Open in the toast. The
    /// address itself says nothing to a person, so it is not shown.
    @MainActor @discardableResult
    static func putShared(_ url: URL) -> Bool {
        // A copy that failed has told of itself.
        guard put(url.absoluteString, quiet: true) else { return false }
        Toast.shared.show(L("Link copied"), kind: .success, duration: 5,
                          button: ToastButton(title: L("Open")) { LinkCard.open(url) })
        return true
    }

    /// Where words selected before stand in a text that changed since: at the
    /// same place while they are still there, else the nearest copy of them
    /// with the same words around; nil when they are gone.
    static func moved(_ range: NSRange, from old: String, to new: String) -> NSRange? {
        let old = old as NSString, new = new as NSString
        guard range.length > 0, NSMaxRange(range) <= old.length else { return nil }
        let words = old.substring(with: range)
        if NSMaxRange(range) <= new.length, new.substring(with: range) == words { return range }
        for around in [24, 8, 0] {
            let from = max(0, range.location - around), to = min(old.length, NSMaxRange(range) + around)
            let piece = old.substring(with: NSRange(location: from, length: to - from))
            var best: NSRange?
            var at = 0
            while at < new.length {
                let hit = new.range(of: piece, options: .literal, range: NSRange(location: at, length: new.length - at))
                guard hit.location != NSNotFound else { break }
                if best.map({ abs(hit.location - from) < abs($0.location - from) }) != false { best = hit }
                at = hit.location + 1
            }
            if let best { return NSRange(location: best.location + range.location - from, length: range.length) }
        }
        return nil
    }
}

/// A text whose words the person picks with the mouse. While the button is
/// down in it, or its card is open on a link, what it shows must not change
/// under them (`isHeld`): a text set anew in the middle of a drag made a
/// selection by words go on by letters and end at other words.
class PickableTextView: NSTextView {
    private var holds = 0
    var isHeld: Bool { holds > 0 }
    /// The text may change again: what came meanwhile is shown now.
    var onLetGo: (() -> Void)?

    func hold() { holds += 1 }

    func letGo() {
        guard holds > 0 else { return }
        holds -= 1
        if holds == 0 { onLetGo?() }
    }

    override func mouseDown(with event: NSEvent) {
        hold()
        super.mouseDown(with: event)
        letGo()
    }

    /// Exactly the words selected, as plain text: the colours of a rich copy
    /// pasted white on white into Notes and mail.
    override func copy(_ sender: Any?) {
        if let words = CopyTarget.selected(in: self) { CopyTarget.put(words) }
    }

    override func cut(_ sender: Any?) { CopyTarget.cut(from: self) }
}

/// A link under a right click, the same everywhere: it lights up as if
/// selected and the card starts with copying it.
@MainActor
enum LinkCard {
    static func rows(_ url: URL) -> [CardItem] {
        if let file = RemoteFiles.parse(url) {
            return [CardItem(title: L("Copy Path"), symbol: "doc.on.doc") { CopyTarget.copyLink(url) },
                    CardItem(title: L("Open"), symbol: "arrow.up.forward.square") { RemoteFiles.shared.open(url) },
                    CardItem(title: L("Show in Finder"), symbol: "folder") { RemoteFiles.shared.reveal(url) },
                    CardItem(title: L("Download"), symbol: "arrow.down.circle") {
                        RemoteFiles.shared.fetch(window: file.window, path: file.path, then: .keep) { _ in }
                    }]
        }
        guard url.isFileURL else {
            let copy = CardItem(title: L("Copy Link"), symbol: "link") { CopyTarget.copyLink(url) }
            // Web pages and mail only (26.12): `smb://`, `vnc://` and the like
            // in a note's words open nothing.
            guard OpenLink.markdown(url) != nil else { return [copy] }
            return [copy, CardItem(title: L("Open Link"), symbol: "arrow.up.forward.square") { open(url) }]
        }
        let copy = CardItem(title: L("Copy Path"), symbol: "doc.on.doc") { CopyTarget.copyLink(url) }
        guard FileManager.default.fileExists(atPath: url.path) else { return [copy] }
        // A program shows in Finder instead of running (26.12).
        return [copy,
                CardItem(title: L("Open"), symbol: "arrow.up.forward.square") { OpenLink.file(url) },
                CardItem(title: L("Show in Finder"), symbol: "folder") { OpenLink.revealFile(url) }]
    }

    static var open: (URL) -> Void = { NSWorkspace.shared.open($0) }

    /// The link's letters on the selection's ground until the card goes.
    static func light(_ text: NSTextView, _ range: NSRange, while card: CardMenu?) {
        guard let card, let lm = text.layoutManager, NSMaxRange(range) <= (text.string as NSString).length else { return }
        let ground = text.selectedTextAttributes[.backgroundColor] as? NSColor ?? Palette.selection(light: false)
        // A link's own blue does not read on the selection's blue: plain ink while it is lit.
        let dark = (ground.usingColorSpace(.sRGB)?.brightnessComponent ?? 0) < 0.75
        lm.addTemporaryAttributes([.backgroundColor: ground, .foregroundColor: Palette.gray(dark ? 1 : 0)], forCharacterRange: range)
        (text as? PickableTextView)?.hold()
        let closed = card.onClose
        card.onClose = { [weak text] in
            closed?()
            guard let text else { return }
            if NSMaxRange(range) <= (text.string as NSString).length {
                for key in [NSAttributedString.Key.backgroundColor, .foregroundColor] {
                    text.layoutManager?.removeTemporaryAttribute(key, forCharacterRange: range)
                }
            }
            (text as? PickableTextView)?.letGo()
        }
    }

    /// The first address in plain words (a task's title, a poll's option).
    static func first(in words: String) -> URL? {
        guard let found = try? NSDataDetector(types: NSTextCheckingResult.CheckingType.link.rawValue) else { return nil }
        let url = found.firstMatch(in: words, range: NSRange(location: 0, length: (words as NSString).length))?.url
        return url?.isFileURL == true ? nil : url
    }

    /// What a terminal calls a link: an address, or a path to a file here
    /// ("Sources/a.swift:12" loses its line number).
    static func url(ofTerminal link: String) -> URL? {
        if let url = URL(string: link), let scheme = url.scheme, scheme.count > 1,
           link.contains("://") || ["mailto", "tel"].contains(scheme.lowercased()) { return url }
        let path = link.replacingOccurrences(of: #"(:\d+){1,2}$"#, with: "", options: .regularExpression)
        return SimpleMarkdown.existingFile(path)
    }
}

extension NSTextView {
    /// The link, or the path an agent wrote, under a point of the window, and its letters.
    func linkUnder(_ windowPoint: NSPoint) -> (url: URL, range: NSRange)? {
        guard let lm = layoutManager, let tc = textContainer, let storage = textStorage, storage.length > 0 else { return nil }
        var p = convert(windowPoint, from: nil)
        p.x -= textContainerOrigin.x
        p.y -= textContainerOrigin.y
        let glyph = lm.glyphIndex(for: p, in: tc)
        guard lm.boundingRect(forGlyphRange: NSRange(location: glyph, length: 1), in: tc).insetBy(dx: -2, dy: -2).contains(p) else { return nil }
        let at = lm.characterIndexForGlyph(at: glyph)
        guard at < storage.length else { return nil }
        let all = NSRange(location: 0, length: storage.length)
        var range = NSRange()
        switch storage.attribute(.link, at: at, longestEffectiveRange: &range, in: all) {
        case let url as URL: return (url, range)
        case let text as String: if let url = URL(string: text) { return (url, range) }
        default: break
        }
        guard let path = storage.attribute(.notePath, at: at, longestEffectiveRange: &range, in: all) as? String else { return nil }
        return (URL(fileURLWithPath: (path as NSString).expandingTildeInPath), range)
    }
}
