import AppKit

/// The title and the line under it at the top of the right-hand panels,
/// Settings and What's New: one layout, so the two never drift apart.
/// 26.12 (Kostya: too much air between the title and the subtitle, "посмотри
/// все такие панели… и уменьши отступ"): the subtitle went 4 pt up, from 12 pt
/// between the title's baseline and its capitals to 8 pt, and the header
/// 4 pt shorter, so the page under it stays as far from the subtitle.
enum PanelHeader {
    static let height: CGFloat = 72
    static let titleY: CGFloat = 18
    static let subtitleY: CGFloat = 42

    static func style(title: NSTextField, subtitle: NSTextField) {
        title.font = .systemFont(ofSize: 20, weight: .semibold)
        title.textColor = Theme.hudText
        title.lineBreakMode = .byTruncatingTail
        subtitle.font = .systemFont(ofSize: 13)
        subtitle.textColor = Theme.hudText.withAlphaComponent(0.55)
        subtitle.lineBreakMode = .byTruncatingTail
    }

    /// `x` where the words start (after a back arrow), `width` up to the ✕.
    static func place(title: NSTextField, subtitle: NSTextField, x: CGFloat, width: CGFloat) {
        title.frame = NSRect(x: x, y: titleY, width: width, height: 26)
        subtitle.frame = NSRect(x: x, y: subtitleY, width: width, height: 18)
    }
}
