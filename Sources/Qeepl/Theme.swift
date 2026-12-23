import AppKit

extension NSColor {
    convenience init(hex: UInt32, alpha: CGFloat = 1) {
        self.init(srgbRed: CGFloat((hex >> 16) & 0xFF) / 255.0,
                  green: CGFloat((hex >> 8) & 0xFF) / 255.0,
                  blue: CGFloat(hex & 0xFF) / 255.0,
                  alpha: alpha)
    }
}

enum Theme {
    // Canvas. Pure grayscale: no blue cast anywhere (0.2.2),
    // so every surface below is a neutral gray and the accent is white.
    static let canvasBackground = NSColor(hex: 0x0A0A0A)
    /// The Solid background (lighter, no dots).
    static let solidCanvas = NSColor(hex: 0x3A3A3C)
    static let dotColor = NSColor(white: 1.0, alpha: 1.0)
    static let dotAlpha: CGFloat = 0.10

    // Windows
    static let titlebarBackground = NSColor(hex: 0x181818)
    static let titlebarText = NSColor(white: 1.0, alpha: 0.72)
    static let titlebarIcon = NSColor(white: 1.0, alpha: 0.45)
    static let borderActive = NSColor(white: 1.0, alpha: 0.80)
    static let borderInactive = NSColor(white: 1.0, alpha: 0.10)
    /// White, not the theme's accent: the caret and the selected border of canvas text. The accents are in `Palette`.
    static let accent = NSColor(white: 1.0, alpha: 1.0)
    static let accentText = NSColor(hex: 0x0A0A0A)
    static var closeButton: NSColor { Palette.close }

    static let windowCornerRadius: CGFloat = 10
    static let titlebarHeight: CGFloat = 30

    // Terminal: the gray of macOS Terminal's Basic profile in dark mode
    // (my call, 0.4.8; was near-black 0x0C0C0C), still no blue cast.
    static let terminalBackground = NSColor(hex: 0x1E1E1E)
    static let terminalForeground = NSColor(hex: 0xD4D4D4)
    static let terminalCaret = NSColor(hex: 0xEDEDED)

    // Remote mirrors: the one colored element in the grayscale theme. Amber
    // marks "this window lives on another Mac", at a glance and at any zoom.
    static var remoteBadgeBackground: NSColor { Palette.remote.dark.withAlphaComponent(0.16) }
    static var remoteBadgeText: NSColor { Palette.remote.dark }

    /// Attention chip in a terminal's titlebar ("Done"): the one loud red in
    /// the theme, so a finished agent is visible from across the canvas.
    static var attentionBackground: NSColor { Palette.attentionFill }
    static var attentionText: NSColor { Palette.attentionText }
    /// Job chip ("codex running"): calm, so it never competes with Done.
    static var jobBackground: NSColor { Palette.infoFill }
    static var jobText: NSColor { Palette.infoText }

    /// Note card palette. Since 0.4.76 every color has a light and a dark
    /// face; "Dark Notes" (UserDefaults `notes.dark`) flips all notes at once.
    /// Paper (white) is the default: the old warm default had yellow text
    /// on olive, hard to read. Saved "warm" / "graphite" ids map to paper.
    struct NoteColor {
        let id: String, name: String
        let light: (background: NSColor, text: NSColor)
        let dark: (background: NSColor, text: NSColor)
        /// The hue itself, for the menu swatch: both faces of a color are
        /// pale or near black and read as one gray in a menu.
        let swatch: NSColor
        var background: NSColor { NotePane.darkNotes ? dark.background : light.background }
        var text: NSColor { NotePane.darkNotes ? dark.text : light.text }
    }
    static let noteColors: [NoteColor] = [
        NoteColor(id: "paper", name: "Paper",
                  light: (NSColor(hex: 0xFFFFFF), NSColor(hex: 0x1D1D1F)),
                  dark: (NSColor(hex: 0x1C1D1F), NSColor(hex: 0xE6E7EA)),
                  swatch: NSColor(hex: 0xC8CCD2)),
        NoteColor(id: "cream", name: "Cream",
                  light: (NSColor(hex: 0xFBF6E6), NSColor(hex: 0x2A2616)),
                  dark: (NSColor(hex: 0x2E2812), NSColor(hex: 0xEDE8D2)),
                  swatch: NSColor(hex: 0xE5C07B)),
        NoteColor(id: "sage", name: "Sage",
                  light: (NSColor(hex: 0xEEF5EA), NSColor(hex: 0x1E2A1A)),
                  dark: (NSColor(hex: 0x1C2C1A), NSColor(hex: 0xDCE8D5)),
                  swatch: NSColor(hex: 0x98C379)),
        NoteColor(id: "ocean", name: "Ocean",
                  light: (NSColor(hex: 0xEAF2F9), NSColor(hex: 0x16222C)),
                  dark: (NSColor(hex: 0x142838), NSColor(hex: 0xD6E5EE)),
                  swatch: NSColor(hex: 0x61AFEF)),
        NoteColor(id: "plum", name: "Plum",
                  light: (NSColor(hex: 0xF7EEF6), NSColor(hex: 0x2B1C2A)),
                  dark: (NSColor(hex: 0x2E1A2C), NSColor(hex: 0xECDDEA)),
                  swatch: NSColor(hex: 0xC678DD)),
    ]
    static func noteColor(_ id: String?) -> NoteColor {
        let mapped = (id == "warm" || id == "graphite" || id == nil) ? "paper" : id!
        return noteColors.first { $0.id == mapped } ?? noteColors[0]
    }

    // HUD
    static let hudBackground = NSColor(hex: 0x151515, alpha: 0.94)
    static let hudBorder = NSColor(white: 1.0, alpha: 0.12)
    static let hudText = NSColor(white: 1.0, alpha: 0.85)
}

/// The grounds of the Solid canvas. `tone` is what a picture is on average: it stands there until the picture is
/// decoded, and says whether the ground is light.
extension Wallpaper {
    static let pictures: [Wallpaper] = [
        .init("prism", "Prism", .picture, NSColor(hex: 0x5F5372)),
        .init("afterhours", "After Hours", .picture, NSColor(hex: 0x4D4C4F)),
        .init("nebula", "Nebula", .picture, NSColor(hex: 0x4B4396)),
        .init("haze", "Haze", .picture, NSColor(hex: 0x645F6C)),
        .init("dusk", "Dusk", .picture, NSColor(hex: 0x554C63)),
        .init("clay", "Clay", .picture, NSColor(hex: 0x654D45)),
        .init("smoke", "Smoke", .picture, NSColor(hex: 0x3C3D40)),
        .init("tide", "Tide", .picture, NSColor(hex: 0x28414C)),
        .init("moss", "Moss", .picture, NSColor(hex: 0x3C4234)),
        .init("opal", "Opal", .picture, NSColor(hex: 0xCDCED4)),
        .init("pearl", "Pearl", .picture, NSColor(hex: 0xE7E7F0)),
    ]
    /// Stone, metal, clay and chalk: nearly gray, an even ladder from black to white.
    static let plains: [Wallpaper] = [
        .init("ink", "Ink", .plain, NSColor(hex: 0x121315)),
        .init("graphite", "Graphite", .plain, Theme.solidCanvas),
        .init("iron", "Iron", .plain, NSColor(hex: 0x4A5157)),
        .init("umber", "Umber", .plain, NSColor(hex: 0x6A5E56)),
        .init("lichen", "Lichen", .plain, NSColor(hex: 0x717B6D)),
        .init("steel", "Steel", .plain, NSColor(hex: 0x7C8893)),
        .init("taupe", "Taupe", .plain, NSColor(hex: 0xA6988E)),
        .init("mist", "Mist", .plain, NSColor(hex: 0xAAB7BC)),
        .init("stone", "Stone", .plain, NSColor(hex: 0xD3CFC8)),
        .init("chalk", "Chalk", .plain, NSColor(hex: 0xEFECE8)),
    ]
    /// A color saved as "#RRGGBB": what the person's own picture is on average.
    static func tone(_ hex: String) -> NSColor? {
        UInt32(hex.dropFirst(), radix: 16).map { NSColor(hex: $0) }
    }
}
