import AppKit
import UniformTypeIdentifiers

/// Settings > Wallpaper (0.4.453): every ground of the Solid canvas as a
/// tile, the person's own picture as the last one, and Blur and Dim for it.
extension SettingsPanel {
    func wallpaperBlocks() -> [SettingsBlock] {
        let current = Wallpaper.current
        let pick: (Wallpaper) -> Void = { [weak self] paper in
            let rows = (Wallpaper.current.kind == .own) != (paper.kind == .own)
            QeeplSettings.wallpaper = paper.id
            // Blur and Dim stand there only for the person's own picture.
            self?.rebuildGround(pages: rows ? [.root, .wallpaper] : [.root])
        }
        let blurred = WallpaperTiles(Wallpaper.pictures + [Wallpaper.own].compactMap { $0 }, columns: 3, height: 74, pick: pick)
        blurred.onPicture = { [weak self] in self?.takeWallpaper($0) }
        if Wallpaper.own == nil { blurred.onAdd = { [weak self] in self?.chooseWallpaper() } }
        let plain = WallpaperTiles(Wallpaper.plains, columns: 5, height: 44, pick: pick)
        var blocks: [SettingsBlock] = [.tiles(L("Blurred"), blurred)]
        if current.kind == .own {
            blocks.append(.section(nil, [
                .button(L("Your Picture"), title: L("Replace…")) { [weak self] in self?.chooseWallpaper() },
                .slider(L("Blur"), range: Wallpaper.blurRange, step: 1, format: { L("%d pt", Int($0.rounded())) },
                        get: { QeeplSettings.wallpaperBlur }, set: { QeeplSettings.wallpaperBlur = $0 }),
                .slider(L("Dim"), range: Wallpaper.dimRange, step: 0.01, format: { "\(Int(($0 * 100).rounded()))%" },
                        get: { QeeplSettings.wallpaperDim }, set: { QeeplSettings.wallpaperDim = $0 }),
            ]))
        }
        return blocks + [.tiles(L("Plain"), plain)]
    }

    /// The system's own file picker: the only window this page ever opens.
    private func chooseWallpaper() {
        let panel = NSOpenPanel()
        panel.allowedContentTypes = [.image]
        panel.allowsMultipleSelection = false
        panel.prompt = L("Use Picture")
        panel.directoryURL = FileManager.default.urls(for: .picturesDirectory, in: .userDomainMask).first
        panel.begin { [weak self] answer in
            guard answer == .OK, let url = panel.url else { return }
            self?.takeWallpaper(url)
        }
    }

    /// Reads the picture off the main thread (a camera's photo takes a moment), then puts it on the canvas.
    func takeWallpaper(_ url: URL) {
        DispatchQueue.global(qos: .userInitiated).async { [weak self] in
            let picture = Wallpaper.read(url)
            DispatchQueue.main.async { [weak self] in
                MainActor.assumeIsolated {
                    guard let picture, QeeplSettings.useOwnWallpaper(picture) else {
                        Toast.shared.show(L("Qeepl cannot read this picture"), kind: .error)
                        return
                    }
                    self?.rebuildGround()
                }
            }
        }
    }
}

/// Draws a ground filling a rounded rect: the tiles and the row's little picture share it.
enum WallpaperSwatch {
    static func draw(_ paper: Wallpaper, in rect: NSRect, radius: CGFloat) {
        NSGraphicsContext.saveGraphicsState()
        defer { NSGraphicsContext.restoreGraphicsState() }
        NSBezierPath(roundedRect: rect, xRadius: radius, yRadius: radius).addClip()
        paper.tone.setFill()
        rect.fill()
        guard let thumb = paper.thumb, rect.width > 0, rect.height > 0 else { return }
        let w = CGFloat(thumb.width), h = CGFloat(thumb.height)
        let k = max(rect.width / w, rect.height / h)
        let part = NSSize(width: rect.width / k, height: rect.height / k)
        NSImage(cgImage: thumb, size: NSSize(width: w, height: h))
            .draw(in: rect, from: NSRect(x: (w - part.width) / 2, y: (h - part.height) / 2, width: part.width, height: part.height),
                  operation: .sourceOver, fraction: 1, respectFlipped: true, hints: [.interpolation: NSImageInterpolation.high.rawValue])
    }
}

/// The ground in use before its name on the Wallpaper row.
final class WallpaperThumbView: NSView {
    private let paper: Wallpaper
    init(_ paper: Wallpaper) {
        self.paper = paper
        super.init(frame: NSRect(x: 0, y: 0, width: 34, height: 22))
    }
    required init?(coder: NSCoder) { fatalError("not used") }
    override func draw(_ dirtyRect: NSRect) {
        WallpaperSwatch.draw(paper, in: bounds, radius: 5)
        Palette.ink.withAlphaComponent(0.16).setStroke()
        NSBezierPath(roundedRect: bounds.insetBy(dx: 0.5, dy: 0.5), xRadius: 4.5, yRadius: 4.5).stroke()
    }
}

/// Grounds side by side, each under the pointer a little brighter at its edge,
/// the one in use in a white ring. With `onAdd` the last cell adds a picture;
/// a picture file dropped anywhere on the tiles is taken too.
final class WallpaperTiles: NSView {
    override var isFlipped: Bool { true }
    private(set) var tiles: [WallpaperTile] = []
    private let columns: Int
    private let height: CGFloat
    static let gap: CGFloat = 10
    /// Room around a tile for the ring of the one in use.
    static let ring: CGFloat = 4
    var onPicture: ((URL) -> Void)? { didSet { if onPicture != nil { registerForDraggedTypes([.fileURL]) } } }
    var onAdd: (() -> Void)? {
        didSet {
            guard let onAdd, !tiles.contains(where: { $0.paper == nil }) else { return }
            let tile = WallpaperTile(nil, height: height)
            tile.onClick = onAdd
            tiles.append(tile)
            addSubview(tile)
        }
    }

    init(_ papers: [Wallpaper], columns: Int, height: CGFloat, pick: @escaping (Wallpaper) -> Void) {
        self.columns = columns
        self.height = height
        super.init(frame: .zero)
        for paper in papers {
            let tile = WallpaperTile(paper, height: height)
            tile.onClick = { pick(paper) }
            tiles.append(tile)
            addSubview(tile)
        }
        refresh()
    }
    required init?(coder: NSCoder) { fatalError("not used") }

    func refresh() {
        let current = Wallpaper.current
        tiles.forEach { $0.chosen = $0.paper == current }
    }

    func arrange(width: CGFloat) {
        let w = (width - CGFloat(columns - 1) * Self.gap) / CGFloat(columns), r = Self.ring
        let step = height + WallpaperTile.nameRoom + 12
        for (i, tile) in tiles.enumerated() {
            let x = CGFloat(i % columns) * (w + Self.gap), y = CGFloat(i / columns) * step
            tile.frame = NSRect(x: x - r, y: y - r, width: w + 2 * r, height: height + WallpaperTile.nameRoom + r)
        }
        let rows = (tiles.count + columns - 1) / columns
        setFrameSize(NSSize(width: width, height: CGFloat(rows) * step - 12))
        needsDisplay = true
    }

    // The ring of a tile at the edge reaches past the tiles' own frame.
    override var clipsToBounds: Bool { get { false } set {} }

    // MARK: A dropped picture

    private func picture(in drag: NSDraggingInfo) -> URL? {
        (drag.draggingPasteboard.readObjects(forClasses: [NSURL.self], options: [
            .urlReadingFileURLsOnly: true, .urlReadingContentsConformToTypes: [UTType.image.identifier],
        ]) as? [URL])?.first
    }

    override func draggingEntered(_ sender: NSDraggingInfo) -> NSDragOperation {
        guard picture(in: sender) != nil else { return [] }
        tiles.last?.awaitsDrop = true
        return .copy
    }
    override func draggingExited(_ sender: NSDraggingInfo?) { tiles.last?.awaitsDrop = false }
    override func draggingEnded(_ sender: NSDraggingInfo) { tiles.last?.awaitsDrop = false }
    override func performDragOperation(_ sender: NSDraggingInfo) -> Bool {
        guard let url = picture(in: sender) else { return false }
        onPicture?(url)
        return true
    }
}

/// One ground: its picture, its name under it. Without a ground it is Add Picture…
final class WallpaperTile: BannerControl {
    let paper: Wallpaper?
    private let pictureHeight: CGFloat
    static let nameRoom: CGFloat = 22
    static let radius: CGFloat = 9
    var chosen = false {
        didSet {
            guard chosen != oldValue else { return }
            setAccessibilityValue(chosen ? L("In use") : nil)
            needsDisplay = true
        }
    }
    /// A dragged picture is over the tiles.
    var awaitsDrop = false { didSet { if awaitsDrop != oldValue { needsDisplay = true } } }
    var name: String { paper?.name ?? L("Add Picture…") }

    init(_ paper: Wallpaper?, height: CGFloat) {
        self.paper = paper
        pictureHeight = height
        super.init(frame: .zero)
        translatesAutoresizingMaskIntoConstraints = true
        setAccessibilityLabel(name)
    }
    required init?(coder: NSCoder) { fatalError("not used") }

    override var isFlipped: Bool { true }
    override func restyle() { needsDisplay = true }

    override func draw(_ dirtyRect: NSRect) {
        let r = WallpaperTiles.ring
        let box = NSRect(x: r, y: r, width: bounds.width - 2 * r, height: pictureHeight)
        let lit = hovered || pressed || awaitsDrop
        if let paper {
            WallpaperSwatch.draw(paper, in: box, radius: Self.radius)
        } else {
            Palette.ink.withAlphaComponent(0.05).setFill()
            NSBezierPath(roundedRect: box, xRadius: Self.radius, yRadius: Self.radius).fill()
            Lucide.draw("image-plus", in: NSRect(x: box.midX - 11, y: box.midY - 11, width: 22, height: 22), lineWidth: 1.8,
                        color: Palette.ink.withAlphaComponent(lit ? 1 : 0.7))
        }
        if chosen {
            let ring = NSBezierPath(roundedRect: box.insetBy(dx: -3, dy: -3), xRadius: Self.radius + 3, yRadius: Self.radius + 3)
            ring.lineWidth = 2
            Palette.ink.setStroke()
            ring.stroke()
        } else {
            let w: CGFloat = lit ? 1.5 : 1
            let edge = NSBezierPath(roundedRect: box.insetBy(dx: w / 2, dy: w / 2), xRadius: Self.radius - w / 2, yRadius: Self.radius - w / 2)
            edge.lineWidth = w
            Palette.ink.withAlphaComponent(lit ? 0.5 : 0.14).setStroke()
            edge.stroke()
        }
        let style = NSMutableParagraphStyle()
        style.alignment = .center
        style.lineBreakMode = .byTruncatingTail
        (name as NSString).draw(with: NSRect(x: 0, y: box.maxY + 6, width: bounds.width, height: 16), options: [.usesLineFragmentOrigin, .truncatesLastVisibleLine], attributes: [
            .font: NSFont.systemFont(ofSize: 12), .paragraphStyle: style,
            .foregroundColor: Palette.ink.withAlphaComponent(chosen || lit ? 1 : 0.62),
        ])
    }
}
