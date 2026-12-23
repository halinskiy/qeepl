import AppKit

/// Every color Qeepl draws comes from here, `Theme` (surfaces, note papers) or `TerminalLook` (terminal faces and ANSI).
/// `PaletteGuardTests` fails on a color literal anywhere else, so a new theme changes every place at once.
/// The map of which token paints which element lives in docs/12-colors.md.
///
/// A color that comes from data, not from design (a color in a terminal's output, a note's chosen paper), may be built
/// in place: mark the line with `// color: data`.

/// Two faces of one color: on dark surfaces and on light ones (light notes, light terminals).
struct ColorPair: Equatable {
    let dark: NSColor
    let light: NSColor
    init(_ dark: NSColor, light: NSColor? = nil) { self.dark = dark; self.light = light ?? dark }
    func on(light isLight: Bool) -> NSColor { isLight ? light : dark }
}

/// The colors a theme changes. Everything else in `Palette` stays the same in every theme.
struct ColorTheme: Equatable {
    let id: String
    let name: String
    /// The warm accent: Claude's answer dot, the agent's bubble in a note, a working window's title, [Image #N] tags.
    let primary: ColorPair
    /// "Something waits for you": a poll's border and circles, action toasts, the cells a dragged window swaps with.
    let action: ColorPair
    /// The quiet accent: steps and turn time, links, agent names in notes, info toasts.
    let secondary: ColorPair
    /// The secondary accent lifted: link hover, light words on the secondary's dark fills.
    let secondarySoft: ColorPair
    /// Text selection in the simple view and in a terminal.
    let selection: ColorPair

    static let standard = ColorTheme(
        id: "default", name: "Default",
        primary: ColorPair(NSColor(hex: 0xD97757)),
        action: ColorPair(NSColor(hex: 0xFF9F0A), light: NSColor(hex: 0xB45F00)),
        secondary: ColorPair(NSColor(hex: 0x6EA8FE), light: NSColor(hex: 0x2563EB)),
        secondarySoft: ColorPair(NSColor(hex: 0xA3C8FF), light: NSColor(hex: 0x3F6599)),
        selection: ColorPair(NSColor(hex: 0x3A5A85), light: NSColor(hex: 0xB3D7FF)))

    /// Pink with the blue kept: only the warm accent changes.
    static let pink = ColorTheme(
        id: "pink", name: "Pink",
        primary: ColorPair(NSColor(hex: 0xFF6B9A), light: NSColor(hex: 0xD63A6F)),
        action: ColorPair(NSColor(hex: 0xFF6B9A), light: NSColor(hex: 0xC2185B)),
        secondary: standard.secondary, secondarySoft: standard.secondarySoft, selection: standard.selection)

    /// Pink with mint, the color across from it.
    static let pinkMint = ColorTheme(
        id: "pink-mint", name: "Pink + Mint",
        primary: ColorPair(NSColor(hex: 0xF472B6), light: NSColor(hex: 0xBE185D)),
        action: ColorPair(NSColor(hex: 0xF472B6), light: NSColor(hex: 0xBE185D)),
        secondary: ColorPair(NSColor(hex: 0x34D399), light: NSColor(hex: 0x047857)),
        secondarySoft: ColorPair(NSColor(hex: 0xA7F3D0), light: NSColor(hex: 0x065F46)),
        selection: ColorPair(NSColor(hex: 0x1F5A47), light: NSColor(hex: 0xBBF7D0)))

    /// Lavender with the blue kept.
    static let lavender = ColorTheme(
        id: "lavender", name: "Lavender",
        primary: ColorPair(NSColor(hex: 0xB49CFF), light: NSColor(hex: 0x6D4AFF)),
        action: ColorPair(NSColor(hex: 0xB49CFF), light: NSColor(hex: 0x6D4AFF)),
        secondary: standard.secondary, secondarySoft: standard.secondarySoft, selection: standard.selection)

    /// Plain white and grey: a working window is only brighter.
    static let mono = ColorTheme(
        id: "mono", name: "Mono",
        primary: ColorPair(NSColor(hex: 0xFFFFFF), light: NSColor(hex: 0x1D1D1F)),
        action: ColorPair(NSColor(hex: 0xFFFFFF), light: NSColor(hex: 0x1D1D1F)),
        secondary: ColorPair(NSColor(hex: 0xA1A1AA), light: NSColor(hex: 0x52525B)),
        secondarySoft: ColorPair(NSColor(hex: 0xD4D4D8), light: NSColor(hex: 0x3F3F46)),
        selection: ColorPair(NSColor(hex: 0x4A4A50), light: NSColor(hex: 0xD4D4D8)))

    /// Warm coral with the teal across from it.
    static let coralTeal = ColorTheme(
        id: "coral-teal", name: "Coral + Teal",
        primary: ColorPair(NSColor(hex: 0xFF7A6B), light: NSColor(hex: 0xC2412D)),
        action: ColorPair(NSColor(hex: 0xFF7A6B), light: NSColor(hex: 0xC2412D)),
        secondary: ColorPair(NSColor(hex: 0x2DD4BF), light: NSColor(hex: 0x0F766E)),
        secondarySoft: ColorPair(NSColor(hex: 0x99F6E4), light: NSColor(hex: 0x115E59)),
        selection: ColorPair(NSColor(hex: 0x1E4E4A), light: NSColor(hex: 0xCCFBF1)))

    /// Lavender with mint.
    static let lavenderMint = ColorTheme(
        id: "lavender-mint", name: "Lavender + Mint",
        primary: ColorPair(NSColor(hex: 0xB49CFF), light: NSColor(hex: 0x6D4AFF)),
        action: ColorPair(NSColor(hex: 0xB49CFF), light: NSColor(hex: 0x6D4AFF)),
        secondary: ColorPair(NSColor(hex: 0x6EE7B7), light: NSColor(hex: 0x047857)),
        secondarySoft: ColorPair(NSColor(hex: 0xA7F3D0), light: NSColor(hex: 0x065F46)),
        selection: ColorPair(NSColor(hex: 0x1F5A47), light: NSColor(hex: 0xBBF7D0)))

    /// Lemon yellow with violet across from it.
    static let lemonViolet = ColorTheme(
        id: "lemon-violet", name: "Lemon + Violet",
        primary: ColorPair(NSColor(hex: 0xFACC15), light: NSColor(hex: 0xA16207)),
        action: ColorPair(NSColor(hex: 0xFACC15), light: NSColor(hex: 0xA16207)),
        secondary: ColorPair(NSColor(hex: 0xA78BFA), light: NSColor(hex: 0x6D28D9)),
        secondarySoft: ColorPair(NSColor(hex: 0xC4B5FD), light: NSColor(hex: 0x5B21B6)),
        selection: ColorPair(NSColor(hex: 0x43357A), light: NSColor(hex: 0xDDD6FE)))

    /// Soft pastels: cherry blossom and matcha.
    static let sakuraMatcha = ColorTheme(
        id: "sakura-matcha", name: "Sakura + Matcha",
        primary: ColorPair(NSColor(hex: 0xF9A8D4), light: NSColor(hex: 0xBE185D)),
        action: ColorPair(NSColor(hex: 0xF9A8D4), light: NSColor(hex: 0xBE185D)),
        secondary: ColorPair(NSColor(hex: 0xA7D7A0), light: NSColor(hex: 0x3F7A36)),
        secondarySoft: ColorPair(NSColor(hex: 0xCDE8C8), light: NSColor(hex: 0x2F5E28)),
        selection: ColorPair(NSColor(hex: 0x34502F), light: NSColor(hex: 0xD9F0D4)))

    /// Light graphite with a drop of lime on steps and links.
    static let graphiteLime = ColorTheme(
        id: "graphite-lime", name: "Graphite + Lime",
        primary: ColorPair(NSColor(hex: 0xD4D4D8), light: NSColor(hex: 0x3F3F46)),
        action: ColorPair(NSColor(hex: 0xD4D4D8), light: NSColor(hex: 0x3F3F46)),
        secondary: ColorPair(NSColor(hex: 0xBEF264), light: NSColor(hex: 0x4D7C0F)),
        secondarySoft: ColorPair(NSColor(hex: 0xD9F99D), light: NSColor(hex: 0x3F6212)),
        selection: ColorPair(NSColor(hex: 0x3F5222), light: NSColor(hex: 0xECFCCB)))

    /// Silver with ice blue.
    static let silverIce = ColorTheme(
        id: "silver-ice", name: "Silver + Ice",
        primary: ColorPair(NSColor(hex: 0xE2E8F0), light: NSColor(hex: 0x334155)),
        action: ColorPair(NSColor(hex: 0xE2E8F0), light: NSColor(hex: 0x334155)),
        secondary: ColorPair(NSColor(hex: 0x7DD3FC), light: NSColor(hex: 0x0369A1)),
        secondarySoft: ColorPair(NSColor(hex: 0xBAE6FD), light: NSColor(hex: 0x075985)),
        selection: ColorPair(NSColor(hex: 0x24506B), light: NSColor(hex: 0xE0F2FE)))

    /// Frost blue with an aurora violet.
    static let frostAurora = ColorTheme(
        id: "frost-aurora", name: "Frost + Aurora",
        primary: ColorPair(NSColor(hex: 0x88C0D0), light: NSColor(hex: 0x2E6F80)),
        action: ColorPair(NSColor(hex: 0x88C0D0), light: NSColor(hex: 0x2E6F80)),
        secondary: ColorPair(NSColor(hex: 0xC39BD3), light: NSColor(hex: 0x7E3F99)),
        secondarySoft: ColorPair(NSColor(hex: 0xDCC4E6), light: NSColor(hex: 0x5E2D73)),
        selection: ColorPair(NSColor(hex: 0x4A3A57), light: NSColor(hex: 0xEAD9F1)))

    /// Default turned inside out: blue first, tangerine second.
    static let electricTangerine = ColorTheme(
        id: "electric-tangerine", name: "Electric Blue + Tangerine",
        primary: ColorPair(NSColor(hex: 0x3D7BFF), light: NSColor(hex: 0x1D4ED8)),
        action: ColorPair(NSColor(hex: 0x3D7BFF), light: NSColor(hex: 0x1D4ED8)),
        secondary: ColorPair(NSColor(hex: 0xFF9F1C), light: NSColor(hex: 0xB45309)),
        secondarySoft: ColorPair(NSColor(hex: 0xFFC870), light: NSColor(hex: 0x92400E)),
        selection: ColorPair(NSColor(hex: 0x5A4220), light: NSColor(hex: 0xFFE4BF)))

    static let all: [ColorTheme] = [standard, pink, pinkMint, mono, lavender, coralTeal, lavenderMint, lemonViolet,
                                    sakuraMatcha, graphiteLime, silverIce, frostAurora, electricTangerine]

    static func named(_ id: String?) -> ColorTheme { all.first { $0.id == id } ?? standard }

    /// The theme in use. Setting it posts `qeeplColorThemeChanged`: views that bake colors into images rebuild them.
    static var current: ColorTheme = named(UserDefaults.standard.string(forKey: defaultsKey)) {
        didSet {
            guard current != oldValue else { return }
            UserDefaults.standard.set(current.id, forKey: defaultsKey)
            TerminalThemeColors.refresh()
            NotificationCenter.default.post(name: .qeeplColorThemeChanged, object: nil)
        }
    }
    static let defaultsKey = "theme.color"
}

extension Notification.Name {
    static let qeeplColorThemeChanged = Notification.Name("qeeplColorThemeChanged")
}

enum Palette {
    // MARK: Accents (follow the theme)

    static var primary: NSColor { ColorTheme.current.primary.dark }
    static func primary(light: Bool) -> NSColor { ColorTheme.current.primary.on(light: light) }
    static var action: NSColor { ColorTheme.current.action.dark }
    static func action(light: Bool) -> NSColor { ColorTheme.current.action.on(light: light) }
    static var secondary: NSColor { ColorTheme.current.secondary.dark }
    static func secondary(light: Bool) -> NSColor { ColorTheme.current.secondary.on(light: light) }
    static var secondarySoft: NSColor { ColorTheme.current.secondarySoft.dark }
    static func secondarySoft(light: Bool) -> NSColor { ColorTheme.current.secondarySoft.on(light: light) }
    static func selection(light: Bool) -> NSColor { ColorTheme.current.selection.on(light: light) }
    /// Behind the words a reply quotes, while it is open: the main hue, not a selection's.
    static func quoted(light: Bool) -> NSColor { primary(light: light).withAlphaComponent(light ? 0.3 : 0.34) }

    // MARK: Status (the same in every theme)

    /// Done, connected, charging, recommended option.
    static let success = ColorPair(NSColor(hex: 0x34C759), light: NSColor(hex: 0x1F8A3B))
    /// "Needs you": the red window frame, the edge glow, a refused resize.
    static let alert = NSColor(hex: 0xFF453A)
    /// The red chip in a window's header and its text.
    static let attentionFill = NSColor(hex: 0xC94439)
    static let attentionText = NSColor(hex: 0xFFEDEA)
    /// Failed, not done, error toasts, danger rows.
    static let error = ColorPair(NSColor(hex: 0xFF453A), light: NSColor(hex: 0xD70015))
    /// The pale fills of the pixel toast (0.4.499): pale enough that its near-black words read
    /// on them. Done; failed; a notice (undocked, moved); a copy under way.
    static let toastSuccess = NSColor(hex: 0xA7D7A0)
    static let toastError = NSColor(hex: 0xF4A9A3)
    static let toastInfo = NSColor(hex: 0xC9D3E0)
    static let toastProgress = NSColor(hex: 0xE4E4E8)
    /// A turn the person stopped with Esc: "Interrupted" and its ✻ in the simple view. Red in every theme,
    /// it reads as an error.
    static let interrupted = NSColor(hex: 0xE86862)
    /// Heavy memory, a note near its size limit.
    static let warning = NSColor(hex: 0xFF9F43)
    /// The yellow half of warnings (a note past half its size).
    static let caution = NSColor(hex: 0xF5C542)
    /// How much is used up, in the line under Claude's box: the conversation ("ctx 63%") and the subscription's
    /// limits ("5h 63%", "wk 63%"). Nil (quiet) to half, then from yellow through orange to red. All the way red at
    /// 85 %, about where Claude starts to compact by itself.
    static func usageInk(_ percent: Int) -> ColorPair? {
        guard percent >= 50 else { return nil }
        let t = CGFloat(min(percent, 85) - 50) / 35 * 2
        func at(_ yellow: NSColor, _ orange: NSColor, _ red: NSColor) -> NSColor {
            t <= 1 ? mix(orange, over: yellow, t) : mix(red, over: orange, t - 1)
        }
        return ColorPair(at(caution, warning, errorSoft),
                         light: at(NSColor(hex: 0x8F6A00), NSColor(hex: 0xB25A00), error.light))
    }
    /// The yellow behind letters that match a window search.
    static let searchMatch = NSColor(srgbRed: 1, green: 0.82, blue: 0.24, alpha: 1)
    /// The coral flash of a dock that holds a window's size.
    static let refusal = NSColor(hex: 0xFE7C6E)
    /// "This window lives on another Mac".
    static let remote = ColorPair(NSColor(hex: 0xE5C07B), light: NSColor(hex: 0x886204))
    /// The calm chip of running jobs and starting programs.
    static let infoFill = NSColor(hex: 0x3A4A63)
    static let infoText = NSColor(hex: 0xDCE6F5)
    /// The close dot of a window.
    static let close = NSColor(hex: 0xFF5F57)
    static let closeGlyph = NSColor(hex: 0x730E02)

    /// Soft red words on dark surfaces: a danger option, a low battery, a note near its size limit.
    static let errorSoft = NSColor(hex: 0xFF6B60)
    /// Code and paths in the simple view.
    static let code = ColorPair(NSColor(hex: 0xB1B9F9), light: NSColor(hex: 0x5B4FC9))
    /// Sleep: the moon of a sleeping dock and its fills. A state, not an accent: the same in every theme.
    static let sleepFill = NSColor(hex: 0x2B3550)
    static let sleepHover = NSColor(hex: 0x3A4870)
    static let moon = NSColor(hex: 0xA9C9FF)
    /// The minimap's quiet states: a note that waits, a finished window.
    static let minimapWaiting = NSColor(hex: 0xE5534B)
    /// A finished terminal is red on the minimap, the red of its border on the
    /// canvas: the brick it had before read as grey from across the room.
    static let minimapDone = minimapWaiting

    // MARK: Neutrals

    /// Pointers of a shared canvas's guests, white words on each; the page
    /// (`share-worker`, COLORS) keeps the same list in the same order.
    static let guests: [NSColor] = [0xC2410C, 0x1D4ED8, 0x047857, 0xA21CAF, 0xB91C1C, 0x4338CA, 0x0F766E, 0x9D174D].map { NSColor(hex: $0) }

    /// White: text, icons and lines on dark surfaces, always with the strength the element needs.
    static let ink = NSColor(white: 1, alpha: 1)
    /// Black: shadows, scrims, text and lines on light surfaces.
    static let shade = NSColor(white: 0, alpha: 1)
    /// Near-black text on a colored or white fill (toast button, knobs, light pills).
    static let onAccent = NSColor(hex: 0x0A0A0A)
    /// Dark text of light surfaces.
    static let lightInk = NSColor(hex: 0x1D1D1F)
    /// Gray of any shade: `gray(0.27)` is the white level, 0 black, 1 white.
    static func gray(_ white: CGFloat, alpha: CGFloat = 1) -> NSColor { NSColor(white: white, alpha: alpha) }
    /// A gray given in hex (#2E2E30): the neutral fills of panels and pressed controls.
    static func neutral(_ hex: UInt32, alpha: CGFloat = 1) -> NSColor { NSColor(hex: hex, alpha: alpha) }

    // MARK: Identity (stay put in every theme: they name a thing, not a mood)

    /// Claude's own orange, for the Claude subscription and its logo. Not the primary accent.
    static let claudeBrand = NSColor(hex: 0xD97757)
    /// Faces of people looking at a shared note; the share page uses the same list with the same hash.
    /// Subscriptions in the preset picker: each service in its own brand color.
    static let glm = NSColor(hex: 0xE0569B)
    static let codex = NSColor(hex: 0x3B82F6)
    static let kimi = NSColor(hex: 0x9CA3AF)
    static let gemini = NSColor(hex: 0x8B5CF6)
    static let viewers: [NSColor] = [0x6EA8FE, 0x34C759, 0xBF8BFF, 0xFF9F43, 0xFF6B9A, 0x2DD4BF].map { NSColor(hex: $0) }

    // MARK: Mixing

    /// How much black a filled row (Terminal, New note) takes under the pointer.
    static let filledRowHover: CGFloat = 0.14

    /// `color` laid over `base` with `amount` of its strength, as one opaque color.
    static func mix(_ color: NSColor, over base: NSColor, _ amount: CGFloat) -> NSColor {
        let a = base.usingColorSpace(.sRGB) ?? base, b = color.usingColorSpace(.sRGB) ?? color
        let t = max(0, min(1, amount))
        return NSColor(srgbRed: a.redComponent + (b.redComponent - a.redComponent) * t,
                       green: a.greenComponent + (b.greenComponent - a.greenComponent) * t,
                       blue: a.blueComponent + (b.blueComponent - a.blueComponent) * t, alpha: 1)
    }
}

/// Claude Code (and the status line) paint their own orange with 24-bit colors that never pass through Qeepl's
/// palette. The terminal swaps them for the theme's primary as the cells are written (`Terminal.trueColorMap`);
/// the Default theme keeps them as they are. A line already printed keeps its color until the program draws it
/// again, which Claude does for its spinner and status line all the time.
enum TerminalThemeColors {
    // Claude's orange (also the profile name in the status line). From it Claude runs two ways: to the light wave
    // over its spinner's words, and, while it thinks long, slowly to amber. Every color on either way is its orange.
    private static let claude: (Int, Int, Int) = (215, 119, 87)
    private static let shimmer: (Int, Int, Int) = (235, 159, 127)
    private static let amber: (Int, Int, Int) = (255, 193, 7)
    private typealias Ends = ((CGFloat, CGFloat, CGFloat), (CGFloat, CGFloat, CGFloat))
    // One pair of ends for each face: every terminal maps by the look it paints itself, so a dark mirror of the
    // other Mac does not take the light face's dark pink (08.12).
    private static var ends: (dark: Ends?, light: Ends?) = (build(light: false), build(light: true))

    /// Called when the theme changes.
    static func refresh() { ends = (build(light: false), build(light: true)) }

    /// How far along the way from Claude's orange to `to` this color is, if it is on it.
    private static func along(_ r: UInt8, _ g: UInt8, _ b: UInt8, to end: (Int, Int, Int)) -> CGFloat? {
        let t = Double(Int(r) - claude.0) / Double(end.0 - claude.0)
        guard t > -0.05, t < 1.05 else { return nil }
        let g0 = Double(claude.1) + t * Double(end.1 - claude.1)
        let b0 = Double(claude.2) + t * Double(end.2 - claude.2)
        guard abs(Double(g) - g0) <= 3, abs(Double(b) - b0) <= 3 else { return nil }
        return CGFloat(max(0, min(1, t)))
    }

    static func bytes(_ c: NSColor) -> (UInt8, UInt8, UInt8) {
        let s = c.usingColorSpace(.sRGB) ?? c
        func byte(_ x: CGFloat) -> UInt8 { UInt8(max(0, min(255, (x * 255).rounded()))) }
        return (byte(s.redComponent), byte(s.greenComponent), byte(s.blueComponent))
    }

    private static func key(_ r: UInt8, _ g: UInt8, _ b: UInt8) -> Int { Int(r) << 16 | Int(g) << 8 | Int(b) }

    /// The status line always comes with the dark face of `usageInk`: a light terminal, here or on the other
    /// Mac, takes the light one as the cells are written.
    private static let usageLight: [Int: (UInt8, UInt8, UInt8)] = (50...85).reduce(into: [:]) { all, percent in
        guard let ink = Palette.usageInk(percent) else { return }
        let d = bytes(ink.dark)
        all[key(d.0, d.1, d.2)] = bytes(ink.light)
    }

    static func map(_ r: UInt8, _ g: UInt8, _ b: UInt8, light: Bool = false) -> (UInt8, UInt8, UInt8)? {
        if light, let ink = usageLight[key(r, g, b)] { return ink }
        guard let ends = light ? ends.light : ends.dark else { return nil }
        // The wave lights the theme's color up; the long thinking keeps it as it is.
        let k: CGFloat
        if let t = along(r, g, b, to: shimmer) { k = t }
        // The amber itself too: a spinner that thinks long ends there, and "thinking some more" is written in it
        // (08.12: both stood yellow under Sakura). Claude's "auto mode on" is that amber as well and goes with them.
        else if along(r, g, b, to: amber) != nil { k = 0 }
        else { return nil }
        func at(_ a: CGFloat, _ z: CGFloat) -> UInt8 { UInt8(max(0, min(255, ((a + (z - a) * k) * 255).rounded()))) }
        return (at(ends.0.0, ends.1.0), at(ends.0.1, ends.1.1), at(ends.0.2, ends.1.2))
    }

    private static func build(light: Bool) -> Ends? {
        let theme = ColorTheme.current
        guard theme != .standard else { return nil }
        let primary = theme.primary.on(light: light)
        func parts(_ c: NSColor) -> (CGFloat, CGFloat, CGFloat) {
            let s = c.usingColorSpace(.sRGB) ?? c
            return (s.redComponent, s.greenComponent, s.blueComponent)
        }
        return (parts(primary), parts(Palette.mix(Palette.ink, over: primary, 0.3)))
    }
}
