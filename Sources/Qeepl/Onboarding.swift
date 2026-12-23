import AppKit

/// A person's very first Qeepl (onboarding page: Blur, the plus
/// with its caption, rows in the subscription's color, joke 1 above the
/// window). Only on a fresh install, never on a Mac that already had a
/// canvas: the frosted background, the line above the first terminal, and
/// the first Claude asked at once "what is Qeepl?", answering from the qeepl
/// skill and offering to go through every feature.
enum Onboarding {
    static let pendingKey = "onboarding.pending"
    static let askedKey = "onboarding.askedClaude"
    static let hintKey = "onboarding.hintShown"

    /// Before the canvas loads: no saved canvas yet means a new person.
    static func prepareAtLaunch(defaults: UserDefaults = .standard,
                                directory: URL = SessionStore.directory) {
        let fresh = !FileManager.default.fileExists(atPath: directory.appendingPathComponent("profiles.json").path)
        guard fresh, defaults.object(forKey: pendingKey) == nil else { return }
        defaults.set(true, forKey: pendingKey)
        // Blur for a new person; a choice already made stays.
        if defaults.object(forKey: CanvasBackgroundAppearance.key) == nil {
            CanvasBackgroundAppearance.setLevel(1, defaults: defaults)
        }
        // The light at the edge towards a window that waits, on for a new
        // person (0.4.344); a Mac that already had Qeepl keeps its choice.
        if defaults.object(forKey: EdgeGlow.defaultsKey) == nil {
            defaults.set(true, forKey: EdgeGlow.defaultsKey)
        }
        Log.info("onboarding", "fresh install: first-run look on")
    }

    /// What the first Claude is asked by itself.
    static var question: String {
        "What is Qeepl? Tell me in short, then offer to walk me through all of its features."
    }

    /// The preset's command, with the first question for the first Claude
    /// of a new person (once).
    static func command(for preset: TerminalPreset, defaults: UserDefaults = .standard) -> String {
        guard defaults.bool(forKey: pendingKey), !defaults.bool(forKey: askedKey),
              let kind = Subscription.kind(of: preset.command), kind.isClaude else { return preset.command }
        defaults.set(true, forKey: askedKey)
        Log.info("onboarding", "first Claude asked what Qeepl is")
        return preset.command + " " + shellQuoted(question)
    }

    static func shellQuoted(_ s: String) -> String { "'" + s.replacingOccurrences(of: "'", with: "'\\''") + "'" }

    /// The two lines above the first terminal (joke 1).
    static var joke: (String, String) {
        ("There was supposed to be a manual here.", "But your Claude already knows all about Qeepl. Just ask it.")
    }
}

/// Which subscription a terminal preset runs, for its color in the picker
/// (the whole row in that color, black text). Claude orange,
/// Codex blue, Kimi grey, GLM pink (a Claude profile pointed at z.ai),
/// Gemini violet.
enum Subscription: Equatable {
    case claude, glm, codex, kimi, gemini

    var isClaude: Bool { self == .claude || self == .glm }

    var color: NSColor {
        switch self {
        case .claude: return Palette.claudeBrand
        case .glm: return Palette.glm
        case .codex: return Palette.codex
        case .kimi: return Palette.kimi
        case .gemini: return Palette.gemini
        }
    }

    /// From the command a preset types.
    static func kind(of command: String, settings: (String) -> [String: Any]? = Subscription.settings) -> Subscription? {
        let words = command.split(whereSeparator: { $0 == " " || $0 == ";" || $0 == "&" }).map(String.init)
        let program = words.first { !$0.contains("=") } ?? ""
        let name = (program as NSString).lastPathComponent.lowercased()
        switch name {
        case "codex": return .codex
        case "kimi": return .kimi
        // Antigravity CLI, Google's terminal agent since Gemini CLI retired (2026).
        case "gemini", "agy": return .gemini
        case "claude":
            let dir = words.first { $0.hasPrefix("CLAUDE_CONFIG_DIR=") }.map { String($0.dropFirst("CLAUDE_CONFIG_DIR=".count)) }
            let env = settings(dir ?? "~/.claude")?["env"] as? [String: Any]
            let base = (env?["ANTHROPIC_BASE_URL"] as? String ?? "").lowercased()
            return base.contains("z.ai") || base.contains("bigmodel") ? .glm : .claude
        default: return nil
        }
    }

    static func settings(_ dir: String) -> [String: Any]? {
        let path = ((dir as NSString).expandingTildeInPath as NSString).appendingPathComponent("settings.json")
        guard let data = FileManager.default.contents(atPath: path) else { return nil }
        return (try? JSONSerialization.jsonObject(with: data)) as? [String: Any]
    }
}

/// The joke above the first terminal: two quiet lines on the canvas, gone
/// when the person starts working (their own first prompt), opens a second
/// window or closes this one.
final class OnboardingHintView: NSView {
    weak var target: CanvasWindowView?
    private let title = NSTextField(labelWithString: "")
    private let subtitle = NSTextField(labelWithString: "")
    private var workingRuns = 0
    private var wasWorking = false
    private var timer: Timer?
    override var isFlipped: Bool { true }
    override func hitTest(_ point: NSPoint) -> NSView? { nil }

    init(lines: (String, String)) {
        super.init(frame: .zero)
        for (l, text, size) in [(title, lines.0, CGFloat(22)), (subtitle, lines.1, 17)] {
            l.stringValue = text
            l.font = .systemFont(ofSize: size, weight: l === title ? .medium : .regular)
            l.alignment = .center
            addSubview(l)
        }
        takeInk()
        alphaValue = 0
    }

    /// Light words with a shadow, dark ones without on a light ground.
    func takeInk() {
        for (l, alpha) in [(title, CGFloat(0.88)), (subtitle, 0.55)] {
            l.textColor = Wallpaper.ink.withAlphaComponent(alpha)
            let s = NSShadow()
            s.shadowColor = Palette.shade.withAlphaComponent(0.45)
            s.shadowBlurRadius = 10
            l.shadow = Wallpaper.isLight ? nil : s
        }
    }
    required init?(coder: NSCoder) { fatalError("not used") }

    /// Centered over the window, its bottom 24 pt above the window's top.
    func place() {
        guard let w = target else { return }
        let width = max(w.frame.width, 640)
        frame = NSRect(x: w.frame.midX - width / 2, y: w.frame.minY - 24 - 62, width: width, height: 62)
        title.frame = NSRect(x: 0, y: 0, width: width, height: 30)
        subtitle.frame = NSRect(x: 0, y: 34, width: width, height: 24)
    }

    func start(in controller: CanvasViewController) {
        place()
        NSAnimationContext.runAnimationGroup { ctx in
            ctx.duration = 0.6
            animator().alphaValue = 1
        }
        let t = Timer(timeInterval: 1, repeats: true) { [weak self, weak controller] _ in
            MainActor.assumeIsolated {
                guard let self, let controller else { return }
                self.tick(controller)
            }
        }
        RunLoop.main.add(t, forMode: .common)
        timer = t
    }

    private func tick(_ controller: CanvasViewController) {
        guard let w = target, w.superview != nil, !w.isClosing,
              controller.canvasWindows.filter({ !$0.isMirror }).count <= 1 else { return dismiss() }
        place()
        // The first question runs by itself; the person's own prompt is the
        // second turn that starts working.
        let working = w.agentState == .working
        if working, !wasWorking { workingRuns += 1 }
        wasWorking = working
        if workingRuns >= 2 { dismiss() }
    }

    func dismiss() {
        timer?.invalidate()
        timer = nil
        NSAnimationContext.runAnimationGroup({ ctx in
            ctx.duration = 0.4
            animator().alphaValue = 0
        }, completionHandler: { [weak self] in self?.removeFromSuperview() })
    }
}

extension CanvasViewController {
    /// The first terminal of a new person gets the joke above it, once.
    func showOnboardingHint(over w: CanvasWindowView, defaults: UserDefaults = .standard) {
        guard defaults.bool(forKey: Onboarding.pendingKey), !defaults.bool(forKey: Onboarding.hintKey) else { return }
        defaults.set(true, forKey: Onboarding.hintKey)
        let hint = OnboardingHintView(lines: Onboarding.joke)
        hint.target = w
        worldView.addSubview(hint)
        hint.start(in: self)
    }
}
