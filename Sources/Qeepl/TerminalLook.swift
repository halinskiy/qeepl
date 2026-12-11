import AppKit
import SwiftTerm

/// Light or dark terminal windows (0.4.94), one switch for every local
/// terminal like Dark Notes for notes. Only the windows change; the canvas,
/// its blur and background keep their own settings.
enum TerminalAppearance {
    static let defaultsKey = "terminals.light"

    /// Light terminals are Qeepl Pro (05.12): the choice stays when Pro ends
    /// and comes back with it.
    static var light: Bool {
        get { stored && Licensing.pro }
        set {
            guard newValue != stored else { return }
            UserDefaults.standard.set(newValue, forKey: defaultsKey)
            Log.info("window", "terminals \(newValue ? "light" : "dark")")
            NotificationCenter.default.post(name: .qeeplTerminalAppearanceChanged, object: nil)
            RemoteBridge.shared.terminalAppearanceChanged()
        }
    }

    static var stored: Bool { UserDefaults.standard.bool(forKey: defaultsKey) }
}

extension Notification.Name {
    static let qeeplTerminalAppearanceChanged = Notification.Name("QeeplTerminalAppearanceChanged")
}

/// Everything a terminal window paints in one look: the SwiftTerm colors and
/// the window chrome around them.
///
/// The light palette is the dark one inverted: every hue stays, the code
/// colors go dark enough to read on white (4.8:1, the bright ones 6:1, so
/// bold still stands out), and the four grays keep the contrast they have on
/// the dark background, so what is dim there (black, autosuggestions in
/// bright black) stays dim and what is readable stays readable.
struct TerminalLook {
    let isLight: Bool
    let background: NSColor
    let foreground: NSColor
    let caret: NSColor
    let titleText: NSColor
    let borderActive: NSColor
    let borderInactive: NSColor
    let badgeText: NSColor
    let badgeBackground: NSColor
    let palette: [SwiftTerm.Color]

    static func of(light: Bool) -> TerminalLook { light ? .light : .dark }

    static let dark = TerminalLook(
        isLight: false,
        background: Theme.terminalBackground,
        foreground: Theme.terminalForeground,
        caret: Theme.terminalCaret,
        titleText: NSColor.white.withAlphaComponent(0.38),
        borderActive: Theme.borderActive,
        borderInactive: Theme.borderInactive,
        badgeText: Theme.remoteBadgeText,
        badgeBackground: Theme.remoteBadgeBackground,
        palette: palette([0x2E343E, 0xE06C75, 0x98C379, 0xE5C07B, 0x61AFEF, 0xC678DD, 0x56B6C2, 0xABB2BF,
                          0x5C6370, 0xE88288, 0xA9D48C, 0xEFCF92, 0x7BBFF2, 0xD88FE8, 0x72C8D2, 0xE6EAF0]))

    /// White like a light Paper note, with the note's text color.
    static let light = TerminalLook(
        isLight: true,
        background: NSColor(hex: 0xFFFFFF),
        foreground: NSColor(hex: 0x1D1D1F),
        caret: NSColor(hex: 0x1D1D1F),
        titleText: NSColor(hex: 0x1D1D1F, alpha: 0.38),
        borderActive: NSColor(hex: 0x1D1D1F, alpha: 0.80),
        borderInactive: NSColor(hex: 0x1D1D1F, alpha: 0.10),
        badgeText: NSColor(hex: 0x886204),
        badgeBackground: NSColor(hex: 0xE5C07B, alpha: 0.18),
        palette: palette([0xD8DFEC, 0xCA4053, 0x4F7E22, 0x946B01, 0x0177BD, 0xA848C2, 0x067E8A, 0x4C525E,
                          0x959CAA, 0xAE3A48, 0x406E13, 0x805D01, 0x04689F, 0x943EA6, 0x026E77, 0x2A2D32]))

    private static func palette(_ hex: [UInt32]) -> [SwiftTerm.Color] {
        hex.map { Color(red8: UInt16($0 >> 16 & 0xFF), green8: UInt16($0 >> 8 & 0xFF), blue8: UInt16($0 & 0xFF)) }
    }

    /// Paints a SwiftTerm view. With `notify`, a program that subscribed to
    /// color-scheme reports (mode 2031: Claude Code's "Auto (match terminal)"
    /// theme) hears about the change and re-reads the colors; the colors are
    /// installed first so its follow-up OSC 10/11 query sees the new ones.
    func apply(to terminal: TerminalView, notify: Bool) {
        terminal.nativeBackgroundColor = background
        terminal.nativeForegroundColor = foreground
        terminal.caretColor = caret
        terminal.installColors(palette)
        terminal.updateColorScheme(isLight ? .light : .dark, notify: notify)
    }
}
