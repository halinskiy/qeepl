import AppKit
import AVFoundation
import CoreText

/// A video from the chat for agents that read pictures but not video
/// (0.4.515): its frames on one picture, evenly through it, each with its
/// time in the corner.
enum TelegramMedia {
    /// How many frames, by length: about one a second for a short clip, at
    /// most eight.
    static func frameCount(seconds: Double) -> Int {
        guard seconds.isFinite, seconds > 0 else { return 0 }
        return min(8, max(1, Int(seconds.rounded(.up))))
    }

    /// Columns of the sheet: one row up to three frames, then two rows.
    static func columns(for count: Int) -> Int {
        count <= 3 ? max(count, 1) : (count + 1) / 2
    }

    /// Where the frames are taken: the middle of each equal part.
    static func times(seconds: Double, count: Int) -> [Double] {
        (0..<count).map { (Double($0) + 0.5) / Double(count) * seconds }
    }

    static func label(_ t: Double) -> String {
        let s = Int(t.rounded(.down))
        return String(format: "%d:%02d", s / 60, s % 60)
    }

    /// Writes the sheet as JPEG; false when the video has no picture.
    static func contactSheet(of video: URL, to out: URL) async -> Bool {
        let asset = AVURLAsset(url: video)
        guard let duration = try? await asset.load(.duration) else { return false }
        let seconds = duration.seconds
        let count = frameCount(seconds: seconds)
        guard count > 0 else { return false }
        let generator = AVAssetImageGenerator(asset: asset)
        generator.appliesPreferredTrackTransform = true
        generator.maximumSize = CGSize(width: 640, height: 640)
        let tolerance = CMTime(seconds: min(0.5, seconds / Double(count * 4)), preferredTimescale: 600)
        generator.requestedTimeToleranceBefore = tolerance
        generator.requestedTimeToleranceAfter = tolerance
        var frames: [(image: CGImage, at: Double)] = []
        for t in times(seconds: seconds, count: count) {
            if let (image, actual) = try? await generator.image(at: CMTime(seconds: t, preferredTimescale: 600)) {
                frames.append((image, actual.seconds.isFinite ? actual.seconds : t))
            }
        }
        guard let sheet = draw(frames) else { return false }
        return write(sheet, to: out)
    }

    /// The frames in a grid, 8 pt apart on black, each with its time.
    static func draw(_ frames: [(image: CGImage, at: Double)]) -> CGImage? {
        guard let first = frames.first else { return nil }
        let cols = columns(for: frames.count), rows = (frames.count + cols - 1) / cols
        let w = first.image.width, h = first.image.height, gap = 8
        let width = cols * w + (cols + 1) * gap, height = rows * h + (rows + 1) * gap
        guard let ctx = CGContext(data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: 0,
                                  space: CGColorSpace(name: CGColorSpace.sRGB)!,
                                  bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else { return nil }
        ctx.setFillColor(CGColor(srgbRed: 0, green: 0, blue: 0, alpha: 1)) // color: data (a sheet for agents, not themed UI)
        ctx.fill(CGRect(x: 0, y: 0, width: width, height: height))
        // Named font and plain colors: Core Text on macOS 26 crashes on
        // system fonts and catalog colors in attributes.
        let font = CTFontCreateWithName("Menlo-Bold" as CFString, CGFloat(max(14, h / 18)), nil)
        for (i, f) in frames.enumerated() {
            let col = i % cols, row = i / cols
            // Rows from the top: Core Graphics counts from the bottom.
            let rect = CGRect(x: gap + col * (w + gap), y: height - (row + 1) * (h + gap), width: w, height: h)
            ctx.draw(f.image, in: rect)
            let text = NSAttributedString(string: label(f.at), attributes: [
                kCTFontAttributeName as NSAttributedString.Key: font,
                kCTForegroundColorAttributeName as NSAttributedString.Key: CGColor(srgbRed: 1, green: 1, blue: 1, alpha: 1), // color: data
            ])
            let line = CTLineCreateWithAttributedString(text)
            let bounds = CTLineGetImageBounds(line, ctx)
            let pad = CGFloat(6)
            let box = CGRect(x: rect.minX + 8, y: rect.maxY - 8 - bounds.height - 2 * pad,
                             width: bounds.width + 2 * pad, height: bounds.height + 2 * pad)
            ctx.setFillColor(CGColor(srgbRed: 0, green: 0, blue: 0, alpha: 0.6)) // color: data
            ctx.addPath(CGPath(roundedRect: box, cornerWidth: 6, cornerHeight: 6, transform: nil))
            ctx.fillPath()
            ctx.textPosition = CGPoint(x: box.minX + pad - bounds.minX, y: box.minY + pad - bounds.minY)
            CTLineDraw(line, ctx)
        }
        return ctx.makeImage()
    }

    static func write(_ image: CGImage, to url: URL) -> Bool {
        let rep = NSBitmapImageRep(cgImage: image)
        guard let data = rep.representation(using: .jpeg, properties: [.compressionFactor: 0.8]) else { return false }
        return (try? data.write(to: url)) != nil
    }
}
