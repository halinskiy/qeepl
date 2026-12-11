import AppKit
import CryptoKit
import ImageIO

/// The pictures of Claude's conversations (pasted screenshots), kept by a
/// key made from their bytes: Claude's file holds them as base64 in the
/// prompt, the other Mac asks for them by key, a paste into Claude's box adds
/// its own. The newest stay, up to `cap` bytes.
final class SimpleImages: @unchecked Sendable {
    static let shared = SimpleImages()
    private let lock = NSLock()
    private var data: [String: Data] = [:]
    private var order: [String] = []
    private var bytes = 0
    private let cap = 96 * 1_048_576
    private var images: [String: NSImage] = [:]
    private var attachments: [String: NSTextAttachment] = [:]
    private var thumbs: [String: CGImage] = [:]

    static func key(of data: Data) -> String {
        SHA256.hash(data: data).prefix(12).map { String(format: "%02x", $0) }.joined()
    }

    @discardableResult
    func add(_ d: Data) -> String {
        let k = Self.key(of: d)
        lock.lock()
        defer { lock.unlock() }
        guard data[k] == nil else { return k }
        data[k] = d
        order.append(k)
        bytes += d.count
        while bytes > cap, order.count > 1 {
            let old = order.removeFirst()
            bytes -= data.removeValue(forKey: old)?.count ?? 0
            images[old] = nil
            thumbs[old] = nil
            attachments = attachments.filter { !$0.key.hasPrefix(old) }
        }
        return k
    }

    /// A picture written as base64 in Claude's file.
    func add(base64: String) -> String? {
        guard let d = Data(base64Encoded: base64, options: .ignoreUnknownCharacters), !d.isEmpty else { return nil }
        return add(d)
    }

    func data(_ k: String) -> Data? {
        lock.lock()
        defer { lock.unlock() }
        return data[k]
    }

    func has(_ k: String) -> Bool { data(k) != nil }

    func image(_ k: String) -> NSImage? {
        lock.lock()
        defer { lock.unlock() }
        if let img = images[k] { return img }
        guard let d = data[k], let img = NSImage(data: d), img.size.width > 0, img.size.height > 0 else { return nil }
        images[k] = img
        return img
    }

    /// The size a picture takes in the conversation: as wide as it may be,
    /// never wider than it is, and not taller than `maxHeight`.
    static func fit(_ size: NSSize, width: CGFloat, maxHeight: CGFloat) -> NSSize {
        guard size.width > 0, size.height > 0 else { return .zero }
        var w = min(width, size.width)
        var h = w * size.height / size.width
        if h > maxHeight {
            h = maxHeight
            w = h * size.width / size.height
        }
        return NSSize(width: max(1, w.rounded()), height: max(1, h.rounded()))
    }

    /// The same attachment object for the same picture and size: the text
    /// view compares the conversation by its attributes, and a new object
    /// every time would lay it all out again on each output.
    func attachment(_ k: String, width: CGFloat, maxHeight: CGFloat) -> NSTextAttachment? {
        guard let img = image(k) else { return nil }
        let size = Self.fit(img.size, width: width, maxHeight: maxHeight)
        guard size.width > 1 else { return nil }
        let id = "\(k)@\(Int(size.width))x\(Int(size.height))"
        lock.lock()
        defer { lock.unlock() }
        if let a = attachments[id] { return a }
        let rounded = NSImage(size: size, flipped: false) { rect in
            NSBezierPath(roundedRect: rect, xRadius: 6, yRadius: 6).addClip()
            img.draw(in: rect)
            return true
        }
        let a = NSTextAttachment()
        a.image = rounded
        a.bounds = CGRect(origin: .zero, size: size)
        if attachments.count > 200 { attachments.removeAll() }
        attachments[id] = a
        return a
    }
}

extension SimpleImages {
    /// A small copy for a tile (512 px at most), made once per picture.
    func thumbnail(_ k: String) -> CGImage? {
        lock.lock()
        if let t = thumbs[k] { lock.unlock(); return t }
        lock.unlock()
        guard let d = data(k), let src = CGImageSourceCreateWithData(d as CFData, nil),
              let t = CGImageSourceCreateThumbnailAtIndex(src, 0, [kCGImageSourceCreateThumbnailFromImageAlways: true,
                                                                   kCGImageSourceCreateThumbnailWithTransform: true,
                                                                   kCGImageSourceThumbnailMaxPixelSize: 512] as CFDictionary)
        else { return nil }
        lock.lock()
        thumbs[k] = t
        lock.unlock()
        return t
    }

    /// An empty square holding a tile's place in the text; the tile itself
    /// is a view laid over it. One per size, so the text compares equal.
    func tileAttachment(side: CGFloat) -> NSTextAttachment { emptyAttachment(NSSize(width: side, height: side)) }

    /// An empty attachment of a size: a tile's place, or the gap between tiles
    /// (kerning after an attachment is not laid out).
    func emptyAttachment(_ size: NSSize) -> NSTextAttachment {
        let side = size.width, tall = size.height
        let id = "empty@\(side)x\(tall)"
        lock.lock()
        defer { lock.unlock() }
        if let a = attachments[id] { return a }
        let a = NSTextAttachment()
        a.image = NSImage(size: NSSize(width: side, height: tall), flipped: false) { _ in true }
        a.bounds = CGRect(x: 0, y: 0, width: side, height: tall)
        attachments[id] = a
        return a
    }
}

extension NSAttributedString.Key {
    /// A picture of the conversation: its key in SimpleImages.
    static let simpleImage = NSAttributedString.Key("qeepl.simpleImage")
    /// "[Image #N]" in a prompt's words: "index|key,key,…", its picture among the prompt's.
    static let simpleImageTag = NSAttributedString.Key("qeepl.simpleImageTag")
    /// A tile's place: "index|key,key,…", the same form.
    static let simplePicture = NSAttributedString.Key("qeepl.simplePicture")
}

/// "index|key,key,…": a picture among the pictures of its prompt.
struct PictureRef: Equatable {
    var index: Int
    var keys: [String]
    /// The prompt's "[Image #N]" for each picture, in the same order: the
    /// viewer signs each picture with its own (30.11).
    var tags: [String] = []
    var key: String { keys.indices.contains(index) ? keys[index] : "" }
    var text: String { "\(index)|" + keys.joined(separator: ",") + "|" + tags.joined(separator: ",") }
    init(index: Int, keys: [String], tags: [String] = []) { self.index = index; self.keys = keys; self.tags = tags }
    init?(_ text: Any?) {
        guard let s = text as? String else { return nil }
        let parts = s.split(separator: "|", omittingEmptySubsequences: false)
        guard parts.count >= 2, let i = Int(parts[0]) else { return nil }
        index = i
        keys = parts[1].split(separator: ",").map(String.init)
        tags = parts.count > 2 ? parts[2].split(separator: ",").map(String.init) : []
    }
}

/// Where Qeepl's own copies go (pictures, the simple view's words, Claude's
/// box): the person's pasteboard; tests put one of their own here.
enum CopyTarget {
    nonisolated(unsafe) static var pasteboard: NSPasteboard = .general

    /// Copy Link puts what the person sees: an address for a mail link, a
    /// number for a phone one, not "mailto:" in front of it.
    static func linkText(_ url: URL) -> String {
        // A file's link copies its path, as it was written.
        if url.isFileURL { return (url.path as NSString).abbreviatingWithTildeInPath }
        guard let scheme = url.scheme?.lowercased(), ["mailto", "tel", "sms", "facetime"].contains(scheme) else {
            return url.absoluteString
        }
        var rest = String(url.absoluteString.dropFirst(scheme.count + 1))
        if rest.hasPrefix("//") { rest.removeFirst(2) }
        if let query = rest.firstIndex(of: "?") { rest = String(rest[..<query]) }
        rest = rest.removingPercentEncoding ?? rest
        return rest.isEmpty ? url.absoluteString : rest
    }

    static func copyLink(_ url: URL) {
        pasteboard.clearContents()
        pasteboard.setString(linkText(url), forType: .string)
    }
}

/// Copy Image (03.12): a picture onto the pasteboard the way Telegram puts
/// one, so ⌘V gives it back to Claude in any terminal, to Telegram, to Preview.
@MainActor
enum PictureCopy {
    static var pasteboard: NSPasteboard { CopyTarget.pasteboard }

    /// The picture's own bytes when they are a PNG (Claude's file and a paste
    /// keep them), a PNG made from it otherwise. Pasted back into Claude's box
    /// the same bytes come back under the same key, so the tag opens it.
    @discardableResult
    static func copy(_ image: NSImage?, key: String?) -> Bool {
        guard let png = pngData(key.flatMap { SimpleImages.shared.data($0) }, image) else { return false }
        let item = NSPasteboardItem()
        item.setData(png, forType: .png)
        pasteboard.clearContents()
        return pasteboard.writeObjects([item])
    }

    static func pngData(_ data: Data?, _ image: NSImage?) -> Data? {
        if let data, data.starts(with: [0x89, 0x50, 0x4E, 0x47]) { return data }
        if let data, let rep = NSBitmapImageRep(data: data), let png = rep.representation(using: .png, properties: [:]) { return png }
        guard let tiff = image?.tiffRepresentation, let rep = NSBitmapImageRep(data: tiff) else { return nil }
        return rep.representation(using: .png, properties: [:])
    }

    /// The card a right click on a picture gives: Copy Image. `shortcut` only
    /// where ⌘C does the same (the open picture).
    static func cardRows(shortcut: String = "", copied: (() -> Void)? = nil,
                         _ picture: @escaping () -> (image: NSImage?, key: String?)) -> [[CardItem]] {
        [[CardItem(title: L("Copy Image"), symbol: "doc.on.doc", shortcut: shortcut) {
            let p = picture()
            if copy(p.image, key: p.key) { copied?() }
        }]]
    }

    /// The card at the pointer over a picture in a window of the canvas.
    @discardableResult
    static func showCard(for event: NSEvent, over view: NSView,
                         _ picture: @escaping () -> (image: NSImage?, key: String?)) -> CardMenu? {
        let rows = cardRows(copied: { Toast.shared.show(L("Image copied"), kind: .success, duration: 1.5) }, picture)
        if let controller = view.enclosingCanvasWindow?.controller { return controller.showRowsCard(rows, for: event) }
        guard let host = view.window?.contentView else { return nil }
        let card = CardMenu(rows: rows)
        card.show(in: host, at: host.convert(event.locationInWindow, from: nil))
        return card
    }
}

/// A picture of the conversation as a square tile (29.11, variant 5 and 9):
/// cropped to fill, a thin edge, and under the pointer the picture comes a
/// little closer. A click opens the prompt's pictures over the canvas.
final class PictureTileView: NSView, CursorProviding {
    private let picture = CALayer()
    private(set) var ref = PictureRef(index: 0, keys: [])
    /// The picture it shows, for a resting window's picture of itself.
    var thumbnailImage: CGImage? { picture.contents.map { $0 as! CGImage } }
    var onOpen: ((PictureTileView) -> Void)?
    static let hoverScale: CGFloat = 1.06

    override init(frame: NSRect) {
        super.init(frame: frame)
        wantsLayer = true
        layer?.cornerRadius = 6
        layer?.masksToBounds = true
        layer?.borderWidth = 1
        layer?.backgroundColor = Palette.gray(0.12).cgColor
        picture.contentsGravity = .resizeAspectFill
        picture.masksToBounds = true
        layer?.addSublayer(picture)
        addTrackingArea(NSTrackingArea(rect: .zero, options: [.mouseEnteredAndExited, .cursorUpdate, .activeAlways, .inVisibleRect],
                                       owner: self, userInfo: nil))
    }

    required init?(coder: NSCoder) { fatalError("not used") }

    func show(_ ref: PictureRef, edge: NSColor) {
        self.ref = ref
        layer?.borderColor = edge.cgColor
        let thumb = SimpleImages.shared.thumbnail(ref.key)
        if (picture.contents as! CGImage?) !== thumb { picture.contents = thumb }
    }

    override func layout() {
        super.layout()
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        let t = picture.transform
        picture.transform = CATransform3DIdentity
        picture.frame = bounds
        picture.transform = t
        CATransaction.commit()
    }

    private(set) var hovered = false
    private func setHover(_ on: Bool) {
        guard on != hovered else { return }
        hovered = on
        CATransaction.begin()
        CATransaction.setAnimationDuration(0.22)
        CATransaction.setAnimationTimingFunction(CAMediaTimingFunction(controlPoints: 0.2, 0.85, 0.25, 1))
        picture.transform = on ? CATransform3DMakeScale(Self.hoverScale, Self.hoverScale, 1) : CATransform3DIdentity
        CATransaction.commit()
    }

    override func mouseEntered(with event: NSEvent) { setHover(true); NSCursor.pointingHand.set() }
    override func mouseExited(with event: NSEvent) { setHover(false) }
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }
    private var pressed = false
    override func mouseDown(with event: NSEvent) { pressed = ImageLightbox.mayOpen }
    override func mouseUp(with event: NSEvent) {
        defer { pressed = false }
        guard pressed, bounds.contains(convert(event.locationInWindow, from: nil)) else { return }
        onOpen?(self)
    }
    /// Copy Image at the pointer (03.12), not the terminal's card.
    override func rightMouseDown(with event: NSEvent) {
        let key = ref.key
        PictureCopy.showCard(for: event, over: self) { (SimpleImages.shared.image(key), key) }
    }
    override func rightMouseUp(with event: NSEvent) {}
    func cursor(atWindowPoint point: NSPoint) -> NSCursor? { .pointingHand }
    override func resetCursorRects() { addCursorRect(bounds, cursor: .pointingHand) }
    override func cursorUpdate(with event: NSEvent) { NSCursor.pointingHand.set() }
    var pictureTransform: CATransform3D { picture.transform }
}

/// A picture of the conversation opened over the whole canvas: it grows out
/// of its place, the canvas dims behind it, and a click anywhere (or Esc, or
/// the wheel) sends it back where it came from.
@MainActor
final class ImageLightbox: NSView, CursorProviding {
    private let shade = NSView()
    private var picture = NSImageView()
    private var source: () -> NSRect?
    private var monitor: Any?
    private var closing = false
    private(set) static weak var current: ImageLightbox?
    static let duration: TimeInterval = 0.3
    /// When the last one was sent back: the same click must not open it again.
    private(set) static var closedAt = Date.distantPast
    /// A picture opens only when no lightbox is up and none was just closed by this click.
    static var mayOpen: Bool { current == nil && Date().timeIntervalSince(closedAt) > 0.4 }

    /// `from`: where the picture is now, in the window; `source` finds it
    /// again on the way back (the conversation may have moved meanwhile).
    @discardableResult
    static func show(_ image: NSImage, key: String? = nil, from rect: NSRect, in window: NSWindow,
                     source: @escaping () -> NSRect?) -> ImageLightbox? {
        show(gallery: [image], keys: [key], at: 0, from: rect, in: window) { _ in source() }
    }

    /// The pictures of one prompt: ← and → (keys or the buttons) go between
    /// them, the next one slides in and the last one drifts slower behind it.
    /// `keys`: each picture's key in SimpleImages, so Copy Image gives its own bytes.
    @discardableResult
    static func show(gallery images: [NSImage], keys: [String?] = [], at index: Int, from rect: NSRect, in window: NSWindow,
                     captions: [String] = [], source: @escaping (Int) -> NSRect?) -> ImageLightbox? {
        guard let content = window.contentView, images.indices.contains(index) else { return nil }
        current?.close()
        let box = ImageLightbox(frame: content.bounds, images: images, index: index, source: source)
        box.keys = keys
        box.captions = captions
        box.autoresizingMask = [.width, .height]
        content.addSubview(box)
        box.open(from: content.convert(rect, from: nil))
        current = box
        return box
    }

    private var images: [NSImage]
    private var keys: [String?] = []
    private(set) var index: Int
    private var gallerySource: (Int) -> NSRect?
    private let back = IconButton(symbol: "chevron.left", label: L("Previous picture"), motion: .none, pointSize: 17)
    private let forth = IconButton(symbol: "chevron.right", label: L("Next picture"), motion: .none, pointSize: 17)
    private let backDisc = NSView(), forthDisc = NSView()
    private let counter = NSTextField(labelWithString: "")
    /// "[Image #N]" under the picture, as the prompt marks it, the way a
    /// photo is signed in Telegram (30.11).
    private let caption = NSTextField(labelWithString: "")
    /// Under the caption: dark and see-through, white words on it, as Telegram
    /// signs a photo (30.11: dark words on orange read badly over a picture).
    private let captionPlate = NSView()
    /// "Image copied" for a moment at the top, as Telegram says it.
    private let notice = NSTextField(labelWithString: L("Image copied"))
    private let noticePlate = NSView()
    private var noticeHide: DispatchWorkItem?
    /// The Copy Image card over the picture: a click beside it closes only the card.
    private(set) weak var card: CardMenu?
    private var clickClosesCard = false
    private var rightKeepsOpen = false
    var captions: [String] = [] { didSet { placeChrome() } }
    var captionText: String { caption.isHidden ? "" : caption.stringValue }
    private var sliding = false

    private init(frame: NSRect, images: [NSImage], index: Int, source: @escaping (Int) -> NSRect?) {
        self.images = images
        self.index = index
        self.gallerySource = source
        self.source = { nil }
        let image = images[index]
        super.init(frame: frame)
        wantsLayer = true
        shade.wantsLayer = true
        shade.layer?.backgroundColor = Palette.shade.withAlphaComponent(0.8).cgColor
        shade.frame = bounds
        shade.autoresizingMask = [.width, .height]
        shade.alphaValue = 0
        addSubview(shade)
        picture.image = image
        picture.imageScaling = .scaleAxesIndependently
        picture.wantsLayer = true
        picture.layer?.cornerRadius = 6
        picture.layer?.masksToBounds = true
        addSubview(picture)
        self.source = { [unowned self] in self.gallerySource(self.index) }
        caption.font = .systemFont(ofSize: 14, weight: .medium)
        caption.textColor = Palette.ink
        caption.alignment = .center
        caption.alphaValue = 0
        captionPlate.wantsLayer = true
        captionPlate.layer?.backgroundColor = Palette.shade.withAlphaComponent(0.55).cgColor
        captionPlate.layer?.cornerRadius = 8
        captionPlate.alphaValue = 0
        addSubview(captionPlate)
        addSubview(caption)
        notice.font = .systemFont(ofSize: 13, weight: .medium)
        notice.textColor = Palette.ink
        notice.alignment = .center
        noticePlate.wantsLayer = true
        noticePlate.layer?.backgroundColor = Palette.shade.withAlphaComponent(0.55).cgColor
        noticePlate.layer?.cornerRadius = 8
        for v in [noticePlate, notice] {
            v.alphaValue = 0
            addSubview(v)
        }
        guard images.count > 1 else { return }
        for (disc, button, step) in [(backDisc, back, -1), (forthDisc, forth, 1)] {
            disc.wantsLayer = true
            disc.layer?.backgroundColor = Palette.ink.withAlphaComponent(0.12).cgColor
            disc.layer?.cornerRadius = 22
            disc.frame.size = NSSize(width: 44, height: 44)
            button.frame = disc.bounds
            button.autoresizingMask = [.width, .height]
            button.tint = Palette.ink
            button.onClick = { [weak self] in self?.go(step) }
            disc.addSubview(button)
            disc.alphaValue = 0
            addSubview(disc)
        }
        counter.font = .systemFont(ofSize: 13, weight: .medium)
        counter.textColor = Palette.ink.withAlphaComponent(0.85)
        counter.alignment = .center
        counter.alphaValue = 0
        addSubview(counter)
        placeChrome()
    }

    private func placeChrome() {
        let area = screenArea()
        let words = captions.indices.contains(index) ? captions[index] : ""
        caption.stringValue = words
        caption.isHidden = words.isEmpty
        captionPlate.isHidden = words.isEmpty
        caption.sizeToFit()
        let text = caption.frame.size
        let size = NSSize(width: ceil(text.width) + 24, height: ceil(text.height) + 10)
        // Above the counter when there is one, at the foot of the screen otherwise.
        let foot = area.minY + 14 + (images.count > 1 ? 30 : 0)
        captionPlate.frame = NSRect(x: (area.midX - size.width / 2).rounded(), y: foot, width: size.width, height: size.height)
        caption.frame = NSRect(x: captionPlate.frame.minX + 12, y: captionPlate.frame.minY + 5, width: ceil(text.width), height: ceil(text.height))
        notice.sizeToFit()
        let said = notice.frame.size
        noticePlate.frame = NSRect(x: (area.midX - (ceil(said.width) + 24) / 2).rounded(), y: area.maxY - 14 - ceil(said.height) - 10,
                                   width: ceil(said.width) + 24, height: ceil(said.height) + 10)
        notice.frame = NSRect(x: noticePlate.frame.minX + 12, y: noticePlate.frame.minY + 5, width: ceil(said.width), height: ceil(said.height))
        guard images.count > 1 else { return }
        backDisc.frame.origin = NSPoint(x: area.minX + 24, y: area.midY - 22)
        forthDisc.frame.origin = NSPoint(x: area.maxX - 24 - 44, y: area.midY - 22)
        counter.stringValue = "\(index + 1) / \(images.count)"
        counter.sizeToFit()
        counter.frame = NSRect(x: area.midX - 60, y: area.minY + 14, width: 120, height: counter.frame.height)
        back.isEnabled = index > 0
        forth.isEnabled = index < images.count - 1
    }

    override func layout() {
        super.layout()
        placeChrome()
    }

    /// The screen's visible part in this view.
    private func screenArea() -> NSRect {
        var area = bounds
        if let window, let screen = window.screen {
            area = convert(window.convertFromScreen(screen.visibleFrame), from: nil).intersection(bounds)
            if area.isEmpty { area = bounds }
        }
        return area
    }

    /// The next (1) or the previous (-1) picture.
    func go(_ step: Int) {
        let next = index + step
        guard !closing, !sliding, images.indices.contains(next) else { return }
        sliding = true
        let incoming = NSImageView()
        incoming.image = images[next]
        incoming.imageScaling = .scaleAxesIndependently
        incoming.wantsLayer = true
        incoming.layer?.cornerRadius = 6
        incoming.layer?.masksToBounds = true
        let target = openRect(for: images[next])
        incoming.frame = target.offsetBy(dx: CGFloat(step) * bounds.width, dy: 0)
        addSubview(incoming, positioned: .above, relativeTo: picture)
        let outgoing = picture
        index = next
        placeChrome()
        let reduce = NSWorkspace.shared.accessibilityDisplayShouldReduceMotion
        NSAnimationContext.runAnimationGroup({ ctx in
            ctx.duration = reduce ? 0 : 0.42
            ctx.timingFunction = CAMediaTimingFunction(controlPoints: 0.2, 0.85, 0.25, 1)
            incoming.animator().frame = target
            // The one leaving drifts a third as far: the parallax.
            outgoing.animator().frame = outgoing.frame.offsetBy(dx: -CGFloat(step) * bounds.width * 0.3, dy: 0)
            outgoing.animator().alphaValue = 0
        }, completionHandler: { [weak self] in
            MainActor.assumeIsolated {
                outgoing.removeFromSuperview()
                self?.sliding = false
            }
        })
        picture = incoming
    }

    required init?(coder: NSCoder) { fatalError("not used") }

    /// The picture shown now and its key, for Copy Image.
    var shownPicture: (image: NSImage?, key: String?) {
        (images.indices.contains(index) ? images[index] : nil, keys.indices.contains(index) ? keys[index] : nil)
    }

    /// ⌘C and the card's Copy Image: the picture shown now onto the pasteboard.
    @discardableResult
    func copyPicture() -> Bool {
        let p = shownPicture
        guard PictureCopy.copy(p.image, key: p.key) else { return false }
        say()
        return true
    }

    private func say() {
        noticeHide?.cancel()
        NSAnimationContext.runAnimationGroup { ctx in
            ctx.duration = 0.15
            notice.animator().alphaValue = 1
            noticePlate.animator().alphaValue = 1
        }
        let hide = DispatchWorkItem { [weak self] in
            guard let self else { return }
            NSAnimationContext.runAnimationGroup { ctx in
                ctx.duration = 0.3
                self.notice.animator().alphaValue = 0
                self.noticePlate.animator().alphaValue = 0
            }
        }
        noticeHide = hide
        DispatchQueue.main.asyncAfter(deadline: .now() + 1.4, execute: hide)
    }

    var noticeShown: Bool { notice.alphaValue > 0 }

    /// ⌘C while a picture is open copies it, before the terminal or the
    /// canvas behind can take the key (QeeplApplication.sendEvent).
    static func takeKey(_ event: NSEvent) -> Bool {
        guard event.type == .keyDown, let box = current, !box.closing, event.window === box.window,
              event.modifierFlags.intersection([.command, .option, .control, .shift]) == .command else { return false }
        // The C key in any layout: in Russian it types "с".
        let chars = event.charactersIgnoringModifiers?.lowercased() ?? ""
        guard chars == "c" || (event.keyCode == 8 && !chars.unicodeScalars.allSatisfy(\.isASCII)) else { return false }
        box.card?.close()
        box.copyPicture()
        return true
    }

    /// Copy Image at `point` (in this view).
    @discardableResult
    func showCard(at point: NSPoint) -> CardMenu? {
        guard let host = superview else { return nil }
        let rows = PictureCopy.cardRows(shortcut: "⌘C", copied: { [weak self] in self?.say() }) { [weak self] in
            self?.shownPicture ?? (nil, nil)
        }
        let made = CardMenu(rows: rows)
        made.show(in: host, at: host.convert(point, from: self))
        card = made
        return made
    }

    /// Where the picture stands open: as large as the screen allows with a
    /// margin, never larger than twice its own size.
    func openRect() -> NSRect { openRect(for: picture.image) }

    private func openRect(for image: NSImage?) -> NSRect {
        // Room for the arrows at the sides when there are several.
        var area = screenArea().insetBy(dx: images.count > 1 ? 96 : 40, dy: 40)
        if area.width <= 0 { area = screenArea() }
        let natural = image?.size ?? .zero
        guard natural.width > 0, natural.height > 0, area.width > 0, area.height > 0 else { return area }
        let scale = min(area.width / natural.width, area.height / natural.height, 2)
        let size = NSSize(width: (natural.width * scale).rounded(), height: (natural.height * scale).rounded())
        return NSRect(x: (area.midX - size.width / 2).rounded(), y: (area.midY - size.height / 2).rounded(),
                      width: size.width, height: size.height)
    }

    private func open(from start: NSRect) {
        picture.frame = start
        let target = openRect()
        let reduce = NSWorkspace.shared.accessibilityDisplayShouldReduceMotion
        NSAnimationContext.runAnimationGroup { ctx in
            ctx.duration = reduce ? 0 : Self.duration
            ctx.timingFunction = CAMediaTimingFunction(controlPoints: 0.2, 0.85, 0.25, 1)
            picture.animator().frame = target
            shade.animator().alphaValue = 1
            backDisc.animator().alphaValue = 1
            forthDisc.animator().alphaValue = 1
            counter.animator().alphaValue = 1
            caption.animator().alphaValue = 1
            captionPlate.animator().alphaValue = 1
        }
        monitor = NSEvent.addLocalMonitorForEvents(matching: [.keyDown, .scrollWheel, .magnify]) { [weak self] event in
            guard let self, event.window === self.window else { return event }
            if event.type == .keyDown {
                switch event.keyCode {
                case 123: self.go(-1); return nil
                case 124: self.go(1); return nil
                // Esc with the card up puts away only the card.
                case 53 where self.card.map({ !$0.isClosing }) == true: return event
                case 53: break
                default: return event
                }
            }
            self.close()
            return nil
        }
    }

    func close() {
        guard !closing else { return }
        closing = true
        if let monitor { NSEvent.removeMonitor(monitor) }
        monitor = nil
        if Self.current === self { Self.current = nil }
        Self.closedAt = Date()
        card?.close()
        let back = source().map { convert($0, from: nil) }
        let reduce = NSWorkspace.shared.accessibilityDisplayShouldReduceMotion
        NSAnimationContext.runAnimationGroup({ ctx in
            ctx.duration = reduce ? 0 : Self.duration * 0.85
            ctx.timingFunction = CAMediaTimingFunction(controlPoints: 0.3, 0, 0.2, 1)
            if let back { picture.animator().frame = back } else { picture.animator().alphaValue = 0 }
            shade.animator().alphaValue = 0
            backDisc.animator().alphaValue = 0
            forthDisc.animator().alphaValue = 0
            counter.animator().alphaValue = 0
            caption.animator().alphaValue = 0
            captionPlate.animator().alphaValue = 0
        }, completionHandler: { [weak self] in
            MainActor.assumeIsolated { self?.removeFromSuperview() }
        })
    }

    /// Every click on the canvas is the lightbox's while it is up, and while it
    /// flies back too: a click only closes it, nothing under it gets it
    /// (29.11: the press closed it and the release opened the tag under it again).
    override func hitTest(_ point: NSPoint) -> NSView? {
        guard frame.contains(point) else { return nil }
        // The arrows take their own clicks; everything else is the lightbox's.
        if !closing, images.count > 1 {
            let p = convert(point, from: superview)
            for (disc, button) in [(backDisc, back), (forthDisc, forth)] where disc.frame.contains(p) && button.isEnabled { return button }
        }
        return self
    }
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }
    override func mouseDown(with event: NSEvent) {
        // The card's own watch has just put it away; this click was for that.
        clickClosesCard = card != nil
        card = nil
    }
    override func mouseUp(with event: NSEvent) {
        if clickClosesCard { clickClosesCard = false; return }
        close()
    }
    /// A right click on the picture gives Copy Image (03.12), beside it the
    /// lightbox closes as before.
    override func rightMouseDown(with event: NSEvent) {
        let p = convert(event.locationInWindow, from: nil)
        let onPicture = !closing && picture.frame.contains(p)
        // With the card up, a right click beside it puts away only the card.
        rightKeepsOpen = onPicture || card != nil
        card = nil
        if onPicture { showCard(at: p) }
    }
    override func rightMouseUp(with event: NSEvent) {
        if rightKeepsOpen { rightKeepsOpen = false; return }
        close()
    }
    override func otherMouseDown(with event: NSEvent) {}
    override func otherMouseUp(with event: NSEvent) { close() }
    override func mouseDragged(with event: NSEvent) {}
    func cursor(atWindowPoint point: NSPoint) -> NSCursor? { .arrow }
    var pictureFrame: NSRect { picture.frame }
}
