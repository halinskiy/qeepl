import AppKit
import CoreText

/// The picture over a terminal that is waking up (0.4.477): the program
/// behind it needs some seconds, and the window looked ready and dead. It
/// says what is awaited and goes the moment the program drew its own screen
/// (`LoadingWatch`); no timer of its own decides that.
enum LoadingScreen: String, CaseIterable {
    case orbit
    case pixelAurora = "pixel-aurora"
    case bigLetters = "big-letters"
    case pixelMoon = "pixel-moon"
    case northernLights = "northern-lights"
    case moonPhases = "moon-phases"
    case risingTide = "rising-tide"
    case pixelWave = "pixel-wave"
    case moon, aurora, checklist

    var name: String {
        switch self {
        case .orbit: return L("Orbit")
        case .pixelAurora: return L("Pixel Aurora")
        case .bigLetters: return L("Big Letters")
        case .pixelMoon: return L("Pixel Moon")
        case .northernLights: return L("Northern Lights")
        case .moonPhases: return L("Moon Phases")
        case .risingTide: return L("Rising Tide")
        case .pixelWave: return L("Pixel Wave")
        case .moon: return L("Moon")
        case .aurora: return L("Aurora")
        case .checklist: return L("Checklist")
        }
    }

    static let enabledKey = "terminals.loadingScreen"
    static let styleKey = "terminals.loadingAnimation"
    static var enabled: Bool {
        get { UserDefaults.standard.object(forKey: enabledKey) as? Bool ?? true }
        set { UserDefaults.standard.set(newValue, forKey: enabledKey) }
    }
    static var current: LoadingScreen {
        get { UserDefaults.standard.string(forKey: styleKey).flatMap(LoadingScreen.init(rawValue:)) ?? .orbit }
        set { UserDefaults.standard.set(newValue.rawValue, forKey: styleKey) }
    }

    /// Falls apart into squares at the end; the others fade.
    var melts: Bool { [.pixelAurora, .risingTide, .pixelWave].contains(self) }
}

/// Which step a waking terminal is at, for this Mac and for the mirrors.
struct LoadingMoment: Equatable {
    /// 0: the shell starts, 1: the program starts, 2: it loads its screen.
    var step: Int
    /// "Claude", "Codex" or "ssh".
    var program: String
    /// The program cannot come up (0.4.500): the cover becomes a card with
    /// the reason and Close window.
    var failure: LoadingFailure?

    var isSSH: Bool { program == "ssh" }
    var lines: [String] {
        isSSH ? [L("Opening the window"), L("Connecting to the server"), L("Loading the session")]
            : [L("Opening the window"), L("Starting %@", program), L("Loading the conversation")]
    }
    var words: [String] { [L("Opening"), isSSH ? L("Connecting") : L("Starting"), L("Loading")] }

    /// A failure goes without "step": a Mac before 0.4.500 reads no moment
    /// from it and takes its cover away instead of loading on forever.
    var dict: [String: Any] {
        guard let failure else { return ["step": step, "program": program] }
        return ["program": program, "failed": failure.title, "why": failure.detail]
    }
    init(step: Int, program: String, failure: LoadingFailure? = nil) {
        self.step = min(2, max(0, step))
        self.program = program
        self.failure = failure
    }
    init?(dict: Any?) {
        guard let d = dict as? [String: Any], let program = d["program"] as? String else { return nil }
        if let title = d["failed"] as? String {
            self.init(step: 2, program: program, failure: LoadingFailure(title: title, detail: d["why"] as? String ?? ""))
            return
        }
        guard let step = (d["step"] as? NSNumber)?.intValue else { return nil }
        self.init(step: step, program: program)
    }
}

/// Why a waking terminal's program did not come up, in the words of its
/// card (0.4.500). Nothing in the window can mend these, so the card has one
/// button, Close window; a key shows the terminal.
struct LoadingFailure: Equatable {
    var title: String
    var detail: String

    static func conversationGone(_ program: String) -> LoadingFailure {
        LoadingFailure(title: L("The conversation is gone"), detail: L("%@ has no file for it any more", program))
    }

    static func ended(_ program: String, screen: String) -> LoadingFailure {
        let said = lastWords(screen)
        if program == "ssh" { return LoadingFailure(title: L("The server does not answer"), detail: said ?? L("ssh ended before it connected")) }
        return LoadingFailure(title: L("%@ closed right after start", program), detail: said ?? L("It ended before its screen came up"))
    }

    /// Only a server: Claude or Codex still loading a long conversation is
    /// no failure, the terminal shows how they get on.
    static func notUp(_ program: String, seconds: Int) -> LoadingFailure? {
        program == "ssh" ? LoadingFailure(title: L("The server does not answer"), detail: L("Nothing came back in %d seconds", seconds)) : nil
    }

    static func stoppedTooOften(_ program: String, times: Int, minutes: Int) -> LoadingFailure {
        LoadingFailure(title: L("%@ stopped %d times in %d minutes", program, times, minutes), detail: L("Qeepl does not bring it back any more"))
    }

    static func lost(_ program: String) -> LoadingFailure {
        LoadingFailure(title: L("%@ could not come back", program), detail: L("It ended when the window fell asleep"))
    }

    private static let errorWords = ["error", "not found", "no conversation", "denied", "refused", "could not", "couldn't",
                                     "failed", "invalid", "unknown", "timed out", "no such", "unable", "cannot"]

    /// The error the program printed last ("No conversation found with
    /// session ID: …"). Only a line that reads as one: the last line of the
    /// screen is the shell's prompt, in whatever form the person likes.
    static func lastWords(_ screen: String) -> String? {
        let lines = screen.split(separator: "\n").map { $0.trimmingCharacters(in: .whitespaces) }
        guard var line = lines.last(where: { line in
            let low = line.lowercased()
            return line.count > 6 && errorWords.contains { low.contains($0) }
        }) else { return nil }
        if line.count > 80 { line = String(line.prefix(79)) + "…" }
        return line
    }
}

// MARK: - An agent a sleeping window lost

/// What a sleeping window shows of the agent it had, when Qeepl has no
/// command to bring that agent back (23.12: Mixo's Claude, whose file was
/// gone, and a Gemini asleep since 07.12 woke as bare shells with no word).
/// The screen is all there is: it stays as it was when the window fell
/// asleep, every restore since only added "── restored ──" and a prompt.
enum LostAgent {
    /// The waking animation plays this long before it fails.
    static let beat: TimeInterval = 1.2
    private static let sshCuts = ["client_loop: send disconnect", "Read from remote host", "Connection reset by",
                                  "Timeout, server", "Broken pipe", "Connection timed out"]

    static func read(_ screen: [String]) -> (program: String, failure: LoadingFailure)? {
        let rows = screen.map { $0.replacingOccurrences(of: "\u{0}", with: " ") }
        func blank(_ r: String) -> Bool { r.trimmingCharacters(in: .whitespaces).isEmpty }
        func mark(_ r: String) -> Bool { r.trimmingCharacters(in: .whitespaces) == RestoreTrust.marker }
        // Restores and the prompts their shells printed: the screen of the
        // sleeping window is above the first of them.
        var cut = rows.count, i = rows.count - 1
        while i >= 0, blank(rows[i]) || mark(rows[i]) || isPrompt(rows[i]) {
            if mark(rows[i]) { cut = i }
            i -= 1
        }
        var end = cut
        while end > 0, blank(rows[end - 1]) { end -= 1 }
        guard end > 0 else { return nil }
        let seen = Array(rows[..<end])
        let last = seen.suffix(4)
        if last.contains(where: { $0.contains("No conversation found with session ID") }) { return ("Claude", .conversationGone("Claude")) }
        // An ssh the network cut (23.12, sf: "client_loop: send disconnect:
        // Broken pipe"); the person's own exit says only "Connection to … closed."
        if let cut = last.last(where: { row in sshCuts.contains { row.contains($0) } }) {
            return ("ssh", LoadingFailure(title: L("The connection to the server broke"), detail: cut.trimmingCharacters(in: .whitespaces)))
        }
        // A shell at its prompt: whatever ran there had ended before.
        if isPrompt(seen[end - 1]) { return nil }
        let bottom = Array(seen.suffix(40))
        if ClaudeScreen.bottom(bottom) != .none { return ("Claude", .lost("Claude")) }
        if CodexScreen.bottom(bottom) != .none { return ("Codex", .lost("Codex")) }
        if AgyScreen.bottom(bottom) != .none { return ("Gemini", .lost("Gemini")) }
        return nil
    }

    /// "sam@Studio ~ % ", "root@a server:/srv# ": zsh's and bash's own forms.
    static func isPrompt(_ row: String) -> Bool {
        let t = row.trimmingCharacters(in: .whitespaces)
        guard let at = t.firstIndex(of: "@"), at != t.startIndex, let end = t.last, "%$#".contains(end) else { return false }
        return t[..<at].allSatisfy { !$0.isWhitespace }
    }
}

// MARK: - When it is ready

/// Looks at a waking terminal ten times a second and says which step it is
/// at; nil once the program is up, gone, asks something or takes too long:
/// then the person sees the terminal itself.
final class LoadingWatch {
    static let tick: TimeInterval = 0.1
    /// The shell never got to the program, or the program never drew its screen.
    static let openLimit: TimeInterval = 15
    static let limit: TimeInterval = 30
    /// Qeepl answers Claude's trust question itself in about two seconds; one that stays is the person's.
    static let dialogLimit: TimeInterval = 4
    /// A server says when it is ready only by going quiet (a shell, a password question).
    static let quiet: TimeInterval = 0.7
    /// After a failure the card stays; this long a late start still takes it away.
    static let afterFailure: TimeInterval = 300

    let program: String
    private let started: Date
    private let running: () -> Bool
    private let output: () -> UInt64
    private let screen: () -> String
    private let frozen: () -> Bool
    private let gone: () -> Bool
    private let report: (LoadingMoment?) -> Void
    /// How many times longer than usual it waits: a busy Mac starts
    /// everything late (0.4.503, `MacLoad`).
    private let patience: () -> Double
    private var failedAt: Date?
    private var failedOutput: UInt64 = 0
    private var runningSince: Date?
    private var checkedAt = Date.distantPast
    private var base: UInt64 = 0
    private var seenOutput: UInt64 = 0
    private var outputAt = Date.distantPast
    private var dialogAt: Date?
    private var timer: Timer?
    private(set) var finished = false

    init(program: String, now: Date = Date(), timer: Bool = true, running: @escaping () -> Bool, output: @escaping () -> UInt64,
         screen: @escaping () -> String, frozen: @escaping () -> Bool, gone: @escaping () -> Bool = { false },
         patience: @escaping () -> Double = { MacLoad.patience(perCore: MacLoad.nowPerCore) },
         report: @escaping (LoadingMoment?) -> Void) {
        self.program = program
        started = now
        self.running = running
        self.output = output
        self.screen = screen
        self.frozen = frozen
        self.gone = gone
        self.patience = patience
        self.report = report
        guard timer else { return }
        let t = Timer(timeInterval: Self.tick, repeats: true) { [weak self] _ in self?.look() }
        RunLoop.main.add(t, forMode: .common)
        self.timer = t
    }

    deinit { timer?.invalidate() }

    /// The cover goes; with a failure it turns into the card instead and
    /// the watch looks on for a late start.
    func stop(_ why: String? = nil, failure: LoadingFailure? = nil, now: Date = Date()) {
        guard !finished else { return }
        if let why { Log.info("window", "loading screen: \(program) \(why) after \(String(format: "%.1f", now.timeIntervalSince(started))) s") }
        if let failure, failedAt == nil {
            failedAt = now
            failedOutput = output()
            report(LoadingMoment(step: 2, program: program, failure: failure))
            return
        }
        finish()
        report(nil)
    }

    /// Stops looking and says nothing: someone else put up the card.
    func cancel() { finish() }

    private func finish() {
        finished = true
        timer?.invalidate()
        timer = nil
    }

    func look(now: Date = Date()) {
        guard !finished else { return }
        if let failedAt { return lookAfterFailure(now: now, since: failedAt) }
        guard !frozen() else { return stop() }
        let age = now.timeIntervalSince(started), out = output()
        guard let since = runningSince else {
            // No card: a slow shell is no failure, and Close window was the
            // wrong answer to it (23.12 on a busy Air every waking terminal
            // offered it, Claude came up two minutes later). The terminal
            // shows what its shell did.
            if age > Self.openLimit * patience() { return stop("did not start", now: now) }
            if running() {
                runningSince = now
                checkedAt = now
                base = out
                seenOutput = out
                report(LoadingMoment(step: 1, program: program))
            } else {
                report(LoadingMoment(step: 0, program: program))
            }
            return
        }
        if age > Self.limit * patience() {
            return stop("is still not up", failure: LoadingFailure.notUp(program, seconds: Int(Self.limit * patience())), now: now)
        }
        if now.timeIntervalSince(checkedAt) >= 1 {
            checkedAt = now
            if !running() {
                return stop("ended", failure: gone() ? .conversationGone(program) : .ended(program, screen: screen()), now: now)
            }
        }
        // The screen is read only when something was printed.
        if out != seenOutput {
            seenOutput = out
            outputAt = now
            let text = screen()
            if RestoreTrust.claudeIsUp(text) || (program != "Claude" && RestoreTrust.codexIsUp(text)) { return stop("is up") }
            // A question Qeepl does not answer: the person's at once.
            if RestoreTrust.isQuestion(text) { return stop("asks") }
            dialogAt = RestoreTrust.isDialog(RestoreTrust.fresh(text)) ? dialogAt ?? now : nil
        }
        if let at = dialogAt, now.timeIntervalSince(at) > Self.dialogLimit { return stop("asks") }
        if program == "ssh", out > base, now.timeIntervalSince(outputAt) > Self.quiet { return stop("is up") }
        report(LoadingMoment(step: out > base || now.timeIntervalSince(since) > 3 ? 2 : 1, program: program))
    }

    /// The card stays until the person acts, or the program comes up after
    /// all (a slow start, an ssh that connects on its own).
    private func lookAfterFailure(now: Date, since: Date) {
        guard !frozen(), now.timeIntervalSince(since) < Self.afterFailure else { return finish() }
        let out = output()
        if out != seenOutput {
            seenOutput = out
            outputAt = now
            let text = screen()
            if RestoreTrust.claudeIsUp(text) || (program != "Claude" && RestoreTrust.codexIsUp(text)) { return stop("is up after all", now: now) }
        }
        if program == "ssh", out > failedOutput, now.timeIntervalSince(outputAt) > Self.quiet, running() { stop("is up after all", now: now) }
    }
}

// MARK: - Drawing

/// The colors of a loading screen: the theme's own, on the terminal's ground.
struct LoadingInk {
    let light: Bool
    let ground, ink, quiet, line, green, red: NSColor
    /// The colors of the three steps.
    let steps: [NSColor]

    init(light: Bool, ground: NSColor? = nil) {
        let look = TerminalLook.of(light: light)
        self.light = light
        self.ground = ground ?? look.background
        ink = look.foreground
        quiet = look.foreground.withAlphaComponent(0.62)
        line = look.foreground.withAlphaComponent(0.2)
        green = light ? Palette.success.light : Palette.success.dark
        red = light ? Palette.error.light : Palette.error.dark
        let primary = Palette.primary(light: light), action = Palette.action(light: light)
        steps = [Palette.secondary(light: light), primary, action == primary ? Palette.secondarySoft(light: light) : action]
    }
}

/// Characters drawn in batches: some thousand a frame, one by one far too slow.
private struct GlyphBrush {
    private static var fonts: [Int: CTFont] = [:]
    private static var glyphs: [Int: [Character: CGGlyph]] = [:]
    let font: CTFont
    private let key: Int
    private let lift: CGFloat
    private let half: CGFloat
    private var runs: [Int: (glyphs: [CGGlyph], at: [CGPoint])] = [:]
    private let height: CGFloat

    init(size: CGFloat, bold: Bool, height: CGFloat) {
        key = Int((size * 4).rounded()) * 2 + (bold ? 1 : 0)
        if Self.fonts.count > 60 { Self.fonts = [:]; Self.glyphs = [:] }
        let f = Self.fonts[key] ?? NSFont.monospacedSystemFont(ofSize: CGFloat(key / 2) / 4, weight: bold ? .bold : .medium) as CTFont
        Self.fonts[key] = f
        font = f
        lift = CTFontGetCapHeight(f) / 2
        half = CTFontGetSize(f) * 0.31
        self.height = height
    }

    /// A character with its middle at x, y (y down).
    mutating func add(_ c: Character, _ x: CGFloat, _ y: CGFloat, color: Int, alpha: CGFloat) {
        let level = Int((min(1, max(0, alpha)) * 12).rounded())
        guard level > 0 else { return }
        var glyph = Self.glyphs[key]?[c] ?? 0
        if glyph == 0 {
            var u = Array(String(c).utf16), g = [CGGlyph](repeating: 0, count: u.count)
            CTFontGetGlyphsForCharacters(font, &u, &g, u.count)
            glyph = g[0]
            Self.glyphs[key, default: [:]][c] = glyph
        }
        runs[color * 16 + level, default: ([], [])].glyphs.append(glyph)
        runs[color * 16 + level]!.at.append(CGPoint(x: x - half, y: height - y - lift))
    }

    func draw(_ g: CGContext, _ colors: [NSColor]) {
        g.saveGState()
        g.translateBy(x: 0, y: height)
        g.scaleBy(x: 1, y: -1)
        g.textMatrix = .identity
        for (key, run) in runs {
            g.setFillColor(colors[key / 16].withAlphaComponent(colors[key / 16].alphaComponent * CGFloat(key % 16) / 12).cgColor)
            CTFontDrawGlyphs(font, run.glyphs, run.at, run.glyphs.count, g)
        }
        g.restoreGState()
    }
}

/// The pictures themselves, y down, `s` from 0 to 3 through the steps.
enum LoadingArt {
    static func clamp(_ x: CGFloat, _ a: CGFloat = 0, _ b: CGFloat = 1) -> CGFloat { min(b, max(a, x)) }
    private static func smooth(_ a: CGFloat, _ b: CGFloat, _ x: CGFloat) -> CGFloat { let k = clamp((x - a) / (b - a)); return k * k * (3 - 2 * k) }
    private static func hash(_ x: Int, _ y: Int) -> CGFloat {
        let s = sin(Double(x) * 127.1 + Double(y) * 311.7) * 43758.5453
        return CGFloat(s - s.rounded(.down))
    }
    private static let ramp = Array(" .:-=+*#%@")

    /// A ball of characters; `turn` moves the light: pi is a new moon, 0 a full one.
    static func moon(_ g: CGContext, _ c: CGPoint, _ r: CGFloat, height: CGFloat, t: CGFloat, turn: CGFloat, cell: CGFloat? = nil,
                     dim: CGFloat = 1, red: CGFloat = 0, _ k: LoadingInk) {
        guard r > 4 else { return }
        let fs = cell ?? max(6, r / 11), cw = fs * 0.62, lx = sin(turn), lz = cos(turn)
        var brush = GlyphBrush(size: fs, bold: false, height: height)
        var y = -r
        while y <= r {
            var x = -r
            while x <= r {
                let d = x * x + y * y
                if d <= r * r {
                    let z = sqrt(r * r - d) / r, l = x / r * lx + z * lz
                    let crater = l > 0 ? sin((atan2(x / r, z) + t * 0.35) * 5) * sin(y / r * 6) * 0.14 : 0
                    let v = clamp(l * 0.95 + crater + 0.06)
                    brush.add(ramp[1 + Int(v * 8.99)], c.x + x, c.y + y, color: v > 0.6 ? 0 : 1, alpha: (0.22 + 0.14 * red + v * 0.78) * dim)
                }
                x += cw
            }
            y += fs
        }
        brush.draw(g, [k.ink, k.steps[0]].map { tint($0, red, k) })
    }

    /// A colour gone `f` of the way to the failure's red (0.4.505).
    static func tint(_ c: NSColor, _ f: CGFloat, _ k: LoadingInk) -> NSColor {
        guard f > 0, let a = c.usingColorSpace(.sRGB),
              let mixed = a.blended(withFraction: clamp(f), of: k.red.withAlphaComponent(a.alphaComponent)) else { return c }
        return mixed
    }

    private static func light(_ s: CGFloat) -> CGFloat { .pi * (1 - s / 3) + 0.12 }

    /// Squares of one color and strength filled together.
    private struct Squares {
        var runs: [Int: [CGRect]] = [:]
        mutating func add(_ r: CGRect, _ color: Int, _ alpha: CGFloat) {
            let level = Int((LoadingArt.clamp(alpha) * 12).rounded())
            if level > 0 { runs[color * 16 + level, default: []].append(r) }
        }
        func draw(_ g: CGContext, _ colors: [NSColor]) {
            for (key, rects) in runs {
                g.setFillColor(colors[key / 16].withAlphaComponent(CGFloat(key % 16) / 12).cgColor)
                g.fill(rects)
            }
        }
    }

    /// `fail` from 0 to 1: the ring stops breathing and goes red from its
    /// end back to its start, the moon dims (0.4.500).
    static func orbit(_ g: CGContext, _ box: CGRect, height: CGFloat, t: CGFloat, s: CGFloat, fail: CGFloat = 0, _ k: LoadingInk) {
        let r = min(box.width, box.height) / 2, c = CGPoint(x: box.midX, y: box.midY)
        moon(g, c, r * 0.66, height: height, t: t, turn: light(s), cell: max(5, r / 16), dim: 1 - 0.55 * fail, k)
        let fs = max(6, r * 0.1), ring = r - fs * 0.6
        var brush = GlyphBrush(size: fs, bold: true, height: height)
        for i in 0..<72 where i % 24 <= 21 {
            let arc = i / 24, f = CGFloat(i % 24) / 24, a = CGFloat(i) / 72 * 2 * .pi - .pi / 2 + .pi / 36
            let part = clamp(s - CGFloat(arc)), on = part > f, head = on && part < f + 0.06
            var glyph: Character = on ? (head ? "@" : "#") : "·", color = on ? arc : 3
            var alpha = on ? (head ? 1 : 0.75 + 0.25 * sin(t * 3 - CGFloat(i) * 0.4)) : 0.6
            if fail > 0 {
                if on { alpha = head ? 1 : 0.85 }
                if CGFloat(i) / 71 >= 1 - fail * 1.1 {
                    color = 4
                    if head { glyph = "×" }
                    if !on { alpha = 0.35 }
                }
            }
            brush.add(glyph, c.x + cos(a) * ring, c.y + sin(a) * ring, color: color, alpha: alpha)
        }
        brush.draw(g, k.steps + [k.quiet, k.red])
    }

    /// `fail` from 0 to 1: the lit squares go red one by one, dim and sink a little.
    static func pixelMoon(_ g: CGContext, _ box: CGRect, t: CGFloat, s: CGFloat, fail: CGFloat = 0, _ k: LoadingInk) {
        let n = 17, u = min(box.width, box.height) / CGFloat(n), gap = min(1, u * 0.12)
        var sq = Squares()
        for y in 0..<n {
            for x in 0..<n {
                let dx = CGFloat(x - 8), dy = CGFloat(y - 8)
                guard hypot(dx, dy) <= 8.4 else { continue }
                let order = (1 - (dy + 8) / 16) * 0.75 + hash(x, y) * 0.25, on = smooth(0, 0.07, s / 3 * 1.07 - order)
                let crater = hypot(dx + 3, dy + 2) < 2.1 || hypot(dx - 3.2, dy - 3) < 1.6 || hypot(dx - 2.4, dy + 4.4) < 1.2
                let r = CGRect(x: box.midX + (dx - 0.5) * u + gap, y: box.midY + (dy - 0.5) * u + gap, width: u - 2 * gap, height: u - 2 * gap)
                sq.add(r, 3, 0.16)
                if on > 0 {
                    let gone = fail > 0 ? smooth(0, 0.3, fail * 1.4 - hash(x + 5, y) * 0.4) : 0
                    sq.add(r.offsetBy(dx: 0, dy: (1 - on) * u * 5 + gone * u * (0.2 + 0.8 * hash(y, x + 9))), gone > 0.5 ? 4 : Int(hash(y + 3, x) * 3) % 3,
                           on * (crater ? 0.4 : 0.8 + 0.2 * sin(t * 2.4 + hash(y, x) * 25)) * (1 - 0.5 * gone))
                }
            }
        }
        sq.draw(g, k.steps + [k.ink, k.red])
    }

    /// Pixels up to `top` (a part of the height) from below.
    /// `fail` from 0 to 1: the sea goes red and calm (the caller lowers `top`).
    static func wave(_ g: CGContext, _ size: CGSize, t: CGFloat, top: CGFloat, fail: CGFloat = 0, _ k: LoadingInk) {
        let w = size.width, h = size.height, u = max(10, (min(w, h) / 28).rounded())
        var sq = Squares()
        for x in 0..<Int(ceil(w / u)) {
            let cx = CGFloat(x)
            let calm = 1 - 0.8 * fail
            let edge = h * (1 - top - calm * (0.035 * sin(cx * 0.32 + t * 1.7) + 0.025 * sin(cx * 0.13 - t * 1.1)))
            for y in max(0, Int(edge / u) - 3)..<max(1, Int(ceil(h / u))) {
                let d = (CGFloat(y) * u - edge) / u, r = hash(x, y)
                // A failed sea is a thin line, denser and stronger than its foam was.
                guard d > -3, r < clamp(0.25 + d * 0.2 + 0.4 * fail, 0.08, 1) else { continue }
                sq.add(CGRect(x: cx * u + 1, y: CGFloat(y) * u + 1, width: u - 2, height: u - 2), Int(hash(y, x) * 3) % 3,
                       clamp((0.25 + d * 0.11) * (1 + fail), 0.15, 0.9) * (0.7 + 0.3 * sin(t * 3 + r * 20)))
            }
        }
        sq.draw(g, k.steps.map { tint($0, fail, k) })
    }

    /// One column of light, strongest near its lower end; drawn stretched.
    private static var beams: [String: CGImage] = [:]
    private static func beam(_ color: NSColor) -> CGImage? {
        guard let c = color.usingColorSpace(.sRGB) else { return nil }
        let key = "\(c.redComponent) \(c.greenComponent) \(c.blueComponent)"
        if let b = beams[key] { return b }
        guard let space = CGColorSpace(name: CGColorSpace.sRGB),
              let g = CGContext(data: nil, width: 1, height: 128, bitsPerComponent: 8, bytesPerRow: 0, space: space,
                                bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue),
              let grad = CGGradient(colorsSpace: space, colors: [c.withAlphaComponent(0).cgColor, c.withAlphaComponent(0.4).cgColor,
                                                                 c.withAlphaComponent(0).cgColor] as CFArray, locations: [0, 0.8, 1]) else { return nil }
        g.drawLinearGradient(grad, start: .zero, end: CGPoint(x: 0, y: 128), options: [])
        if beams.count > 24 { beams = [:] }
        beams[key] = g.makeImage()
        return beams[key]
    }

    /// `on` lights the three colors one after another.
    /// `fail` from 0 to 1: the light goes red and dims.
    static func aurora(_ g: CGContext, _ size: CGSize, t: CGFloat, on: CGFloat, fail: CGFloat = 0, _ k: LoadingInk) {
        // Drawn small and stretched: the light is soft anyway, and at the
        // screen's own size a frame took 50 ms.
        let z = min(1, 320 / max(1, size.width)), w = (size.width * z).rounded(.up), h = (size.height * z).rounded(.up), st: CGFloat = 2
        guard w >= 1, h >= 1, let space = g.colorSpace.flatMap({ $0.model == .rgb ? $0 : nil }) ?? CGColorSpace(name: CGColorSpace.sRGB),
              let small = CGContext(data: nil, width: Int(w), height: Int(h), bitsPerComponent: 8, bytesPerRow: 0, space: space,
                                    bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else { return }
        small.setFillColor(k.ground.cgColor)
        small.fill([CGRect(x: 0, y: 0, width: w, height: h)])
        small.setBlendMode(k.light ? .multiply : .plusLighter)
        small.interpolationQuality = .low
        for (i, (color, b, f)) in [(k.green, 0.48, 1.0), (k.steps[0], 0.6, 1.6), (k.steps[1], 0.72, 2.3)].enumerated() {
            let lit = clamp(on - CGFloat(i)) * (1 - 0.55 * fail), n = CGFloat(i)
            guard lit > 0, let image = beam(tint(color, fail, k)) else { continue }
            var x: CGFloat = 0
            while x < w + st {
                let q = x / w, y = h * (b + 0.1 * sin(q * 4 * f + t * 0.6 + n * 2) + 0.05 * sin(q * 9 + t * 0.9 + n))
                let tall = h * (0.42 + 0.14 * sin(q * 13 * f - t * 1.2 + n))
                small.setAlpha((0.55 + 0.45 * sin(q * 31 + t * 1.7 + n * 3)) * 0.8 * lit)
                small.draw(image, in: CGRect(x: x, y: y - tall, width: st, height: tall + h * 0.08))
                x += st
            }
        }
        guard let picture = small.makeImage() else { return }
        g.saveGState()
        g.interpolationQuality = .low
        g.setBlendMode(.copy)
        g.draw(picture, in: CGRect(origin: .zero, size: size))
        g.restoreGState()
    }

    /// The same light in squares, over the upper `reach` of the height.
    static func pixelAurora(_ g: CGContext, _ size: CGSize, t: CGFloat, s: CGFloat, floor: CGFloat, fail: CGFloat = 0, _ k: LoadingInk) {
        let w = size.width, h = size.height, u = max(7, (min(w, h) / 34).rounded()), z = min(1, max(0.2, floor / h / 0.64))
        let bands: [(CGFloat, CGFloat)] = [(0.34 * z, 1), (0.46 * z, 1.6), (0.58 * z, 2.3)]
        let cols = Int(ceil(w / u)), rows = Int(ceil(floor / u))
        var sq = Squares()
        for x in 0..<cols {
            let q = CGFloat(x) / CGFloat(cols)
            let lights = bands.enumerated().map { i, b -> (CGFloat, CGFloat, CGFloat) in
                let n = CGFloat(i)
                return (b.0 + 0.08 * z * sin(q * 5 * b.1 + t * 0.6 + n * 2) + 0.04 * z * sin(q * 11 + t + n),
                        0.3 + 0.1 * sin(q * 13 * b.1 - t * 1.2 + n),
                        (0.6 + 0.4 * sin(q * 31 + t * 1.6 + n * 3)) * clamp(s + 0.5 - n))
            }
            for y in 0..<rows {
                let at = CGFloat(y) * u / h
                var best: CGFloat = 0, color = 0
                for (i, l) in lights.enumerated() where l.2 > 0 {
                    let d = (l.0 - at) / l.1
                    if d >= 0, d <= 1, (1 - d) * l.2 > best { best = (1 - d) * l.2; color = i }
                }
                if best > 0.06 + hash(x, y) * 0.16 {
                    sq.add(CGRect(x: CGFloat(x) * u + 1, y: CGFloat(y) * u + 1, width: u - 2, height: u - 2), color, best * 0.95 * (1 - 0.5 * fail))
                }
            }
        }
        sq.draw(g, [k.green, k.steps[0], k.steps[1]].map { tint($0, fail, k) })
    }

    /// A word as a grid of 0…1, one number a cell.
    private static var bits: [String: [CGFloat]] = [:]
    private static func bitmap(_ word: String, _ cols: Int, _ rows: Int) -> [CGFloat] {
        let key = "\(word) \(cols) \(rows)"
        if let b = bits[key] { return b }
        let sx = 4, sy = 7, w = cols * sx, h = rows * sy
        guard let g = CGContext(data: nil, width: w, height: h, bitsPerComponent: 8, bytesPerRow: w, space: CGColorSpaceCreateDeviceGray(),
                                bitmapInfo: CGImageAlphaInfo.none.rawValue) else { return [] }
        let attributed = NSAttributedString(string: word, attributes: [.font: NSFont.systemFont(ofSize: CGFloat(h) * 0.86, weight: .bold),
                                                                       .init(kCTForegroundColorFromContextAttributeName as String): true])
        let line = CTLineCreateWithAttributedString(attributed)
        let wide = CTLineGetTypographicBounds(line, nil, nil, nil)
        let fit = min(1, Double(w) * 0.98 / max(1, wide))
        g.setFillColor(gray: 1, alpha: 1)
        g.translateBy(x: (CGFloat(w) - CGFloat(wide * fit)) / 2, y: CGFloat(h) * 0.26)
        g.scaleBy(x: fit, y: 1)
        g.textPosition = .zero
        CTLineDraw(line, g)
        guard let data = g.data?.assumingMemoryBound(to: UInt8.self) else { return [] }
        var out = [CGFloat](repeating: 0, count: cols * rows)
        for r in 0..<rows {
            for c in 0..<cols {
                var a = 0
                for j in 0..<sy { for i in 0..<sx { a += Int(data[(r * sy + j) * g.bytesPerRow + c * sx + i]) } }
                out[r * cols + c] = CGFloat(a) / CGFloat(sx * sy * 255)
            }
        }
        if bits.count > 60 { bits = [:] }
        bits[key] = out
        return out
    }

    /// `fail` from 0 to 1: the word goes red from the left and a part of its
    /// letters crumbles down out of it.
    static func letters(_ g: CGContext, _ box: CGRect, height: CGFloat, words: [String], t: CGFloat, s: CGFloat, fail: CGFloat = 0, _ k: LoadingInk) {
        let fs = max(4, min(box.width / 56, box.height / 13)), cw = fs * 0.6
        let cols = Int(box.width / cw), rows = Int(box.height / fs), i = min(2, Int(s)), f = s - CGFloat(i)
        guard cols > 4, rows > 4, words.count == 3 else { return }
        let map = bitmap(words[i], cols, rows)
        guard map.count == cols * rows else { return }
        // Only the first moment of a step is noise; then the word stands.
        let noise = (1 - smooth(0, i == 0 ? 0.3 : 0.22, f)) * (1 - smooth(0, 0.15, fail)), frame = Int(t * 14)
        let ox = box.minX + (box.width - CGFloat(cols) * cw) / 2 + cw / 2, oy = box.minY + (box.height - CGFloat(rows) * fs) / 2 + fs / 2
        var brush = GlyphBrush(size: fs, bold: true, height: height)
        let solid = Array("#%@*")
        for y in 0..<rows {
            for x in 0..<cols {
                let r = hash(x, y), n = hash(x + frame, y), loose = r < noise
                guard loose ? n <= 0.2 : map[y * cols + x] >= 0.35 else { continue }
                let shine = 0.5 + 0.5 * sin(CGFloat(x) * 0.16 - t * 3 + CGFloat(y) * 0.25)
                let c = loose ? ramp[1 + Int(n * 44) % 9] : solid[Int(hash(x, y + Int(t * 2 + r * 5)) * 4) % 4]
                var color = loose ? 1 : shine > 0.82 ? 2 : 0, alpha = loose ? 0.5 : 0.55 + 0.45 * shine, drop: CGFloat = 0
                if fail > 0, !loose {
                    if smooth(0, 0.35, fail * 1.5 - CGFloat(x) / CGFloat(cols) * 0.5) > 0.5 { color = 3 }
                    if hash(x + 3, y + 11) < 0.55 { drop = smooth(0.2, 0.75, fail * 1.25 - hash(x, y + 7) * 0.45) }
                    alpha *= (1 - drop) * (1 - 0.3 * fail)
                }
                brush.add(c, ox + CGFloat(x) * cw, oy + CGFloat(y) * fs + drop * drop * box.height * 0.6, color: color, alpha: alpha)
            }
        }
        brush.draw(g, [k.ink, k.steps[0], k.steps[1], k.red])
    }

    /// The three marks and bars of the checklist, without words (Settings).
    static func checklist(_ g: CGContext, _ box: CGRect, t: CGFloat, s: CGFloat, _ k: LoadingInk) {
        let u = box.height / 7
        for i in 0..<3 {
            let y = box.midY + CGFloat(i - 1) * u * 1.7, x = box.minX + box.width * 0.28
            mark(g, CGPoint(x: x, y: y), u * 0.5, done: s >= CGFloat(i + 1), now: s >= CGFloat(i), t: t, k)
            g.setFillColor(k.ink.withAlphaComponent(s >= CGFloat(i + 1) ? 0.45 : s >= CGFloat(i) ? 1 : 0.3).cgColor)
            g.addPath(CGPath(roundedRect: CGRect(x: x + u, y: y - u * 0.2, width: box.width * [0.36, 0.28, 0.42][i], height: u * 0.4),
                             cornerWidth: u * 0.2, cornerHeight: u * 0.2, transform: nil))
            g.fillPath()
        }
    }

    /// A round mark: a quiet ring, a turning one, a green dot with a check.
    /// `failed`: a red dot with a cross, the step it stopped at.
    static func mark(_ g: CGContext, _ c: CGPoint, _ r: CGFloat, done: Bool, now: Bool, t: CGFloat, color: NSColor? = nil, check: Bool = true,
                     failed: Bool = false, _ k: LoadingInk) {
        g.saveGState()
        defer { g.restoreGState() }
        if failed {
            g.setFillColor(k.red.cgColor)
            g.fillEllipse(in: CGRect(x: c.x - r, y: c.y - r, width: 2 * r, height: 2 * r))
            guard check else { return }
            g.setStrokeColor(k.ground.cgColor)
            g.setLineWidth(r * 0.22)
            g.setLineCap(.round)
            let d = r * 0.36
            g.strokeLineSegments(between: [CGPoint(x: c.x - d, y: c.y - d), CGPoint(x: c.x + d, y: c.y + d),
                                           CGPoint(x: c.x - d, y: c.y + d), CGPoint(x: c.x + d, y: c.y - d)])
        } else if done {
            g.setFillColor((color ?? k.green).cgColor)
            g.fillEllipse(in: CGRect(x: c.x - r, y: c.y - r, width: 2 * r, height: 2 * r))
            guard check else { return }
            g.setStrokeColor(k.ground.cgColor)
            g.setLineWidth(r * 0.22)
            g.setLineCap(.round)
            g.setLineJoin(.round)
            g.addLines(between: [CGPoint(x: c.x - r * 0.42, y: c.y + r * 0.02), CGPoint(x: c.x - r * 0.1, y: c.y + r * 0.34), CGPoint(x: c.x + r * 0.44, y: c.y - r * 0.32)])
            g.strokePath()
        } else {
            g.setLineWidth(max(1.2, r * 0.22))
            g.setStrokeColor((now ? color ?? k.steps[1] : k.line).cgColor)
            g.addArc(center: c, radius: r * 0.88, startAngle: now ? t * 6 : 0, endAngle: now ? t * 6 + 4.4 : 2 * .pi, clockwise: false)
            g.strokePath()
        }
    }

    /// The cover falls apart into squares and shows the window under it.
    static func melt(_ g: CGContext, _ size: CGSize, _ q: CGFloat) {
        guard q > 0 else { return }
        let u = max(12, (min(size.width, size.height) / 26).rounded()), rows = Int(ceil(size.height / u))
        for y in 0..<rows {
            for x in 0..<Int(ceil(size.width / u)) where hash(x, y) * 0.6 + (1 - CGFloat(y) / CGFloat(rows)) * 0.4 < q {
                g.clear(CGRect(x: CGFloat(x) * u, y: CGFloat(y) * u, width: u + 0.5, height: u + 0.5))
            }
        }
    }

    /// A picture for the list in Settings, without words.
    static func thumb(_ style: LoadingScreen, _ g: CGContext, _ size: CGSize, t: CGFloat, s: CGFloat, _ k: LoadingInk) {
        // Drawn larger and scaled down, so it has the detail it has in a window.
        let z = max(1, (style == .pixelAurora ? 240 : 150) / size.height), w = size.width * z, h = size.height * z
        let full = CGSize(width: w, height: h), art = CGRect(x: 0, y: h * 0.1, width: w, height: h * 0.8)
        g.saveGState()
        g.scaleBy(x: 1 / z, y: 1 / z)
        switch style {
        case .orbit: orbit(g, art, height: h, t: t, s: s, k)
        case .pixelAurora: pixelAurora(g, full, t: t, s: s, floor: h * 0.74, k)
        case .bigLetters:
            letters(g, art.insetBy(dx: w * 0.05, dy: h * 0.12), height: h, words: LoadingMoment(step: 2, program: "Claude").words, t: t, s: s, k)
        case .pixelMoon: pixelMoon(g, art, t: t, s: s, k)
        case .northernLights: aurora(g, full, t: t, on: s + 0.35, k)
        case .moonPhases: moon(g, CGPoint(x: w / 2, y: h / 2), h * 0.39, height: h, t: t, turn: light(s), k)
        case .risingTide: wave(g, full, t: t, top: 0.1 + 0.17 * s, k)
        case .pixelWave: wave(g, full, t: t, top: 0.2 + 0.08 * s, k)
        case .moon: moon(g, CGPoint(x: w / 2, y: h / 2), h * 0.39, height: h, t: t, turn: t * 1.1, k)
        case .aurora: aurora(g, full, t: t, on: 3, k)
        case .checklist: checklist(g, CGRect(origin: .zero, size: full), t: t, s: s, k)
        }
        g.restoreGState()
    }

    static func phase(_ s: CGFloat) -> CGFloat { light(s) }
}

// MARK: - The clock

/// Moves every loading picture in sight. Frames come at 30 a second, and
/// rarer when drawing them takes more than a quarter of the time (many
/// windows waking at once after a restart).
@MainActor
final class LoadingClock {
    static let shared = LoadingClock()
    private struct Weak { weak var view: LoadingMover? }
    private var movers: [Weak] = []
    private var timer: Timer?
    private var spent: TimeInterval = 0
    private var last: TimeInterval = 0

    func add(_ v: LoadingMover) {
        if !movers.contains(where: { $0.view === v }) { movers.append(Weak(view: v)) }
        guard timer == nil else { return }
        spent = 0
        let t = Timer(timeInterval: 1.0 / 30, repeats: true) { [weak self] _ in MainActor.assumeIsolated { self?.tick() } }
        RunLoop.main.add(t, forMode: .common)
        timer = t
    }

    func drew(_ seconds: TimeInterval) { spent += seconds }

    private func tick() {
        let now = CACurrentMediaTime()
        guard now - last >= min(0.25, spent * 4) else { return }
        spent = 0
        last = now
        movers.removeAll { $0.view == nil || $0.view?.move(now) == false }
        if movers.isEmpty { timer?.invalidate(); timer = nil }
    }
}

@MainActor
protocol LoadingMover: NSView {
    /// The next frame; false when it needs no more.
    func move(_ now: TimeInterval) -> Bool
}

extension NSView {
    /// Something of it can be on the screen now.
    var loadingInSight: Bool {
        guard let window, window.occlusionState.contains(.visible), !isHiddenOrHasHiddenAncestor else { return false }
        return !visibleRect.isEmpty
    }
}

// MARK: - The cover

/// Lies over a terminal's content while its program comes up. It takes no
/// clicks and no keys: everything goes on to the terminal under it. When the
/// program cannot come up it becomes a card (0.4.500, B2 on the restore
/// board): the ring goes red, the words become the reason, and its one
/// button, Close window, is the only thing that takes a click.
final class LoadingView: NSView, LoadingMover {
    var moment: LoadingMoment {
        didSet {
            if moment.step != oldValue.step { stepAt = CACurrentMediaTime(); needsDisplay = true }
            if moment.failure != oldValue.failure, moment.failure != nil { failed(from: oldValue) }
        }
    }
    /// Close window on the card.
    var onClose: (() -> Void)?
    var light: () -> Bool = { false }
    /// What the person typed meanwhile; it reaches the program once it is up.
    private(set) var typed = ""
    private let style = LoadingScreen.current
    private let born = CACurrentMediaTime()
    private var stepAt = CACurrentMediaTime()
    private var movedAt = CACurrentMediaTime()
    private(set) var progress: CGFloat = 0
    private var leftAt: TimeInterval?
    /// How long it takes to go: the ring closes, then it fades.
    static let closing: TimeInterval = 0.12
    static let fading: TimeInterval = 0.28
    /// Where the words were drawn last (tests).
    private(set) var wordRects: [NSRect] = []
    private(set) var artRect: NSRect = .zero

    init(_ moment: LoadingMoment, frame: NSRect) {
        self.moment = moment
        super.init(frame: frame)
        wantsLayer = true
        layerContentsRedrawPolicy = .duringViewResize
        autoresizingMask = [.width, .height]
        setAccessibilityElement(true)
        setAccessibilityRole(.progressIndicator)
        LoadingClock.shared.add(self)
        if moment.failure != nil { failed(from: nil) }
    }
    required init?(coder: NSCoder) { fatalError("not used") }

    override var isFlipped: Bool { true }
    override var isOpaque: Bool { false }
    /// Only the card's button takes a click.
    override func hitTest(_ point: NSPoint) -> NSView? {
        guard let pill = closePill, !leaving, pill.alphaValue > 0.5 else { return nil }
        return pill.frame.contains(convert(point, from: superview)) ? pill : nil
    }
    override func accessibilityLabel() -> String? { moment.failure?.title ?? moment.lines[moment.step] }
    override func setFrameSize(_ newSize: NSSize) {
        super.setFrameSize(newSize)
        needsDisplay = true
        if let failAt { placePill(CACurrentMediaTime() - failAt) }
    }

    var leaving: Bool { leftAt != nil }

    /// The program is up: closes what is open and goes.
    func leave() {
        guard leftAt == nil else { return }
        leftAt = CACurrentMediaTime()
        LoadingClock.shared.add(self)
    }

    func type(_ data: ArraySlice<UInt8>) {
        // A server may ask for a password: nothing typed there is shown.
        guard !moment.isSSH else { return }
        if TerminalPane.isErasing(data) { typed = String(typed.dropLast(data.count)) }
        else if data.elementsEqual([0x0D]) { typed = "" }
        else if let s = String(bytes: data, encoding: .utf8), !s.isEmpty, s.unicodeScalars.allSatisfy({ $0.value >= 32 && $0.value != 127 }) { typed += s }
        else { return }
        needsDisplay = true
    }

    /// For tests and pictures: this far, not moving.
    func freeze(_ s: CGFloat) { progress = s; needsDisplay = true }

    func move(_ now: TimeInterval) -> Bool {
        guard superview != nil else { return false }
        if failAt != nil, !leaving {
            movedAt = now
            let after = failTime(now)
            placePill(after)
            if loadingInSight { needsDisplay = true }
            return after < Self.failSettles
        }
        let dt = min(0.2, now - movedAt)
        movedAt = now
        let within = [0.6, 1.6, 3][moment.step], gone = now - stepAt
        let goal = leaving ? 3 : CGFloat(moment.step) + CGFloat(1 - exp(-gone / within)) * 0.92
        progress += (goal - progress) * CGFloat(min(1, dt * (leaving ? 22 : 7)))
        if let leftAt, now - leftAt >= Self.closing + Self.fading {
            enclosingCanvasWindow?.markPictureStale()
            removeFromSuperview()
            return false
        }
        if leaving, failAt != nil || !style.melts || SettingsPanel.reduceMotion { alphaValue = 1 - exit }
        if loadingInSight, !SettingsPanel.reduceMotion || leaving { needsDisplay = true }
        return true
    }

    private var exit: CGFloat { leftAt.map { LoadingArt.clamp(CGFloat((CACurrentMediaTime() - $0 - Self.closing) / Self.fading)) } ?? 0 }

    // MARK: The card (0.4.500)

    private var failAt: TimeInterval?
    /// Where the picture stood when it failed, how far the ring was, the
    /// moment of its moon, and the words it said then.
    private var failFrom: NSRect = .zero
    private var failS: CGFloat = 0
    private var failT: CGFloat = 0
    private var failWords: (line: String, under: String, at: NSRect)?
    private(set) var closePill: AskPill?
    /// From the failure to the reason's first letters: the step's words go out first.
    private var failLead: TimeInterval = 0.35
    /// Where the button stands under the reason in a picture of its own (0.4.505).
    private var pillSpot: (x: CGFloat, y: CGFloat, centered: Bool)?
    var failed: Bool { failAt != nil }
    /// The card is still once this much has passed.
    static let failSettles: TimeInterval = 2.4

    private func failTime(_ now: TimeInterval) -> TimeInterval { SettingsPanel.reduceMotion ? 9 : now - (failAt ?? now) }

    private func failed(from old: LoadingMoment?) {
        guard failAt == nil else { needsDisplay = true; return }
        let now = CACurrentMediaTime()
        failAt = now
        failS = old == nil ? 3 : progress
        failT = CGFloat(now - born)
        failLead = old == nil ? 0 : 0.35
        // Every picture fails where it stands, in its own way (0.4.505: the
        // others gave way to the orbit's ring).
        if old != nil, style != .orbit, artRect != bounds { failFrom = artRect }
        if old != nil, style == .orbit, artRect != bounds {
            failFrom = artRect
            if !wordRects.isEmpty, let old {
                failWords = (old.lines[old.step], typed.isEmpty ? L("Step %d of 3", old.step + 1) : "❯ " + typed.suffix(60),
                             wordRects.dropFirst().reduce(wordRects[0]) { $0.union($1) })
            }
        }
        setAccessibilityRole(.group)
        LoadingClock.shared.add(self)
        needsDisplay = true
    }

    private static func ease(_ x: TimeInterval) -> CGFloat { let k = LoadingArt.clamp(CGFloat(x)); return 1 - pow(1 - k, 3) }

    /// The ring, the words and the button `after` seconds into the card: the
    /// ring goes red where it stood, then shrinks to the middle over the words.
    private func failPlace(_ after: TimeInterval) -> (art: NSRect, words: CGFloat, pill: CGFloat) {
        let w = bounds.width, h = bounds.height, gap = LoadingArt.clamp(h * 0.04, 8, 24)
        let full = failFrom.width > 0 ? failFrom.width : min(h * 0.58, w * 0.8, 380)
        let small = max(48, min(150, full, h - gap - 48 - 72 - 32))
        let shrink = Self.ease((after - 0.5) / 0.8), side = full + (small - full) * shrink
        let block = side + gap + 48 + 72 * shrink
        let to = NSPoint(x: (w - side) / 2, y: (h - block) / 2)
        let from = failFrom.width > 0 ? failFrom.origin : NSPoint(x: (w - full) / 2, y: (h - full - gap - 48) / 2)
        let art = NSRect(x: from.x + (to.x - from.x) * shrink, y: from.y + (to.y - from.y) * shrink, width: side, height: side)
        return (art, art.maxY + gap, art.maxY + gap + 60)
    }

    /// The button comes after the words, rising a little. It is made on the
    /// first frame: the cover learns its terminal's colours after it is made.
    private func placePill(_ after: TimeInterval) {
        if closePill == nil, failAt != nil {
            let pill = AskPill(option: AskCard.Option(number: 0, label: L("Close window"), danger: true), light: light())
            pill.setFrameSize(NSSize(width: pill.preferredWidth, height: AskPill.height))
            pill.alphaValue = 0
            pill.onClick = { [weak self] in self?.onClose?() }
            addSubview(pill)
            closePill = pill
        }
        guard let pill = closePill else { return }
        let show = Self.ease((after - 1.3) / 0.3)
        var x: CGFloat, y: CGFloat
        if style != .orbit, let spot = pillSpot {
            x = spot.centered ? spot.x - pill.frame.width / 2 : spot.x
            y = spot.y
        } else {
            let place = failPlace(after)
            x = place.art.midX - pill.frame.width / 2
            y = place.pill
        }
        x = min(max(16, x), max(16, bounds.width - 16 - pill.frame.width))
        pill.setFrameOrigin(NSPoint(x: round(x), y: round(y + 8 * (1 - show))))
        pill.alphaValue = show
    }

    private static let scrambleGlyphs = Array("アイウエオカキクケコサシスセソ#%@*+=")

    /// The letters settle left to right out of noise.
    private static func scramble(_ text: String, _ p: CGFloat) -> String {
        let letters = Array(text)
        return String(letters.enumerated().map { i, ch in
            p > CGFloat(i) / CGFloat(max(1, letters.count)) + 0.08 || ch == " " ? ch : scrambleGlyphs.randomElement()!
        })
    }

    private func drawCard(_ g: CGContext, now: TimeInterval, _ k: LoadingInk, title: NSFont, sub: NSFont) {
        guard let failure = moment.failure else { return }
        let after = failTime(now), place = failPlace(after), w = bounds.width
        artRect = place.art
        LoadingArt.orbit(g, place.art, height: bounds.height, t: failT, s: failS, fail: Self.ease(after / 1.1), k)
        let most = w - 32
        func center(_ words: [Word], y: CGFloat) {
            var y = y
            for word in words {
                y += word.gap
                let x = min(max(16, place.art.midX - word.size.width / 2), max(16, w - 16 - word.size.width))
                let r = NSRect(x: x, y: y, width: word.size.width, height: word.size.height)
                word.text.draw(with: r, options: [.usesLineFragmentOrigin, .truncatesLastVisibleLine])
                wordRects.append(r)
                y += word.size.height
            }
        }
        if after <= 0.35, let old = failWords {
            // The step it stopped at goes out where it stood.
            let fade = 1 - CGFloat(after / 0.35)
            let words = [word(old.line, title, k.ink.withAlphaComponent(fade), most: most),
                         word(old.under, sub, k.quiet.withAlphaComponent(k.quiet.alphaComponent * fade), gap: 4, most: most)]
            put(words, x: old.at.minX, y: old.at.minY, centered: old.at.width, g, t: failT, k)
        } else if after > 0.35 || failWords == nil {
            let p = LoadingArt.clamp(CGFloat((after - 0.35) / 0.9))
            var words = [word(p >= 1 ? failure.title : Self.scramble(failure.title, p), title, k.ink, most: most)]
            if p > 0.6, !failure.detail.isEmpty {
                let a = LoadingArt.clamp((p - 0.6) / 0.3)
                words.append(word(failure.detail, sub, k.quiet.withAlphaComponent(k.quiet.alphaComponent * a), gap: 4, most: most))
            }
            center(words, y: place.words - 4)
        }
    }

    // MARK: Words

    private enum Mark { case none, round, square, letter, check }
    private struct Word {
        let text: NSAttributedString
        let size: NSSize
        var mark: Mark = .none
        var index = 0
        /// Room over it.
        var gap: CGFloat = 0
        var indent: CGFloat = 0
    }

    private func word(_ s: String, _ font: NSFont, _ color: NSColor, gap: CGFloat = 0, most: CGFloat, glow: NSColor? = nil) -> Word {
        let p = NSMutableParagraphStyle()
        p.lineBreakMode = .byTruncatingTail
        var a: [NSAttributedString.Key: Any] = [.font: font, .foregroundColor: color, .paragraphStyle: p]
        if let glow {
            let shadow = NSShadow()
            shadow.shadowColor = glow
            shadow.shadowBlurRadius = 6
            shadow.shadowOffset = .zero
            a[.shadow] = shadow
        }
        let t = NSAttributedString(string: s, attributes: a), z = t.size()
        return Word(text: t, size: NSSize(width: min(most, ceil(z.width) + 1), height: ceil(z.height)), gap: gap)
    }

    private func height(_ words: [Word]) -> CGFloat { words.reduce(0) { $0 + $1.gap + $1.size.height } - (words.first?.gap ?? 0) }
    private func width(_ words: [Word]) -> CGFloat { words.map { $0.size.width + $0.indent }.max() ?? 0 }

    private func put(_ words: [Word], x: CGFloat, y: CGFloat, centered: CGFloat? = nil, _ g: CGContext, t: CGFloat, _ k: LoadingInk) {
        var y = y - (words.first?.gap ?? 0)
        for w in words {
            y += w.gap
            let left = centered.map { x + ($0 - w.size.width) / 2 } ?? x + w.indent
            let r = NSRect(x: left, y: y, width: w.size.width, height: w.size.height)
            w.text.draw(with: r, options: [.usesLineFragmentOrigin, .truncatesLastVisibleLine])
            wordRects.append(r)
            if w.mark != .none { drawMark(w, CGPoint(x: x, y: r.midY), g, t, k) }
            y += w.size.height
        }
    }

    private func drawMark(_ w: Word, _ at: CGPoint, _ g: CGContext, _ t: CGFloat, _ k: LoadingInk) {
        let done = progress >= CGFloat(w.index) + 0.99 && moment.step > w.index || leaving, now = !done && moment.step == w.index
        // The step it stopped at gets a red mark.
        let broke = failed && now
        switch w.mark {
        case .none: break
        case .round: LoadingArt.mark(g, CGPoint(x: at.x + 7, y: at.y), 7, done: done, now: now, t: t, color: [k.green, k.steps[0], k.steps[1]][w.index],
                                     check: broke, failed: broke, k)
        case .check: LoadingArt.mark(g, CGPoint(x: at.x + 8, y: at.y), 8, done: done, now: now, t: t, failed: broke, k)
        case .square:
            let r = CGRect(x: at.x, y: at.y - 7, width: 14, height: 14)
            let color = broke ? k.red : done ? k.green : now ? k.steps[1].withAlphaComponent(0.6 + 0.4 * sin(t * 6)) : k.line
            g.addPath(CGPath(roundedRect: r, cornerWidth: 3, cornerHeight: 3, transform: nil))
            g.setFillColor(color.cgColor)
            g.fillPath()
        case .letter:
            let s = broke ? "×" : done ? "#" : now ? ["|", "/", "-", "\\"][Int(t * 7) % 4] : "·"
            let a = NSAttributedString(string: s, attributes: [.font: NSFont.monospacedSystemFont(ofSize: 14, weight: .semibold),
                                                               .foregroundColor: broke ? k.red : done ? k.steps[0] : now ? k.steps[1] : k.quiet])
            let z = a.size()
            a.draw(at: NSPoint(x: at.x + 2, y: at.y - z.height / 2))
        }
    }

    /// Three bars, one a step.
    private func bars(_ g: CGContext, x: CGFloat, y: CGFloat, width: CGFloat, _ k: LoadingInk) {
        let w = (width - 12) / 3
        for i in 0..<3 {
            let r = CGRect(x: x + CGFloat(i) * (w + 6), y: y, width: w, height: 6)
            g.setFillColor(k.line.cgColor)
            g.fill([r])
            g.setFillColor(k.steps[1].cgColor)
            g.fill([CGRect(x: r.minX, y: y, width: w * LoadingArt.clamp(progress - CGFloat(i)), height: 6)])
        }
        wordRects.append(NSRect(x: x, y: y, width: width, height: 6))
    }

    // MARK: Drawing

    override func draw(_ dirtyRect: NSRect) {
        guard let g = NSGraphicsContext.current?.cgContext, bounds.width > 20, bounds.height > 20 else { return }
        let from = CACurrentMediaTime()
        defer { LoadingClock.shared.drew(CACurrentMediaTime() - from) }
        let k = LoadingInk(light: light()), size = bounds.size, w = size.width, h = size.height
        // A failed picture slows to a stop as it goes red (`fail` 0 to 1).
        let after = failed ? failTime(from) : 0, fail: CGFloat = failed ? Self.ease(after / 1.1) : 0
        let t = failed ? failT + 0.8 * Self.ease(after / 1.4) : SettingsPanel.reduceMotion ? 2 : CGFloat(from - born)
        let s = progress, q = exit
        wordRects = []
        artRect = bounds
        g.clear(bounds)
        g.setFillColor(k.ground.cgColor)
        g.fill([bounds])
        let least = min(w, h), c = LoadingArt.clamp
        let pad: CGFloat = 16, most = w - 2 * pad
        func font(_ a: CGFloat, _ part: CGFloat, _ b: CGFloat, _ weight: NSFont.Weight) -> NSFont { .systemFont(ofSize: c(least * part, a, b), weight: weight) }
        let titleFont = font(17, 0.042, 24, .bold), subFont = font(13, 0.03, 16, .regular), listFont = font(14, 0.034, 18, .regular)
        let line = moment.lines[moment.step]

        if failed, style == .orbit {
            drawCard(g, now: from, k, title: font(17, 0.042, 22, .bold), sub: subFont)
            return
        }
        // The card in the picture's own place (0.4.505): its words go out,
        // the reason settles where the heading was, the button comes under it.
        let failure = moment.failure
        let going: CGFloat = failed ? LoadingArt.clamp(1 - CGFloat(after / max(0.01, failLead))) : 1
        let telling = failure != nil && after >= failLead
        let p = telling ? LoadingArt.clamp(CGFloat((after - failLead) / 0.9)) : 0
        let grow = failed ? Self.ease((after - 0.9) / 0.5) : 0
        let button = AskPill.height + 16, pillRoom = button * grow, keep: CGFloat = failed ? button : 0
        var spot: (x: CGFloat, y: CGFloat, centered: Bool)?
        func fade(_ color: NSColor) -> NSColor { going < 1 ? color.withAlphaComponent(color.alphaComponent * going) : color }
        /// The reason, in the room its own letters take while they settle.
        func reason(_ font: NSFont, most: CGFloat, glow: NSColor?) -> Word {
            let final = word(failure?.title ?? "", font, k.ink, most: most, glow: glow)
            guard p < 1, let failure else { return final }
            return Word(text: word(Self.scramble(failure.title, p), font, k.ink, most: most, glow: glow).text, size: final.size)
        }
        func heading(_ text: String, _ font: NSFont, most: CGFloat, glow: NSColor? = nil) -> Word {
            telling ? reason(font, most: most, glow: glow) : word(text, font, fade(k.ink), most: most, glow: glow)
        }
        func under(_ most: CGFloat, color: NSColor, glow: NSColor? = nil) -> Word {
            if telling {
                let a = LoadingArt.clamp((p - 0.6) / 0.3), detail = failure?.detail ?? ""
                return word(detail.isEmpty ? " " : detail, subFont, k.quiet.withAlphaComponent(k.quiet.alphaComponent * a), gap: 4, most: most, glow: glow)
            }
            return typed.isEmpty ? word(L("Step %d of 3", moment.step + 1), subFont, fade(color), gap: 4, most: most, glow: glow)
                : word("❯ " + typed.suffix(60), .monospacedSystemFont(ofSize: subFont.pointSize - 1, weight: .regular), fade(k.ink), gap: 4, most: most, glow: glow)
        }
        func list(_ mark: Mark, most: CGFloat, glow: NSColor? = nil) -> [Word] {
            let indent: CGFloat = mark == .check ? 28 : 24
            return moment.lines.enumerated().map { i, text in
                let now = i == moment.step
                var r = word(text, now ? .systemFont(ofSize: listFont.pointSize, weight: .medium) : listFont, now || glow != nil ? k.ink : k.quiet,
                             gap: i == 0 ? c(h * 0.035, 8, 20) : c(h * 0.02, 4, 14), most: most - indent, glow: glow)
                r.mark = mark; r.index = i; r.indent = indent
                return r
            }
        }
        /// The heading, the step and the list, as much as the height takes.
        func story(_ mark: Mark, most: CGFloat, room: CGFloat, glow: NSColor? = nil) -> [Word] {
            let head = heading(L("Waking up"), titleFont, most: most, glow: glow), step = under(most, color: glow == nil ? k.quiet : k.ink, glow: glow)
            let rows = list(mark, most: most, glow: glow), all = [head, step] + rows
            if height(all) <= room { return all }
            return typed.isEmpty || failed ? [head] + rows : [step] + rows
        }
        func centered(_ words: [Word], in r: NSRect) {
            let y = r.minY + (r.height - height(words) - pillRoom) / 2
            put(words, x: r.minX, y: y, centered: r.width, g, t: t, k)
            spot = (r.midX, y + height(words) + 16, true)
        }
        func block(_ words: [Word], in r: NSRect) {
            let x = r.minX + (r.width - width(words)) / 2, y = r.minY + (r.height - height(words) - pillRoom) / 2
            put(words, x: x, y: y, g, t: t, k)
            spot = (x, y + height(words) + 16, false)
        }
        /// The moon a failure darkens to a thin red crescent (0.4.505).
        func moon(_ side: CGFloat, turn: CGFloat) {
            var turn = turn
            if failed {
                let from = turn.truncatingRemainder(dividingBy: 2 * .pi), to: CGFloat = .pi - 0.95
                turn = from + (to - from) * fail
            }
            LoadingArt.moon(g, CGPoint(x: artRect.midX, y: artRect.midY), side * 0.49, height: h, t: t, turn: turn, dim: 1 - 0.15 * fail, red: 0.9 * fail, k)
        }
        /// The sea a failure takes back to a thin red line.
        func sea() {
            let top = 0.1 + 0.2 * s / 3
            LoadingArt.wave(g, size, t: t, top: top + (0.06 - top) * fail, fail: fail, k)
        }
        func faded(_ draw: () -> Void) {
            guard going > 0 else { return }
            g.saveGState()
            g.setAlpha(going)
            draw()
            g.restoreGState()
        }

        switch style {
        case .orbit, .moon:
            let beside = w > 420 && h <= 330
            let side = min(h * (style == .orbit ? 0.58 : 0.5), w * 0.8, 380), most = beside ? w - side - 72 : most
            let words = [heading(style == .orbit ? line : L("Waking up"), titleFont, most: most), under(most, color: k.quiet)]
            if beside {
                // The longest step holds the place, so the picture does not jump from step to step.
                let wide = min(most, max(width(words), moment.lines.map { word($0, titleFont, k.ink, most: most).size.width }.max() ?? 0))
                var x = (w - side - 40 - wide) / 2
                if failed, failFrom.width == side { x = failFrom.minX }
                artRect = NSRect(x: x, y: (h - side) / 2, width: side, height: side)
                let y = (h - height(words) - pillRoom) / 2
                put(words, x: x + side + 40, y: y, g, t: t, k)
                spot = (x + side + 40, y + height(words) + 16, false)
            } else {
                let gap = c(h * 0.04, 8, 24), y = (h - side - gap - height(words) - pillRoom) / 2
                artRect = NSRect(x: (w - side) / 2, y: y, width: side, height: side)
                put(words, x: pad, y: y + side + gap, centered: most, g, t: t, k)
                spot = (w / 2, y + side + gap + height(words) + 16, true)
            }
            if style == .orbit { LoadingArt.orbit(g, artRect, height: h, t: t, s: s, k) }
            else { moon(side, turn: (failed ? failT : t) * 1.1) }
        case .pixelMoon, .moonPhases:
            let mark: Mark = style == .pixelMoon ? .square : .letter, tall = w / h <= 1.11 && h >= 320
            let side = tall ? min(h * 0.4, w * 0.62, 320) : w <= 420 ? min(h * 0.6, w * 0.26) : min(h * 0.62, w * 0.36, 320)
            let gap = tall ? c(h * 0.04, 8, 24) : c(w * 0.06, 14, 64)
            let words = story(mark, most: tall ? most : most - side - gap, room: (tall ? h - side - gap - 24 : h - 24) - keep)
            if tall {
                let y = (h - side - gap - height(words) - pillRoom) / 2, x = (w - width(words)) / 2
                artRect = NSRect(x: (w - side) / 2, y: y, width: side, height: side)
                put(words, x: x, y: y + side + gap, g, t: t, k)
                spot = (x, y + side + gap + height(words) + 16, false)
            } else {
                var x = (w - side - gap - width(words)) / 2
                if failed, failFrom.width == side { x = failFrom.minX }
                artRect = NSRect(x: x, y: (h - side) / 2, width: side, height: side)
                let y = (h - height(words) - pillRoom) / 2
                put(words, x: x + side + gap, y: y, g, t: t, k)
                spot = (x + side + gap, y + height(words) + 16, false)
            }
            if style == .pixelMoon { LoadingArt.pixelMoon(g, artRect, t: t, s: s, fail: fail, k) }
            else { moon(side, turn: LoadingArt.phase(s)) }
        case .northernLights, .aurora:
            LoadingArt.aurora(g, size, t: t, on: style == .aurora ? 3 : s + 0.35, fail: fail, k)
            if style == .northernLights {
                block(story(.round, most: most, room: h - 24 - keep, glow: k.ground), in: bounds)
            } else {
                var big = font(30, 0.13, 72, .bold)
                if telling, let failure {
                    // The reason is longer than "Waking up": it takes the width, not more.
                    let wide = word(failure.title, big, k.ink, most: .greatestFiniteMagnitude).size.width
                    if wide > most { big = .systemFont(ofSize: max(17, big.pointSize * most / wide), weight: .bold) }
                }
                centered([heading(L("Waking up"), big, most: most), under(most, color: k.ink)], in: bounds.insetBy(dx: pad, dy: 0))
            }
        case .risingTide:
            sea()
            if q == 0 { block(story(.square, most: most, room: h * 0.68 - 24 - keep), in: NSRect(x: 0, y: 0, width: w, height: h * (0.68 + 0.2 * fail))) }
        case .pixelWave:
            sea()
            if q == 0 {
                centered([heading(L("Waking up"), titleFont, most: most), under(most, color: k.quiet)], in: NSRect(x: pad, y: 0, width: most, height: h * (0.68 + 0.2 * fail)))
            }
        case .pixelAurora:
            let edge = c(least * 0.06, 16, 40)
            let words = [heading(line, font(22, 0.08, 44, .bold), most: w - 2 * edge), under(w - 2 * edge, color: k.quiet)]
            // Under the words: the bars, the button once it failed.
            let foot = 18 + (button - 18) * grow
            let y = h - edge - foot - height(words)
            LoadingArt.pixelAurora(g, size, t: t, s: s, floor: y - 8, fail: fail, k)
            if q == 0 {
                put(words, x: edge, y: y, g, t: t, k)
                spot = (edge, y + height(words) + 16, false)
                faded { bars(g, x: edge, y: h - edge - 6, width: min(w - 2 * edge, 420), k) }
            }
        case .bigLetters:
            let tall = min(h * 0.44, w * 0.24, 260), gap = c(h * 0.04, 8, 24)
            let words = [heading(line, titleFont, most: most), under(most, color: k.quiet)], wide = min(most, 420)
            let foot = 6 + (AskPill.height - 6) * grow
            let y = (h - tall - gap - height(words) - gap - foot) / 2, below = y + tall + gap + height(words) + gap
            artRect = NSRect(x: pad, y: y, width: most, height: tall)
            LoadingArt.letters(g, artRect, height: h, words: moment.words, t: t, s: s, fail: fail, k)
            put(words, x: pad, y: y + tall + gap, centered: most, g, t: t, k)
            spot = (w / 2, below, true)
            faded { bars(g, x: (w - wide) / 2, y: below, width: wide, k) }
        case .checklist:
            block(story(.check, most: most, room: h - 24 - keep), in: bounds)
        }
        if style.melts, !SettingsPanel.reduceMotion { LoadingArt.melt(g, size, q) }
        if failed, let spot, pillSpot.map({ $0.x != spot.x || $0.y != spot.y || $0.centered != spot.centered }) ?? true {
            pillSpot = spot
            // The button follows the words: moved after the drawing, not in it.
            DispatchQueue.main.async { [weak self] in
                guard let self, self.failed else { return }
                self.placePill(self.failTime(CACurrentMediaTime()))
            }
        }
    }
}

// MARK: - In Settings

/// A loading screen's picture in a row of Settings: the one in use and the
/// one under the pointer move, the others stand still.
final class LoadingThumb: NSView, LoadingMover {
    static let rowSize = NSSize(width: 64, height: 40)
    private let style: LoadingScreen
    private let chosen: Bool
    private let born = CACurrentMediaTime()
    private var wasLive = false

    init(_ style: LoadingScreen, chosen: Bool, size: NSSize = LoadingThumb.rowSize) {
        self.style = style
        self.chosen = chosen
        super.init(frame: NSRect(origin: .zero, size: size))
        LoadingClock.shared.add(self)
    }
    required init?(coder: NSCoder) { fatalError("not used") }
    override var isFlipped: Bool { true }
    override func hitTest(_ point: NSPoint) -> NSView? { nil }

    private var live: Bool {
        guard !SettingsPanel.reduceMotion, loadingInSight else { return false }
        return chosen || (superview as? SettingsRow)?.hovered == true
    }

    func move(_ now: TimeInterval) -> Bool {
        // Not on its page yet, or its page was drawn again.
        guard superview != nil || now - born < 2 else { return false }
        if live || wasLive { needsDisplay = true }
        wasLive = live
        return true
    }

    override func draw(_ dirtyRect: NSRect) {
        guard let g = NSGraphicsContext.current?.cgContext else { return }
        let from = CACurrentMediaTime()
        defer { LoadingClock.shared.drew(CACurrentMediaTime() - from) }
        let r = bounds.height > 30 ? 6.0 : 5.0, k = LoadingInk(light: false)
        g.saveGState()
        NSBezierPath(roundedRect: bounds, xRadius: r, yRadius: r).addClip()
        g.setFillColor(k.ground.cgColor)
        g.fill([bounds])
        let at = (from - born).truncatingRemainder(dividingBy: 6)
        // A still one is past its middle, where every picture has something to show.
        LoadingArt.thumb(style, g, bounds.size, t: live ? CGFloat(from - born) : style == .moon ? 0.5 : 3, s: live ? min(3, CGFloat(at) / 1.6) : 2.4, k)
        g.restoreGState()
        Palette.ink.withAlphaComponent(0.12).setStroke()
        NSBezierPath(roundedRect: bounds.insetBy(dx: 0.5, dy: 0.5), xRadius: r - 0.5, yRadius: r - 0.5).stroke()
    }
}

extension SettingsPanel {
    /// Settings > Animation: every loading screen, the check on the one in use.
    func loadingBlocks() -> [SettingsBlock] {
        [.section(nil, LoadingScreen.allCases.map { style in
            .loading(style, chosen: style == LoadingScreen.current) { [weak self] in
                QeeplSettings.loadingAnimation = style.rawValue
                self?.rebuildGround(pages: [.root, .loading])
            }
        })]
    }
}
