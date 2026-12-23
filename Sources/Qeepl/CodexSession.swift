import AppKit
import Darwin

// The simple view of a Codex terminal (0.4.280), next to Claude's: Codex
// writes the conversation to ~/.codex/sessions/…/rollout-<id>.jsonl and keeps
// its own bottom on the screen: the "›" box, the model line and the hints
// under it, the "• Working (… esc to interrupt)" line above it while it works.

/// Codex's file, line by line, as the simple view's messages.
enum CodexTranscript {
    /// One line of Codex's file as a prompt, Codex's words or the end of a
    /// turn; nil for everything else (instructions, tool calls, reasoning).
    /// Codex 0.164–0.172 write `item_completed` events with a `UserMessage` or
    /// an `AgentMessage`; older ones wrote `user_message` and `agent_message`.
    static func message<S: StringProtocol>(line: S, images: Bool = false) -> ClaudeTranscript.Message? {
        guard let obj = try? JSONSerialization.jsonObject(with: Data(line.utf8)) as? [String: Any],
              obj["type"] as? String == "event_msg", let payload = obj["payload"] as? [String: Any],
              let kind = payload["type"] as? String else { return nil }
        let at = (obj["timestamp"] as? String).flatMap { ISO8601DateFormatter.fractional.date(from: $0) }
        switch kind {
        case "task_complete":
            return ClaudeTranscript.Message(user: false, text: "", at: at, end: true)
        case "turn_aborted":
            // Esc: read as Claude's own line for it, so the turn says "Interrupted".
            return ClaudeTranscript.Message(user: true, text: SimpleTranscript.interruptMark + " by user]", at: at)
        case "item_completed":
            guard let item = payload["item"] as? [String: Any], let type = item["type"] as? String,
                  type == "UserMessage" || type == "AgentMessage" else { return nil }
            let parts = item["content"] as? [[String: Any]] ?? []
            let text = parts.compactMap { ($0["type"] as? String)?.lowercased() == "text" ? $0["text"] as? String : nil }
                .joined(separator: "\n").trimmingCharacters(in: .whitespacesAndNewlines)
            let pictures = images && type == "UserMessage" ? pictureKeys(parts) : []
            guard !text.isEmpty || !pictures.isEmpty else { return nil }
            return ClaudeTranscript.Message(user: type == "UserMessage", text: text, at: at, images: pictures)
        case "user_message", "agent_message":
            guard let text = (payload["message"] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines),
                  !text.isEmpty else { return nil }
            return ClaudeTranscript.Message(user: kind == "user_message", text: text, at: at)
        default:
            return nil
        }
    }

    /// Pictures pasted with a prompt: a file Codex saved, or inline data.
    static func pictureKeys(_ parts: [[String: Any]]) -> [String] {
        parts.compactMap { part in
            switch part["type"] as? String {
            case "local_image":
                guard let path = part["path"] as? String, path.hasPrefix("/"),
                      let data = FileManager.default.contents(atPath: path), !data.isEmpty else { return nil }
                return SimpleImages.shared.add(data)
            case "image":
                guard let url = (part["image_url"] as? String) ?? (part["url"] as? String),
                      url.hasPrefix("data:"), let comma = url.firstIndex(of: ",") else { return nil }
                return SimpleImages.shared.add(base64: String(url[url.index(after: comma)...]))
            default:
                return nil
            }
        }
    }

    /// The prompts of a file, newest first, from its last 2 MB.
    static func lastPrompts(path: String, count: Int = 3) -> [String] {
        let size = ((try? FileManager.default.attributesOfItem(atPath: path))?[.size] as? NSNumber)?.uint64Value ?? 0
        if let hit = promptCache[path], hit.size == size { return hit.prompts }
        guard let h = FileHandle(forReadingAtPath: path) else { return [] }
        defer { try? h.close() }
        let window: UInt64 = 2_000_000
        try? h.seek(toOffset: size > window ? size - window : 0)
        let data = (try? h.readToEnd()) ?? Data()
        var prompts: [String] = []
        for line in String(decoding: data, as: UTF8.self).split(separator: "\n").reversed() where prompts.count < count {
            guard line.contains("\"UserMessage\"") || line.contains("\"user_message\"") else { continue }
            if let m = message(line: line), m.user, !m.text.isEmpty { prompts.append(m.text) }
        }
        if promptCache.count > 64 { promptCache.removeAll() }
        promptCache[path] = (size, prompts)
        return prompts
    }
    private static var promptCache: [String: (size: UInt64, prompts: [String])] = [:]
}

/// Which of Codex's files is this terminal's. Codex 0.172 keeps them open in
/// one background server for all its terminals (`codex app-server`), and its
/// hooks run there too: neither the process tree nor a hook tells the
/// terminal. A file is this terminal's when Codex was started in its folder
/// and its latest prompt is on this terminal's screen.
enum CodexSessions {
    private static var openCache: (at: Date, paths: [String]) = (.distantPast, [])
    private static var cwdCache: [String: String] = [:]

    /// Every rollout file open in a process named codex, at most every 2 s.
    static func openRollouts() -> [String] {
        if Date().timeIntervalSince(openCache.at) < 2 { return openCache.paths }
        var paths: [String] = []
        for pid in allPids() where processName(pid) == "codex" {
            paths += openFiles(pid).filter(isRollout)
        }
        var seen = Set<String>()
        paths = paths.filter { seen.insert($0).inserted }
        openCache = (Date(), paths)
        return paths
    }

    static func isRollout(_ path: String) -> Bool {
        (path as NSString).lastPathComponent.hasPrefix("rollout-") && path.hasSuffix(".jsonl") && path.contains("/sessions/")
    }

    /// The folder Codex was started in, from the file's first line.
    static func cwd(ofRollout path: String) -> String? {
        if let hit = cwdCache[path] { return hit }
        guard let h = FileHandle(forReadingAtPath: path) else { return nil }
        defer { try? h.close() }
        let head = (try? h.read(upToCount: 512_000)) ?? Data()
        guard let nl = head.firstIndex(of: 0x0A),
              let obj = try? JSONSerialization.jsonObject(with: head[..<nl]) as? [String: Any],
              obj["type"] as? String == "session_meta",
              let cwd = (obj["payload"] as? [String: Any])?["cwd"] as? String else { return nil }
        let normal = normalize(cwd)
        if cwdCache.count > 256 { cwdCache.removeAll() }
        cwdCache[path] = normal
        return normal
    }

    /// The Codex that wrote the file ("0.172.0"), from its first line.
    static func version(ofRollout path: String) -> String? {
        if let hit = versionCache[path] { return hit }
        guard let h = FileHandle(forReadingAtPath: path) else { return nil }
        defer { try? h.close() }
        let head = (try? h.read(upToCount: 512_000)) ?? Data()
        guard let nl = head.firstIndex(of: 0x0A),
              let obj = try? JSONSerialization.jsonObject(with: head[..<nl]) as? [String: Any],
              let version = (obj["payload"] as? [String: Any])?["cli_version"] as? String else { return nil }
        versionCache[path] = version
        return version
    }
    private static var versionCache: [String: String] = [:]

    static func normalize(_ path: String) -> String {
        URL(fileURLWithPath: path).resolvingSymlinksInPath().standardizedFileURL.path
    }

    /// This terminal's file among `open` ones: Codex started in `folder`, and
    /// one of its latest prompts on the terminal (`text`, read only when
    /// needed). The file already found stays while it is open.
    static func pick(open: [String], folder: String?, current: String?, text: () -> String) -> String? {
        if let current, open.contains(current) { return current }
        guard let folder else { return nil }
        let wanted = normalize(folder)
        let here = open.filter { cwd(ofRollout: $0) == wanted }
        guard !here.isEmpty else { return nil }
        let raw = text()
        // The prompts as Codex shows them: "› words", cut to the width of the
        // window ("…") or wrapped onto the rows under it. A prompt matches
        // when one of them starts it.
        let shown: [String] = raw.split(separator: "\n").compactMap { row in
            let line = row.trimmingCharacters(in: .whitespaces)
            guard line.hasPrefix("›") else { return nil }
            var words = squeeze(String(line.dropFirst()))
            if words.hasSuffix("…") { words.removeLast() }
            return words.count >= 6 ? words : nil
        }
        // The conversation's name is in the line under the box, also when the
        // prompt has scrolled away. Only there: Codex 0.180's Command Center
        // ("← for agents") lists every conversation by name, and a fresh Codex
        // took "Lota Helper" from that list for its own (23.12).
        let status = squeeze(statusLine(raw))
        let matching = here.filter { path in
            if let name = threadName(ofRollout: path).map(squeeze), name.count >= 6, status.contains(name) { return true }
            return lastPrompts(path).contains { prompt in
                let whole = squeeze(prompt)
                return shown.contains { whole.hasPrefix($0) }
            }
        }
        // Several sessions of this folder show the same prompt: the newest.
        return matching.max { modified($0) < modified($1) }
    }

    private static func lastPrompts(_ path: String) -> [String] { CodexTranscript.lastPrompts(path: path) }

    /// The rows under Codex's last input box: model, folder, the
    /// conversation's name (wrapped onto the next row when long).
    static func statusLine(_ raw: String) -> String {
        let rows = raw.split(separator: "\n", omittingEmptySubsequences: false).map(String.init)
        guard let box = rows.lastIndex(where: { $0.trimmingCharacters(in: .whitespaces).hasPrefix("›") }) else { return "" }
        let under = rows[(box + 1)...].filter { !$0.trimmingCharacters(in: .whitespaces).isEmpty }
        return under.prefix(2).joined(separator: "\n")
    }

    /// The name Codex gave the conversation ("Explain why the sky is blue"),
    /// from its `session_index.jsonl` next to the sessions folder.
    static func threadName(ofRollout path: String) -> String? {
        let name = (path as NSString).lastPathComponent
        guard name.hasSuffix(".jsonl"), name.count > 42 else { return nil }
        let id = String(name.dropLast(6).suffix(36))
        var dir = (path as NSString).deletingLastPathComponent
        while !dir.isEmpty, dir != "/", (dir as NSString).lastPathComponent != "sessions" {
            dir = (dir as NSString).deletingLastPathComponent
        }
        let index = ((dir as NSString).deletingLastPathComponent as NSString).appendingPathComponent("session_index.jsonl")
        return threadNames(index: index)[id]
    }
    private static var indexCache: [String: (size: UInt64, names: [String: String])] = [:]

    static func threadNames(index: String) -> [String: String] {
        let size = ((try? FileManager.default.attributesOfItem(atPath: index))?[.size] as? NSNumber)?.uint64Value ?? 0
        if let hit = indexCache[index], hit.size == size { return hit.names }
        guard let h = FileHandle(forReadingAtPath: index) else { return [:] }
        defer { try? h.close() }
        let window: UInt64 = 1_000_000
        try? h.seek(toOffset: size > window ? size - window : 0)
        var names: [String: String] = [:]
        for line in String(decoding: (try? h.readToEnd()) ?? Data(), as: UTF8.self).split(separator: "\n") {
            guard let obj = try? JSONSerialization.jsonObject(with: Data(line.utf8)) as? [String: Any],
                  let id = obj["id"] as? String, let name = obj["thread_name"] as? String, !name.isEmpty else { continue }
            names[id] = name
        }
        indexCache[index] = (size, names)
        return names
    }

    /// Letters only, spaces and line ends out: the screen wraps a prompt
    /// where its width ends.
    static func squeeze(_ s: String) -> String {
        String(s.unicodeScalars.filter { !CharacterSet.whitespacesAndNewlines.contains($0) }.map(Character.init))
    }

    private static func modified(_ path: String) -> Date {
        ((try? FileManager.default.attributesOfItem(atPath: path))?[.modificationDate] as? Date) ?? .distantPast
    }

    private static func allPids() -> [pid_t] {
        let count = proc_listallpids(nil, 0)
        guard count > 0 else { return [] }
        var pids = [pid_t](repeating: 0, count: Int(count) + 64)
        let n = pids.withUnsafeMutableBytes { raw in proc_listallpids(raw.baseAddress, Int32(raw.count)) }
        return pids.prefix(max(0, Int(n))).filter { $0 > 0 }
    }

    private static func processName(_ pid: pid_t) -> String {
        var name = [CChar](repeating: 0, count: 2 * Int(MAXCOMLEN) + 1)
        guard proc_name(pid, &name, UInt32(name.count)) > 0 else { return "" }
        return String(cString: name)
    }

    /// The paths of a process's open files.
    static func openFiles(_ pid: pid_t) -> [String] {
        let bytes = proc_pidinfo(pid, PROC_PIDLISTFDS, 0, nil, 0)
        guard bytes > 0 else { return [] }
        let stride = MemoryLayout<proc_fdinfo>.stride
        var fds = [proc_fdinfo](repeating: proc_fdinfo(), count: Int(bytes) / stride + 16)
        let got = fds.withUnsafeMutableBytes { raw in proc_pidinfo(pid, PROC_PIDLISTFDS, 0, raw.baseAddress, Int32(raw.count)) }
        guard got > 0 else { return [] }
        var out: [String] = []
        for fd in fds.prefix(Int(got) / stride) where fd.proc_fdtype == UInt32(PROX_FDTYPE_VNODE) {
            var info = vnode_fdinfowithpath()
            let size = Int32(MemoryLayout<vnode_fdinfowithpath>.size)
            guard proc_pidfdinfo(pid, fd.proc_fd, PROC_PIDFDVNODEPATHINFO, &info, size) == size else { continue }
            let path = withUnsafeBytes(of: info.pvip.vip_path) { raw in
                String(cString: raw.bindMemory(to: CChar.self).baseAddress!)
            }
            if !path.isEmpty { out.append(path) }
        }
        return out
    }
}

/// Codex's bottom on the screen, in the terms of Claude's (`ClaudeScreen.Bottom`).
enum CodexScreen {
    /// Codex's box: its "›" row, the lowest near the end, nothing of the
    /// conversation ("• …") under it. "› 1. Yes" is a menu of Codex's: the
    /// plain terminal shows it.
    static func bottom(_ rows: [String]) -> ClaudeScreen.Bottom {
        let lowest = max(0, rows.count - 18)
        var i = rows.count - 1
        while i >= lowest {
            let row = rows[i]
            if row.hasPrefix("›") {
                let rest = row.dropFirst().trimmingCharacters(in: .whitespaces)
                if isOption(rest) || isChoice(rows, at: i) { return .none }
                let boxTop = top(rows, box: i)
                return .input(top: min(boxTop, popupTop(rows, box: i) ?? boxTop))
            }
            if row.hasPrefix("• ") || row.hasPrefix("─") { return .none }
            i -= 1
        }
        return .none
    }

    /// The list Codex opens above its box while "/", "@" or "$" is typed in it
    /// (0.174: "› /rename  rename the current thread" and the commands under
    /// it, then the box). Its first row, so the plain terminal shows it: the
    /// simple view covered everything above the box and the list was gone.
    static func popupTop(_ rows: [String], box: Int) -> Int? {
        let typed = rows[box].dropFirst().trimmingCharacters(in: .whitespaces)
        guard let first = typed.first, "/@$".contains(first) else { return nil }
        func gap(_ r: String) -> Bool {
            let t = r.trimmingCharacters(in: .whitespaces)
            return t.isEmpty || t.allSatisfy { $0 == "─" }
        }
        var k = box - 1
        if k >= 0, gap(rows[k]) { k -= 1 }
        var start: Int?
        var picked = false
        while k >= 0, box - k <= 18 {
            let r = rows[k]
            if gap(r) || r.hasPrefix("•") { break }
            if r.hasPrefix("›") { picked = true }
            start = k
            k -= 1
        }
        return picked ? start : nil
    }

    /// Codex 0.180's choices without numbers ("Your 2026 Codex Recap",
    /// "› Watch now", "Don't ask again for 2026", then "↑↓ choose · enter
    /// select · esc dismiss"): a menu, not the box. The plain terminal shows
    /// it whole (23.12: the view took "› Watch now" for a typed prompt).
    static func isChoice(_ rows: [String], at box: Int) -> Bool {
        let typed = rows[box].dropFirst().trimmingCharacters(in: .whitespaces)
        if let first = typed.first, "/@$".contains(first) { return false }
        return rows[(box + 1)..<min(rows.count, box + 6)].contains { $0.contains("enter select") && $0.contains("esc dismiss") }
    }

    /// "1. Trust and continue": a numbered choice.
    static func isOption(_ s: String) -> Bool {
        let digits = s.prefix { $0.isNumber }
        return !digits.isEmpty && s.dropFirst(digits.count).hasPrefix(".")
    }

    /// The box with the blank row above it, or Codex's working line above
    /// that ("• Working (12s • esc to interrupt)"): from there down it stays
    /// the terminal.
    static func top(_ rows: [String], box: Int) -> Int {
        if let working = workingRow(rows, box: box) { return working }
        return box > 0 && rows[box - 1].trimmingCharacters(in: .whitespaces).isEmpty ? box - 1 : box
    }

    /// "• Working (9m 19s • esc to interrupt)" above the box, with Codex's tip
    /// under it ("└ Tip: …", wrapped) and empty rows (30.11: the tip stood in
    /// between, the line was looked for right above the box only and the view
    /// covered it: nothing showed Codex was at work).
    static func workingRow(_ rows: [String], box: Int) -> Int? {
        var k = box - 1
        while k >= 0, box - k <= 10 {
            if isWorking(rows[k]) { return k }
            if rows[k].hasPrefix("•") || rows[k].hasPrefix("›") || rows[k].hasPrefix("─") { return nil }
            k -= 1
        }
        return nil
    }

    static func isWorking(_ row: String) -> Bool {
        row.hasPrefix("• ") && row.contains("to interrupt")
    }
}

extension CodexScreen {
    /// The line under Codex's box ("GPT-6.1-Sol medium · ~ · Qeepl Hepler ·
    /// Main [default]"): its row and the model in front.
    /// A prompt in the box runs on under "›" for as many rows as it wraps;
    /// the line comes after the box's empty row (30.11: the first of those
    /// rows was taken for it, nothing was found, and Codex's own pink line
    /// showed while a prompt was typed in). `model`: the one found before,
    /// a row starting with it is the line wherever it is.
    static func footer(_ rows: [String], model: String? = nil) -> (row: Int, model: String)? {
        let lowest = max(0, rows.count - 18)
        guard lowest < rows.count, let box = (lowest..<rows.count).last(where: { rows[$0].hasPrefix("›") }) else { return nil }
        func parsed(_ r: Int) -> (row: Int, model: String)? {
            let line = rows[r].trimmingCharacters(in: .whitespaces)
            guard let dot = line.range(of: " · ") else { return nil }
            return (r, String(line[..<dot.lowerBound]))
        }
        if let model, !model.isEmpty,
           let r = ((box + 1)..<rows.count).first(where: { rows[$0].trimmingCharacters(in: .whitespaces).hasPrefix(model + " · ") }) {
            return parsed(r)
        }
        var r = box + 1
        while r < rows.count, !rows[r].trimmingCharacters(in: .whitespaces).isEmpty { r += 1 }
        while r < rows.count, rows[r].trimmingCharacters(in: .whitespaces).isEmpty { r += 1 }
        return r < rows.count ? parsed(r) : nil
    }
}

/// Codex's subscription limits, from the last `token_count` event of its
/// file: `rate_limits.primary` / `secondary`, each with `used_percent`,
/// `window_minutes` (300 = five hours, 10080 = a week) and `resets_at`.
enum CodexLimits {
    static func read(path: String) -> ClaudeStatus? {
        guard let h = FileHandle(forReadingAtPath: path) else { return nil }
        defer { try? h.close() }
        let size = (try? h.seekToEnd()) ?? 0
        // The last token count is nearly always in the last 128 KB; a
        // megabyte only when it is not (30.11: a megabyte on every read).
        var text = ""
        for window: UInt64 in [128_000, 1_000_000] {
            try? h.seek(toOffset: size > window ? size - window : 0)
            guard let data = try? h.readToEnd() else { return nil }
            text = String(decoding: data, as: UTF8.self)
            if text.contains("\"rate_limits\"") || size <= window { break }
        }
        for line in text.split(separator: "\n").reversed() where line.contains("\"rate_limits\"") {
            guard let obj = try? JSONSerialization.jsonObject(with: Data(line.utf8)) as? [String: Any],
                  let payload = obj["payload"] as? [String: Any],
                  let limits = payload["rate_limits"] as? [String: Any] else { continue }
            return status(limits)
        }
        return nil
    }

    static func status(_ limits: [String: Any]) -> ClaudeStatus? {
        var s = ClaudeStatus()
        for key in ["primary", "secondary"] {
            guard let l = limits[key] as? [String: Any], let used = (l["used_percent"] as? NSNumber)?.doubleValue else { continue }
            let minutes = (l["window_minutes"] as? NSNumber)?.intValue ?? 0
            let resets = (l["resets_at"] as? NSNumber).map { Date(timeIntervalSince1970: $0.doubleValue) }
            if minutes <= 360 { s.fiveHour = Int(used.rounded()); s.fiveHourResets = resets }
            else { s.week = Int(used.rounded()); s.weekResets = resets }
        }
        return s.fiveHour == nil && s.week == nil ? nil : s
    }

    /// "GPT-6.1-Sol medium · 5h 37% · wk 12% (4)", as the line under Claude
    /// reads (the day the week starts again in brackets).
    static func line(model: String, status: ClaudeStatus?) -> String {
        var parts = [model]
        if let five = status?.fiveHour { parts.append("5h \(five)%") }
        if let week = status?.week {
            let day = status?.weekResets.map { " (\(Calendar.current.component(.day, from: $0)))" } ?? ""
            parts.append("wk \(week)%" + day)
        }
        return parts.joined(separator: " · ")
    }

    /// The line with its limits in the colors of Claude's (`Palette.usageInk`);
    /// the day in brackets stays quiet, as there.
    static func painted(model: String, status: ClaudeStatus?, font: NSFont, ink: NSColor, light: Bool) -> NSMutableAttributedString {
        let words = line(model: model, status: status)
        let out = NSMutableAttributedString(string: words, attributes: [.font: font, .foregroundColor: ink])
        for (label, percent) in [("5h", status?.fiveHour), ("wk", status?.week)] {
            guard let percent, let color = Palette.usageInk(percent)?.on(light: light) else { continue }
            let r = (words as NSString).range(of: " · \(label) \(percent)%", options: .backwards)
            if r.location != NSNotFound { out.addAttribute(.foregroundColor, value: color, range: NSRange(location: r.location + 3, length: r.length - 3)) }
        }
        return out
    }
}

/// Codex's own lines under its box ("← for agents · ? for shortcuts",
/// "⚠ 11 warnings", the folder, the conversation's name, the profile) cannot
/// be turned off: Qeepl lays one line of its own over them, like the one
/// under Claude, "Codex" in blue (0.4.285). A row of air stays between it and
/// the box, as under Claude's (0.4.287). The line is real text: it selects
/// and copies what it shows; a press on the rest only comes back to the
/// terminal, whose hidden rows under it are never selected.
final class CodexFooterView: NSView {
    private let text = CodexFooterText(frame: .zero)
    var line = NSAttributedString() {
        didSet { if line != text.textStorage.map({ NSAttributedString(attributedString: $0) }) { text.textStorage?.setAttributedString(line); needsLayout = true } }
    }
    // Laid out and drawn again only on a real change: set on every tick, they
    // laid the line out each time (30.11, in the profile of a stalling canvas).
    var background: NSColor = Palette.shade { didSet { if background != oldValue { needsDisplay = true } } }
    var rowHeight: CGFloat = 16 { didSet { if rowHeight != oldValue { needsLayout = true } } }
    var left: CGFloat = 16 { didSet { if left != oldValue { needsLayout = true } } }
    weak var terminal: NSView? { didSet { text.terminal = terminal } }
    var lineFrame: NSRect { text.frame }

    override init(frame: NSRect) {
        super.init(frame: frame)
        text.isEditable = false
        text.isSelectable = true
        text.drawsBackground = false
        text.textContainerInset = .zero
        text.textContainer?.lineFragmentPadding = 0
        text.textContainer?.widthTracksTextView = false
        text.isVerticallyResizable = false
        addSubview(text)
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) is not supported") }

    override func layout() {
        super.layout()
        let size = line.size()
        // In the middle between the box and the window's edge: air on both
        // sides, as under Claude's box (30.11: on the second row it had none
        // under it, on the first none over it).
        let y = ((bounds.height - size.height) / 2).rounded()
        text.frame = NSRect(x: left, y: y, width: min(ceil(size.width) + 2, max(0, bounds.width - left)), height: ceil(size.height))
        text.textContainer?.containerSize = NSSize(width: text.frame.width, height: .greatestFiniteMagnitude)
    }

    override func hitTest(_ point: NSPoint) -> NSView? {
        let p = convert(point, from: superview)
        guard !isHidden, bounds.contains(p) else { return nil }
        return text.frame.contains(p) ? text : self
    }

    override func mouseDown(with event: NSEvent) {
        enclosingCanvasWindow?.pressedInside()
        window?.makeFirstResponder(terminal)
    }

    override func draw(_ dirtyRect: NSRect) {
        background.setFill()
        bounds.fill()
    }
}

/// The line's words: selected and copied as shown; typing goes to Codex.
final class CodexFooterText: PickableTextView {
    weak var terminal: NSView?

    override func mouseDown(with event: NSEvent) {
        enclosingCanvasWindow?.pressedInside()
        super.mouseDown(with: event)
    }

    override func keyDown(with event: NSEvent) {
        if event.modifierFlags.intersection(.deviceIndependentFlagsMask).contains(.command) { return super.keyDown(with: event) }
        guard let terminal else { return }
        window?.makeFirstResponder(terminal)
        terminal.keyDown(with: event)
    }
}

/// The bullet of Codex's "• Working" line, turning like Claude's spinner in
/// Codex's blue (30.11: nothing on Codex's screen moved while it worked). The
/// simple view turns the star of its own "✻ Working…" line with it too. The
/// glyphs are drawn once and turned by Core Animation: drawn on the main
/// thread eight times a second it showed in the profile of a stalling canvas.
final class CodexSpinnerView: NSView {
    static let frames: [String] = ["·", "✢", "✳", "✶", "✻", "✽", "✻", "✶", "✳", "✢"]
    static let step: CFTimeInterval = 0.12
    var font = NSFont.monospacedSystemFont(ofSize: 13, weight: .regular) { didSet { if font != oldValue { built = nil; needsLayout = true } } }
    var ink = Palette.secondary { didSet { if ink != oldValue { built = nil; needsLayout = true } } }
    var background = Palette.shade { didSet { layer?.backgroundColor = background.cgColor } }
    private let glyph = CALayer()
    private var built: NSSize?
    /// How many glyph pictures were made: once per size, font and colour.
    private(set) var builds = 0

    override init(frame: NSRect) {
        super.init(frame: frame)
        wantsLayer = true
        layer?.backgroundColor = background.cgColor
        glyph.contentsGravity = .left
        layer?.addSublayer(glyph)
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) is not supported") }

    override func hitTest(_ point: NSPoint) -> NSView? { nil }

    override func layout() {
        super.layout()
        glyph.frame = bounds
        guard bounds.width > 0, bounds.height > 0, built != bounds.size else { return }
        built = bounds.size
        builds += 1
        let scale = window?.backingScaleFactor ?? 2
        let size = bounds.size
        let attrs: [NSAttributedString.Key: Any] = [.font: font, .foregroundColor: ink]
        let pictures: [CGImage] = Self.frames.compactMap { frame in
            let image = NSImage(size: size, flipped: false) { rect in
                let glyph = NSAttributedString(string: frame, attributes: attrs)
                let g = glyph.size()
                glyph.draw(at: NSPoint(x: 0, y: ((rect.height - g.height) / 2).rounded()))
                return true
            }
            var r = NSRect(origin: .zero, size: size)
            let rep = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: Int(size.width * scale), pixelsHigh: Int(size.height * scale),
                                       bitsPerSample: 8, samplesPerPixel: 4, hasAlpha: true, isPlanar: false,
                                       colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0)
            rep?.size = size
            guard let rep, let ctx = NSGraphicsContext(bitmapImageRep: rep) else { return image.cgImage(forProposedRect: &r, context: nil, hints: nil) }
            NSGraphicsContext.saveGraphicsState()
            NSGraphicsContext.current = ctx
            image.draw(in: r)
            NSGraphicsContext.restoreGraphicsState()
            return rep.cgImage
        }
        glyph.contentsScale = scale
        glyph.removeAllAnimations()
        glyph.contents = pictures.first
        guard pictures.count > 1 else { return }
        let turn = CAKeyframeAnimation(keyPath: "contents")
        turn.values = pictures
        turn.calculationMode = .discrete
        turn.duration = Self.step * Double(pictures.count)
        turn.repeatCount = .infinity
        turn.isRemovedOnCompletion = false
        glyph.add(turn, forKey: "turn")
    }

    /// The animation, for tests: running with one picture per glyph.
    var turning: Bool { (glyph.animation(forKey: "turn") as? CAKeyframeAnimation)?.values?.count == Self.frames.count }
}
