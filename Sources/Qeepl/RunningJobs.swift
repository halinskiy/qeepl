import AppKit

/// A command an agent runs out of sight, as the jobs chip lists it
/// (27.11: "flutter +11 running" told nothing; a click on the chip
/// drops every command down from the titlebar, a pill each).
struct RunningJob: Equatable {
    var command: String
    var since: Date?
    /// One of Claude's own agents (`SubagentLog`): `command` is its description.
    var agent = false
    /// Not a command but words saying what the agent waits on or does
    /// ("Waiting for Qeepl Temp", `AgentWaits`): set in the words' font.
    var words = false

    init(command: String, since: Date?, agent: Bool = false, words: Bool = false) {
        self.command = command
        self.since = since
        self.agent = agent
        self.words = words
    }

    /// On the wire (`jobs` event and the snapshot's `list`, 0.4.193): older
    /// Macs ignore it and keep showing the chip's words.
    var dict: [String: Any] {
        var d: [String: Any] = ["cmd": command]
        if let since { d["since"] = since.timeIntervalSince1970.rounded() }
        if agent { d["agent"] = 1 }
        if words { d["words"] = 1 }
        return d
    }

    init?(dict: Any) {
        guard let d = dict as? [String: Any], let cmd = d["cmd"] as? String, !cmd.isEmpty else { return nil }
        command = cmd
        since = (d["since"] as? NSNumber).map { Date(timeIntervalSince1970: $0.doubleValue) }
        agent = (d["agent"] as? NSNumber)?.boolValue == true
        words = (d["words"] as? NSNumber)?.boolValue == true
    }

    static func list(_ raw: Any?) -> [RunningJob] { (raw as? [Any])?.compactMap { RunningJob(dict: $0) } ?? [] }

    /// argv as a person reads it: the program by its name, the home folder
    /// as ~, a word with spaces in quotes, one line.
    static func command(argv: [String], home: String = NSHomeDirectory()) -> String {
        guard let first = argv.first else { return "" }
        var words = [(first as NSString).lastPathComponent]
        for arg in argv.dropFirst() {
            var w = arg.replacingOccurrences(of: "\n", with: " ")
            if !home.isEmpty, w == home || w.hasPrefix(home + "/") { w = "~" + w.dropFirst(home.count) }
            if w.isEmpty || w.contains(" ") { w = "\"" + w + "\"" }
            words.append(w)
        }
        let line = words.joined(separator: " ")
        return line.count > 400 ? String(line.prefix(399)) + "…" : line
    }

    /// The command an agent asked for, out of the shell Claude Code wraps it
    /// in (`zsh -c source <snapshot> && … && eval '<command>' < /dev/null &&
    /// pwd -P >| …`): the column showed that wrapper, and the chip "zsh
    /// running" (10.12: a whole test run looked like nothing going on).
    static func asked(wrapper argv: [String], home: String = NSHomeDirectory()) -> String? {
        guard let script = argv.last(where: { $0.contains("eval '") }),
              let start = script.range(of: "eval '") else { return nil }
        var rest = script[start.upperBound...]
        // The command is quoted as one word: its own quotes are '\''.
        var out = ""
        while let quote = rest.firstIndex(of: "'") {
            out += rest[..<quote]
            let after = rest[rest.index(after: quote)...]
            if after.hasPrefix("\\''") {
                out += "'"
                rest = after.dropFirst(3)
            } else {
                rest = after
                break
            }
        }
        var line = out.replacingOccurrences(of: "\n", with: " ").trimmingCharacters(in: .whitespaces)
        guard !line.isEmpty else { return nil }
        if !home.isEmpty { line = line.replacingOccurrences(of: home + "/", with: "~/") }
        return line.count > 400 ? String(line.prefix(399)) + "…" : line
    }

    /// How long it runs: "<1m", "42m", "1h 5m", "2d 3h".
    static func age(since: Date?, now: Date = Date()) -> String? {
        guard let since else { return nil }
        let s = max(0, Int(now.timeIntervalSince(since)))
        if s < 60 { return "<1m" }
        if s < 3600 { return "\(s / 60)m" }
        if s < 86400 {
            let m = s % 3600 / 60
            return m == 0 ? "\(s / 3600)h" : "\(s / 3600)h \(m)m"
        }
        return "\(s / 86400)d \(s % 86400 / 3600)h"
    }
}

/// The words of an open header chip, drawn with Core Text: measured and drawn
/// the same at every zoom. An NSTextField measured them at 100% and at other
/// magnifications drew them wider, so "Needs You" came out as "Needs Y…".
final class ChipWordsView: NSView {
    var text = "" { didSet { if text != oldValue { line = nil; needsDisplay = true } } }
    var color: NSColor = Palette.ink { didSet { line = nil; needsDisplay = true } }
    let font = NSFont.systemFont(ofSize: 10, weight: .semibold)
    private var line: CTLine?

    private var ctLine: CTLine {
        if let line { return line }
        let made = CTLineCreateWithAttributedString(NSAttributedString(string: text, attributes: [
            .font: font, .foregroundColor: color]))
        line = made
        return made
    }

    /// The words' width, as drawn.
    var textWidth: CGFloat { ceil(CGFloat(CTLineGetTypographicBounds(ctLine, nil, nil, nil))) }

    override func draw(_ dirtyRect: NSRect) {
        guard !text.isEmpty, let ctx = NSGraphicsContext.current?.cgContext else { return }
        ctx.textMatrix = .identity
        // Capitals centred in the chip.
        ctx.textPosition = CGPoint(x: 0, y: ((bounds.height - font.capHeight) / 2).rounded())
        CTLineDraw(ctLine, ctx)
    }
}

/// The column under the jobs chip: a pill per command, right
/// edges under the chip. Only the pills take the mouse; a click on one copies
/// its command.
final class JobsColumnView: NSView {
    override var isFlipped: Bool { true }
    static let gap: CGFloat = 4

    var jobs: [RunningJob] = [] {
        didSet {
            guard jobs != oldValue else { return }
            pills.forEach { $0.removeFromSuperview() }
            pills = jobs.map { JobPillView(job: $0) }
            pills.forEach { addSubview($0) }
        }
    }
    private(set) var pills: [JobPillView] = []

    /// Lays the pills out right-aligned within `maxWidth`, as many as fit in
    /// `maxHeight`; returns the column's size.
    @discardableResult
    func fit(maxWidth: CGFloat, maxHeight: CGFloat, now: Date = Date()) -> NSSize {
        let sizes = pills.map { $0.size(maxWidth: maxWidth, now: now) }
        let width = sizes.map(\.width).max() ?? 0
        var y: CGFloat = 0
        for (pill, size) in zip(pills, sizes) {
            let fits = y + size.height <= maxHeight || y == 0
            pill.isHidden = !fits
            guard fits else { continue }
            pill.frame = NSRect(x: width - size.width, y: y, width: size.width, height: size.height)
            pill.needsDisplay = true
            y += size.height + Self.gap
        }
        return NSSize(width: width, height: max(0, y - Self.gap))
    }

    /// The pill under a point of the superview, if any: the gaps let clicks through.
    override func hitTest(_ point: NSPoint) -> NSView? {
        let local = convert(point, from: superview)
        return pills.first { !$0.isHidden && $0.frame.contains(local) }
    }
}

/// One command: monospaced, wrapped up to four lines, how long it runs on the
/// right. A click copies the command.
final class JobPillView: NSView {
    let job: RunningJob
    static let font = NSFont.monospacedSystemFont(ofSize: 11, weight: .regular)
    static let timeFont = NSFont.monospacedDigitSystemFont(ofSize: 10.5, weight: .medium)
    static let padX: CGFloat = 10, padY: CGFloat = 4, timeGap: CGFloat = 10, maxLines = 4
    private var copiedAt: Date?
    /// Tests copy into a pasteboard of their own, never the person's.
    static var pasteboard: NSPasteboard = .general

    init(job: RunningJob) {
        self.job = job
        super.init(frame: .zero)
        wantsLayer = true
        layer?.shadowColor = Palette.shade.cgColor
        layer?.shadowOpacity = 0.35
        layer?.shadowRadius = 4
        layer?.shadowOffset = CGSize(width: 0, height: -2)
        toolTip = L("Click to copy")
        showsHandCursor()
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) is not supported") }

    private var copied: Bool { copiedAt.map { Date().timeIntervalSince($0) < 1.2 } == true }
    private var shown: String { copied ? L("Copied") : job.command }
    /// An agent's description reads as words, after a quiet "Agent".
    static let agentFont = NSFont.systemFont(ofSize: 12, weight: .medium)

    private func framesetter(_ text: String) -> CTFramesetter {
        if job.words {
            return CTFramesetterCreateWithAttributedString(NSAttributedString(string: text, attributes: [
                .font: Self.agentFont, .foregroundColor: Theme.jobText]))
        }
        guard job.agent, !copied else {
            return CTFramesetterCreateWithAttributedString(NSAttributedString(string: text, attributes: [
                .font: Self.font, .foregroundColor: Theme.jobText]))
        }
        let words = NSMutableAttributedString(string: L("Agent") + "  ", attributes: [
            .font: Self.agentFont, .foregroundColor: Theme.jobText.withAlphaComponent(0.62)])
        words.append(NSAttributedString(string: text, attributes: [.font: Self.agentFont, .foregroundColor: Theme.jobText]))
        return CTFramesetterCreateWithAttributedString(words)
    }

    private func timeLine(now: Date) -> CTLine? {
        RunningJob.age(since: job.since, now: now).map {
            CTLineCreateWithAttributedString(NSAttributedString(string: $0, attributes: [
                .font: Self.timeFont, .foregroundColor: Theme.jobText.withAlphaComponent(0.62)]))
        }
    }

    private static var lineHeight: CGFloat { ceil(max(font.ascender - font.descender + font.leading,
                                                       agentFont.ascender - agentFont.descender + agentFont.leading)) }

    private var timeWidth: CGFloat = 0

    /// The pill's size for the whole command within `maxWidth`.
    func size(maxWidth: CGFloat, now: Date = Date()) -> NSSize {
        timeWidth = timeLine(now: now).map { ceil(CGFloat(CTLineGetTypographicBounds($0, nil, nil, nil))) } ?? 0
        let reserved = 2 * Self.padX + (timeWidth > 0 ? timeWidth + Self.timeGap : 0)
        let textMax = max(40, maxWidth - reserved)
        let fit = CTFramesetterSuggestFrameSizeWithConstraints(
            framesetter(job.command), CFRange(location: 0, length: 0), nil,
            CGSize(width: textMax, height: Self.lineHeight * CGFloat(Self.maxLines) + 1), nil)
        let textW = min(textMax, ceil(fit.width) + 1)
        let textH = max(Self.lineHeight, ceil(fit.height))
        return NSSize(width: textW + reserved, height: textH + 2 * Self.padY)
    }

    override func layout() {
        super.layout()
        layer?.shadowPath = CGPath(roundedRect: bounds, cornerWidth: 9, cornerHeight: 9, transform: nil)
    }

    override func draw(_ dirtyRect: NSRect) {
        guard let ctx = NSGraphicsContext.current?.cgContext else { return }
        Theme.jobBackground.setFill()
        NSBezierPath(roundedRect: bounds, xRadius: 9, yRadius: 9).fill()
        ctx.textMatrix = .identity
        let textRect = CGRect(x: Self.padX, y: Self.padY,
                              width: bounds.width - 2 * Self.padX - (timeWidth > 0 ? timeWidth + Self.timeGap : 0),
                              height: bounds.height - 2 * Self.padY)
        let frame = CTFramesetterCreateFrame(framesetter(shown), CFRange(location: 0, length: 0),
                                             CGPath(rect: textRect, transform: nil), nil)
        CTFrameDraw(frame, ctx)
        // The time on the first line's baseline, at the right.
        if let time = timeLine(now: Date()) {
            var origin = CGPoint.zero
            let lines = CTFrameGetLines(frame) as? [CTLine] ?? []
            if !lines.isEmpty { CTFrameGetLineOrigins(frame, CFRange(location: 0, length: 1), &origin) }
            let w = CGFloat(CTLineGetTypographicBounds(time, nil, nil, nil))
            ctx.textPosition = CGPoint(x: bounds.width - Self.padX - w,
                                       y: lines.isEmpty ? Self.padY : textRect.minY + origin.y)
            CTLineDraw(time, ctx)
        }
    }

    override func mouseDown(with event: NSEvent) {}
    override func mouseUp(with event: NSEvent) {
        guard bounds.contains(convert(event.locationInWindow, from: nil)) else { return }
        copyCommand()
    }

    /// The command to the clipboard; the pill says "Copied" for a moment.
    func copyCommand() {
        Self.pasteboard.clearContents()
        Self.pasteboard.setString(job.command, forType: .string)
        copiedAt = Date()
        needsDisplay = true
        DispatchQueue.main.asyncAfter(deadline: .now() + 1.3) { [weak self] in self?.needsDisplay = true }
    }
}
