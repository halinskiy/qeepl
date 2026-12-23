import AppKit
import CoreImage
import ImageIO
import UniformTypeIdentifiers

/// What lies under the windows on the Solid canvas (0.4.453): a blurred
/// picture that comes with Qeepl, one plain shade, or the person's own
/// picture. Solid stays the cheapest mode: the window is opaque and the ground
/// is one still image, blurred once when it is picked, never a live filter.
struct Wallpaper: Equatable {
    enum Kind { case picture, plain, own }
    let id: String
    let name: String
    let kind: Kind
    let tone: NSColor

    init(_ id: String, _ name: String, _ kind: Kind, _ tone: NSColor) {
        self.id = id
        self.name = name
        self.kind = kind
        self.tone = tone
    }

    static func == (a: Wallpaper, b: Wallpaper) -> Bool { a.id == b.id && a.file == b.file }

    static let key = "canvas.wallpaper"
    private static let ownFileKey = "canvas.wallpaperFile"
    private static let ownToneKey = "canvas.wallpaperTone"
    private static let blurKey = "canvas.wallpaperBlur"
    private static let dimKey = "canvas.wallpaperDim"
    static let ownID = "own"
    static let blurRange = 0.0...80.0
    static let dimRange = 0.0...0.7

    /// Graphite, the flat gray Solid always was, until the person picks another.
    static var standard: Wallpaper { plains.first { $0.id == "graphite" }! }

    /// The grounds that can be picked now: the person's picture only once there is one.
    static var all: [Wallpaper] { pictures + [own].compactMap { $0 } + plains }

    static var current: Wallpaper {
        get {
            let id = UserDefaults.standard.string(forKey: key)
            return all.first { $0.id == id } ?? standard
        }
        set { UserDefaults.standard.set(newValue.id, forKey: key) }
    }

    /// The person's own picture, kept as a copy in Qeepl's folder: the file
    /// they chose may move or go.
    static var own: Wallpaper? {
        let d = UserDefaults.standard
        guard let name = d.string(forKey: ownFileKey),
              FileManager.default.fileExists(atPath: SessionStore.directory.appendingPathComponent(name).path) else { return nil }
        return Wallpaper(ownID, L("Your Picture"), .own, d.string(forKey: ownToneKey).flatMap(tone) ?? Theme.solidCanvas)
    }

    /// Blur and Dim of the person's own picture: points on the screen and a share of black.
    static var blur: Double {
        get { (UserDefaults.standard.object(forKey: blurKey) as? NSNumber)?.doubleValue ?? 30 }
        set { UserDefaults.standard.set(min(blurRange.upperBound, max(0, newValue)), forKey: blurKey) }
    }
    static var dim: Double {
        get { (UserDefaults.standard.object(forKey: dimKey) as? NSNumber)?.doubleValue ?? 0.2 }
        set { UserDefaults.standard.set(min(dimRange.upperBound, max(0, newValue)), forKey: dimKey) }
    }

    // MARK: Files

    /// Where the pictures of Qeepl itself lie; tests point it at the repo.
    static var folder: URL? = Bundle.main.url(forResource: "wallpapers", withExtension: nil)

    /// The picture's file; nil for a plain shade.
    var file: URL? {
        switch kind {
        case .plain: return nil
        case .picture: return Self.folder?.appendingPathComponent(id + ".webp")
        case .own: return UserDefaults.standard.string(forKey: Self.ownFileKey).map(SessionStore.directory.appendingPathComponent)
        }
    }

    private static var thumbs: [String: CGImage] = [:]

    /// A small copy for the tile and the row in Settings.
    var thumb: CGImage? {
        guard let file else { return nil }
        if let kept = Self.thumbs[file.path] { return kept }
        let small = kind == .picture ? Self.folder?.appendingPathComponent(id + "-s.webp") ?? file : file
        let image = WallpaperImage.decode(small, longest: 480)
        Self.thumbs[file.path] = image
        return image
    }

    /// Reads a picture, upright and no larger than a screen needs; off the main thread for a click, see `adopt`.
    static func read(_ url: URL) -> (image: CGImage, tone: String)? {
        guard let image = WallpaperImage.decode(url, longest: 3840) else { return nil }
        return (image, WallpaperImage.tone(of: image))
    }

    /// Keeps the picture as the person's own and takes it as the ground.
    @discardableResult
    static func adopt(_ picture: (image: CGImage, tone: String)) -> Bool {
        let d = UserDefaults.standard
        // A name of its own for each picture: nothing kept for the old one is shown for the new.
        let name = "wallpaper-\(UUID().uuidString.prefix(8)).jpg"
        let url = SessionStore.directory.appendingPathComponent(name)
        try? FileManager.default.createDirectory(at: SessionStore.directory, withIntermediateDirectories: true)
        guard let to = CGImageDestinationCreateWithURL(url as CFURL, UTType.jpeg.identifier as CFString, 1, nil) else { return false }
        CGImageDestinationAddImage(to, picture.image, [kCGImageDestinationLossyCompressionQuality: 0.92] as CFDictionary)
        guard CGImageDestinationFinalize(to) else {
            Log.error("wallpaper", "could not keep the picture")
            return false
        }
        if let old = d.string(forKey: ownFileKey) {
            let was = SessionStore.directory.appendingPathComponent(old)
            thumbs[was.path] = nil
            try? FileManager.default.removeItem(at: was)
        }
        d.set(name, forKey: ownFileKey)
        d.set(picture.tone, forKey: ownToneKey)
        d.set(ownID, forKey: key)
        return true
    }

    // MARK: Light grounds

    /// How light the ground is as it stands there, 0…1 of the light a white one gives.
    var lightness: CGFloat { WallpaperImage.luminance(tone, dim: kind == .own ? Self.dim : 0) }

    /// The canvas is light now: what Qeepl draws straight on it turns dark,
    /// and pale windows get denser, or their words would go.
    static var isLight: Bool { QeeplSettings.background == .solid && current.lightness > 0.27 }

    /// The ink for things drawn straight on the canvas.
    static var ink: NSColor { isLight ? Palette.lightInk : Palette.ink }

    /// A pale window's strength on this ground: on a light one the whole range moves up, so Sleeping Window Opacity still does its work.
    static func strength(_ alpha: CGFloat) -> CGFloat { isLight ? 0.5 + 0.5 * alpha : alpha }
}

/// Decoding, blurring and measuring pictures; nothing here touches views.
enum WallpaperImage {
    static func decode(_ url: URL, longest: CGFloat) -> CGImage? {
        guard let source = CGImageSourceCreateWithURL(url as CFURL, nil) else { return nil }
        return CGImageSourceCreateThumbnailAtIndex(source, 0, [
            kCGImageSourceCreateThumbnailFromImageAlways: true,
            kCGImageSourceCreateThumbnailWithTransform: true,
            kCGImageSourceShouldCacheImmediately: true,
            kCGImageSourceThumbnailMaxPixelSize: longest,
        ] as CFDictionary)
    }

    /// No color space to work in: the blur mixes the colors as they are written, as every frosted panel does. In linear light the bright parts
    /// ate the dark ones, and the grain showed in the shadows.
    private static let context = CIContext(options: [.cacheIntermediates: false, .workingColorSpace: NSNull()])

    /// The picture blurred by `blur` points of a view of `size` that it fills. The grain keeps the steps of 8 bits out of wide soft slopes.
    static func blurred(_ image: CGImage, blur: CGFloat, size: CGSize) -> CGImage? {
        guard blur > 0, size.width > 0, size.height > 0 else { return image }
        let w = CGFloat(image.width), h = CGFloat(image.height)
        let sigma = blur / max(size.width / w, size.height / h)
        let source = CIImage(cgImage: image)
        let soft = source.clampedToExtent().applyingGaussianBlur(sigma: sigma)
        let k: CGFloat = 2.0 / 255
        let grain = CIFilter(name: "CIRandomGenerator")?.outputImage?.applyingFilter("CIColorMatrix", parameters: [
            "inputRVector": CIVector(x: k, y: 0, z: 0, w: 0), "inputGVector": CIVector(x: k, y: 0, z: 0, w: 0),
            "inputBVector": CIVector(x: k, y: 0, z: 0, w: 0), "inputAVector": CIVector(x: 0, y: 0, z: 0, w: 0),
            "inputBiasVector": CIVector(x: -k / 2, y: -k / 2, z: -k / 2, w: 0),
        ])
        let out = grain.map { $0.applyingFilter("CIAdditionCompositing", parameters: [kCIInputBackgroundImageKey: soft]) } ?? soft
        return context.createCGImage(out, from: source.extent, format: .RGBA8, colorSpace: image.colorSpace ?? CGColorSpace(name: CGColorSpace.sRGB)!)
    }

    /// The picture's average as "#RRGGBB".
    static func tone(of image: CGImage) -> String {
        var px = [UInt8](repeating: 0, count: 3)
        let n = 32
        var small = [UInt8](repeating: 0, count: n * n * 4)
        let space = CGColorSpace(name: CGColorSpace.sRGB)!
        small.withUnsafeMutableBytes { raw in
            guard let ctx = CGContext(data: raw.baseAddress, width: n, height: n, bitsPerComponent: 8, bytesPerRow: n * 4, space: space,
                                      bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else { return }
            ctx.interpolationQuality = .high
            ctx.draw(image, in: CGRect(x: 0, y: 0, width: n, height: n))
        }
        for c in 0..<3 {
            let sum = stride(from: c, to: small.count, by: 4).reduce(0) { $0 + Int(small[$1]) }
            px[c] = UInt8(sum / (n * n))
        }
        return String(format: "#%02X%02X%02X", px[0], px[1], px[2])
    }

    static func luminance(_ color: NSColor, dim: CGFloat) -> CGFloat {
        let c = color.usingColorSpace(.sRGB) ?? color
        func linear(_ v: CGFloat) -> CGFloat {
            let x = v * (1 - dim)
            return x <= 0.04045 ? x / 12.92 : pow((x + 0.055) / 1.055, 2.4)
        }
        return 0.2126 * linear(c.redComponent) + 0.7152 * linear(c.greenComponent) + 0.0722 * linear(c.blueComponent)
    }
}

/// Makes the ground's image off the main thread. While Blur is dragged only
/// the newest wish is made; the picture itself is decoded once.
@MainActor
final class WallpaperMaker {
    private struct Wish {
        let file: URL
        let blur: CGFloat
        let size: CGSize
        let longest: CGFloat
        let done: (CGImage?) -> Void
    }
    private let queue = DispatchQueue(label: "qeepl.wallpaper", qos: .userInitiated)
    private var busy = false
    private var next: Wish?
    private var source: (key: String, image: CGImage)?

    /// Nobody waits any more (another ground was picked).
    func forget() { next = nil }

    func make(_ file: URL, blur: CGFloat, size: CGSize, scale: CGFloat, done: @escaping (CGImage?) -> Void) {
        // Under a blur nobody sees more detail than this.
        let longest = blur >= 4 ? 1600 : min(3840, max(size.width, size.height) * scale)
        next = Wish(file: file, blur: blur, size: size, longest: longest, done: done)
        step()
    }

    private func step() {
        guard !busy, let wish = next else { return }
        next = nil
        busy = true
        let key = "\(wish.file.path)|\(Int(wish.longest))"
        let kept = source?.key == key ? source?.image : nil
        queue.async { [weak self] in
            let image = kept ?? WallpaperImage.decode(wish.file, longest: wish.longest)
            let out = image.flatMap { WallpaperImage.blurred($0, blur: wish.blur, size: wish.size) }
            DispatchQueue.main.async { [weak self] in
                MainActor.assumeIsolated {
                    guard let self else { return }
                    self.source = image.map { (key, $0) }
                    self.busy = false
                    wish.done(out)
                    self.step()
                }
            }
        }
    }
}

extension CanvasViewController {
    /// Puts the picked ground on the Solid canvas. A shade is there at once;
    /// a picture as soon as it is made, until then what was there stays (or
    /// its tone, at launch). `animated` fades one ground into the other.
    func showWallpaper(animated: Bool) {
        let solid = QeeplSettings.background == .solid
        let paper = solid ? Wallpaper.current : .standard
        let own = paper.kind == .own
        let dim = own ? CGFloat(Wallpaper.dim) : 0
        let isNew = groundShown != paper
        groundShown = paper
        if !isNew { grid.setDim(dim) }
        if let file = paper.file {
            let blur = own ? CGFloat(Wallpaper.blur.rounded()) : 0
            let key = "\(file.path)|\(Int(blur))"
            if key != groundKey {
                groundKey = key
                if isNew, !animated { grid.setGround(tone: paper.tone, picture: nil, dim: dim, animated: false) }
                // The screen's size, not the window's: the blur stays the same while the window is resized.
                let screen = view.window?.screen ?? NSScreen.main
                wallpaperMaker.make(file, blur: blur, size: screen?.frame.size ?? view.bounds.size,
                                    scale: screen?.backingScaleFactor ?? 2) { [weak self] image in
                    guard let self, self.groundShown == paper else { return }
                    if image == nil { Log.error("wallpaper", "no picture for \(paper.id)") }
                    self.grid.setGround(tone: paper.tone, picture: image, dim: own ? CGFloat(Wallpaper.dim) : 0, animated: isNew && animated)
                }
            }
        } else {
            groundKey = ""
            wallpaperMaker.forget()
            grid.setGround(tone: paper.tone, picture: nil, dim: 0, animated: isNew && animated)
        }
        // What is drawn straight on the canvas follows a ground that turned light or dark.
        let light = Wallpaper.isLight
        guard light != groundIsLight else { return }
        groundIsLight = light
        for w in canvasWindows { w.refreshOpacity() }
        for t in textItems { t.takeInk() }
        for case let hint as OnboardingHintView in worldView.subviews { hint.takeInk() }
        cellPlus.cells.values.forEach { $0.takeInk() }
    }
}
