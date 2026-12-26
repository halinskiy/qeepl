import AppKit

/// Draws "[ ]" / "[x]" runs (made transparent by NotePane) as Apple-Notes
/// circles: a dark ring when open, a green disc with a check when done.
/// Drawing reads the text through `storage.mutableString`: `storage.string`
/// copied the whole note for every field drawn, 15 times a second while a
/// spinner turns (0.4.171).
final class NoteLayoutManager: NSLayoutManager {
    /// Character index of the circle under the pointer: drawn as a cross.
    var hoveredCheckbox: Int?
    /// Line start of the archive row under the pointer: drawn lit (0.4.104).
    var hoveredArchive: Int?
    /// A comment block's speaker turns with their confirmed state (0.4.105).
    var fieldRuns: ((_ block: NSRange) -> [NotePane.FieldRun])?
    /// The colour of the input box of the Claude docked to this note; nil grey.
    var replyLine: (() -> NSColor?)?
    /// The answer row under the pointer (its first character): it tints.
    var hoveredInput: Int?
    /// When a task was last touched, short, by its text: shown under the pointer (0.4.185).
    var taskTime: ((_ key: String) -> String?)?
    /// How open a task's quiet field is (0.4.185).
    var revealProgress: ((_ key: String) -> CGFloat)?
    /// Task lines whose quiet field is open or closing, and how far.
    var revealedTasks: (() -> [(taskLine: Int, p: CGFloat)])?
    /// Start of the task line under the pointer: tinted, its time at the right.
    var hoveredTask: Int?
    /// How far each task badge is open (line start -> 0 circle ... 1 words), 0.4.193.
    var badgeOpen: [Int: CGFloat] = [:]
    /// The note's paper: an open badge covers the task text under it.
    var paper: (() -> NSColor?)?
    var taskEstimate: ((_ key: String) -> TaskEstimate?)?
    /// The note is written in Russian: the bar speaks it too.
    var russian = false

    /// The drawn archive row for the header line starting at `lineStart`,
    /// in text container coordinates: what is lit, clicked and pointed at.
    func archiveRowRect(lineStart: Int, in container: NSTextContainer) -> NSRect {
        if let storage = textStorage, lineStart < storage.length,
           let badge = storage.attribute(.noteTaskBadge, at: lineStart, effectiveRange: nil) as? NoteBadge {
            // A task's badge: at the right end of its first line, level with the circle.
            let glyph = glyphIndexForCharacter(at: lineStart)
            let fragment = lineFragmentRect(forGlyphAt: glyph, effectiveRange: nil)
            let cy = Self.markMiddle(baseline: fragment.minY + location(forGlyphAt: glyph).y, font: NotePane.bodyFont)
            let width = badge.width(open: badgeOpen[lineStart] ?? 0)
            return NSRect(x: container.size.width - container.lineFragmentPadding - width,
                          y: cy - NoteBadge.height / 2, width: width, height: NoteBadge.height)
        }
        let glyph = glyphIndexForCharacter(at: lineStart)
        var rect = lineFragmentRect(forGlyphAt: glyph, effectiveRange: nil)
        rect.origin.y += NotePane.archiveGapBefore
        rect.size.height -= NotePane.archiveGapBefore + NotePane.archiveGapAfter + 3.5
        let pad = NotePane.archivePad
        return NSRect(x: container.lineFragmentPadding, y: rect.minY - pad,
                      width: container.size.width - 2 * container.lineFragmentPadding,
                      height: rect.height + 2 * pad)
    }

    override func drawBackground(forGlyphRange glyphsToShow: NSRange, at origin: NSPoint) {
        super.drawBackground(forGlyphRange: glyphsToShow, at: origin)
        guard let storage = textStorage, let container = textContainers.first, storage.length > 0 else { return }
        let chars = characterRange(forGlyphRange: glyphsToShow, actualGlyphRange: nil)
        let ink = (storage.attribute(.foregroundColor, at: 0, effectiveRange: nil) as? NSColor) ?? (NotePane.darkNotes ? Palette.ink : Palette.shade).withAlphaComponent(0.85)
        drawHover(storage: storage, container: container, origin: origin, ink: ink)
        drawInlineFields(storage: storage, container: container, chars: chars, origin: origin, ink: ink)
        drawArchiveRows(storage: storage, container: container, chars: chars, origin: origin, ink: ink)
        drawServiceBlocks(storage: storage, container: container, chars: chars, origin: origin, ink: ink)
        drawEstimates(storage: storage, container: container, chars: chars, origin: origin, ink: ink)
        var seen = Set<Int>()
        storage.enumerateAttribute(.noteComment, in: chars) { value, range, _ in
            guard let id = value as? Int, !seen.contains(id) else { return }
            seen.insert(id)
            // A quiet line under its task has no frame (0.4.185): `drawInlineFields`.
            guard storage.attribute(.noteInlineField, at: range.location, effectiveRange: nil) == nil else { return }
            var block = NSRange()
            _ = storage.attribute(.noteComment, at: range.location, longestEffectiveRange: &block,
                                  in: NSRange(location: 0, length: storage.length))
            let glyphs = glyphRange(forCharacterRange: block, actualCharacterRange: nil)
            var rect = NSRect.null
            enumerateLineFragments(forGlyphRange: glyphs) { lineRect, _, _, _, _ in rect = rect.union(lineRect) }
            guard !rect.isNull else { return }
            let runs = fieldRuns?(block) ?? []
            let thread = runs.contains(where: \.agent)
            let edge = thread ? NotePane.threadPad : 0
            rect.origin.y += NotePane.fieldGapBefore + edge
            // The last line of the text has no paragraph spacing after it
            // (no newline ends it): the Reply row dropped out of the frame.
            let endsLine = NSMaxRange(block) > 0 && (storage.mutableString as NSString).character(at: NSMaxRange(block) - 1) == 0x0A
            let after = endsLine ? NotePane.fieldGapAfter + edge : 0
            rect.size.height -= NotePane.fieldGapBefore + edge + after + NotePane.fieldLineSpacing
            let left = container.lineFragmentPadding
            let field = NSRect(x: origin.x + left, y: origin.y + rect.minY - NotePane.fieldPad - edge,
                               width: container.size.width - left - container.lineFragmentPadding,
                               height: rect.height + 2 * (NotePane.fieldPad + edge))
            let path = NSBezierPath(roundedRect: field, xRadius: 10, yRadius: 10)
            let fieldFill = ink.withAlphaComponent(NotePane.darkNotes ? 0.09 : 0.05)
            // A thread fills only the person's rows; the agent's stay clear
            // inside the frame.
            if !thread {
                fieldFill.setFill()
                path.fill()
            }
            let font = NotePane.commentFont
            let lineHeight = font.ascender - font.descender
            if thread {
                // A thread as a chat in one column (0.4.127): each
                // speaker turn a bubble right of its avatar, the agent's warm,
                // the person's blue; the answer line still empty is an outline.
                NSGraphicsContext.saveGraphicsState()
                path.addClip()
                let bubbleLeft = field.minX + 12 + NotePane.avatarSize + 4
                for (r, run) in runs.enumerated() {
                    let top = r == 0 ? field.minY
                        : origin.y + lineFragmentRect(forGlyphAt: glyphIndexForCharacter(at: run.range.location), effectiveRange: nil).minY
                    let bottom = r == runs.count - 1 ? field.maxY
                        : origin.y + lineFragmentRect(forGlyphAt: glyphIndexForCharacter(at: runs[r + 1].range.location), effectiveRange: nil).minY
                    // The same gap to the frame on every side and between
                    // bubbles (0.4.132; was 4 at the top and bottom, 6 at the side).
                    let gap = NotePane.bubbleGap
                    let inTop: CGFloat = r == 0 ? gap : gap / 2, inBottom: CGFloat = r == runs.count - 1 ? gap : gap / 2
                    let bubble = NSRect(x: bubbleLeft, y: top + inTop, width: field.maxX - gap - bubbleLeft,
                                        height: bottom - top - inTop - inBottom)
                    // The answer being written, empty or not yet sent, looks
                    // like Claude's input box (0.4.241): a rule above and
                    // below in the colour of the docked terminal's box, ❯
                    // where the avatar was. A sent answer is a gray bubble.
                    let input = NotePane.isInputRun(run, last: r == runs.count - 1)
                    if input {
                        // One rule above, as Claude's box has, lower than the
                        // bubble's top: air between it and the words above;
                        // as far from the frame on the left as on the right.
                        let x0 = field.minX + gap, x1 = field.maxX - gap
                        let lineY = bubble.minY + NotePane.inputLineGap
                        let hovered = hoveredInput == run.range.location
                        if hovered {
                            // Bottom corners rounded like the frame around it.
                            ink.withAlphaComponent(NotePane.darkNotes ? 0.05 : 0.04).setFill()
                            let r: CGFloat = 6
                            let shade = NSBezierPath()
                            let rect = NSRect(x: x0, y: lineY, width: x1 - x0, height: bubble.maxY - lineY)
                            shade.move(to: NSPoint(x: rect.minX, y: rect.minY))
                            shade.line(to: NSPoint(x: rect.maxX, y: rect.minY))
                            shade.line(to: NSPoint(x: rect.maxX, y: rect.maxY - r))
                            shade.appendArc(withCenter: NSPoint(x: rect.maxX - r, y: rect.maxY - r), radius: r, startAngle: 0, endAngle: 90)
                            shade.line(to: NSPoint(x: rect.minX + r, y: rect.maxY))
                            shade.appendArc(withCenter: NSPoint(x: rect.minX + r, y: rect.maxY - r), radius: r, startAngle: 90, endAngle: 180)
                            shade.close()
                            shade.fill()
                        }
                        let tint = replyLine?() ?? ink.withAlphaComponent(NotePane.darkNotes ? 0.24 : 0.2)
                        (hovered ? tint.withAlphaComponent(min(1, tint.alphaComponent * 1.8)) : tint).setFill()
                        NSRect(x: x0, y: lineY, width: x1 - x0, height: 1).fill()
                    } else {
                        (run.agent ? NotePane.agentBubble(dark: NotePane.darkNotes) : NotePane.personBubble(dark: NotePane.darkNotes)).setFill()
                        NSBezierPath(roundedRect: bubble, xRadius: 10, yRadius: 10).fill()
                    }
                    let lastPerson = input && r > 0
                    let cy = top + NotePane.fieldPad + (r == 0 ? edge : 0) + (run.agent ? NotePane.agentRowExtra : 0)
                        + (lastPerson ? NotePane.inputLineGap + NotePane.inputPad : 0) + lineHeight / 2
                    if input {
                        drawInputMark(at: NSPoint(x: field.minX + gap + 9, y: cy), ink: ink)
                    } else {
                        drawAvatar(agent: run.agent, at: NSPoint(x: field.minX + 12 + NotePane.avatarSize / 2, y: cy), ink: ink)
                    }
                    if let mark = run.mark { drawFieldMark(mark, field: field, centerY: cy, ink: ink) }
                }
                NSGraphicsContext.restoreGraphicsState()
                // Answer options: a radio inside the agent's bubble, before each.
                let text = storage.mutableString as NSString
                storage.enumerateAttribute(.noteOption, in: block) { value, range, _ in
                    guard let state = value as? Int else { return }
                    // Lines with the same state come as one range: one radio each.
                    text.enumerateSubstrings(in: range, options: [.byLines, .substringNotRequired]) { _, lineRange, _, _ in
                        let glyph = self.glyphIndexForCharacter(at: lineRange.location)
                        let fragment = self.lineFragmentRect(forGlyphAt: glyph, effectiveRange: nil)
                        let baseline = origin.y + fragment.minY + self.location(forGlyphAt: glyph).y
                        let cy = Self.markMiddle(baseline: baseline, font: font)
                        self.drawRadio(at: NSPoint(x: field.minX + NotePane.commentInset + NotePane.avatarSpace + 8, y: cy),
                                       chosen: state & 1 != 0, recommended: state & 2 != 0, stale: state & 12 != 0, ink: ink,
                                       waiting: storage.attribute(.notePollPending, at: block.location, effectiveRange: nil) != nil)
                    }
                }
            } else if let mark = runs.first?.mark {
                // Level with the first line (the middle of a one-line field).
                let cy = min(field.midY, field.minY + NotePane.fieldPad + lineHeight / 2)
                drawFieldMark(mark, field: field, centerY: cy, ink: ink)
            }
            // The frame, its colour set here: 0.4.105 lost this line, plain
            // fields went without a frame and threads were stroked black.
            if storage.attribute(.notePollPending, at: block.location, effectiveRange: nil) != nil {
                // A poll waiting for the person breathes orange (0.4.161).
                let phase = (sin(CACurrentMediaTime() * 2 * .pi / 1.6) + 1) / 2
                let glow = NSBezierPath(roundedRect: field.insetBy(dx: -2.5, dy: -2.5), xRadius: 12.5, yRadius: 12.5)
                NotePane.pollOrange.withAlphaComponent(0.28 * phase).setStroke()
                glow.lineWidth = 5
                glow.stroke()
                NotePane.pollOrange.withAlphaComponent(0.65 + 0.35 * phase).setStroke()
                path.lineWidth = 2
                path.stroke()
            } else {
                ink.withAlphaComponent(NotePane.darkNotes ? 0.16 : 0.13).setStroke()
                path.lineWidth = 1
                path.stroke()
            }
        }
    }

    /// Under the task in work: a thin bar, time
    /// against the top of the estimate; its time at the left, the estimate
    /// at the right; orange past the estimate (0.4.164).
    private func drawEstimates(storage: NSTextStorage, container: NSTextContainer, chars: NSRange, origin: NSPoint, ink: NSColor) {
        guard let taskEstimate else { return }
        var done = Set<Int>()
        storage.enumerateAttribute(.noteEstimate, in: chars) { value, range, _ in
            guard let key = value as? String, let e = taskEstimate(key) else { return }
            var whole = NSRange()
            _ = storage.attribute(.noteEstimate, at: range.location, longestEffectiveRange: &whole,
                                  in: NSRange(location: 0, length: storage.length))
            guard !done.contains(whole.location) else { return }
            done.insert(whole.location)
            guard storage.attribute(.noteHidden, at: whole.location, effectiveRange: nil) == nil else { return }
            // The task's last line (a long one wraps).
            var last = NSMaxRange(whole) - 1
            let text = storage.mutableString as NSString
            while last > whole.location, text.character(at: last) == 0x0A { last -= 1 }
            let used = lineFragmentUsedRect(forGlyphAt: glyphIndexForCharacter(at: last), effectiveRange: nil)
            let left = origin.x + container.lineFragmentPadding + NotePane.fieldIndent
            let right = origin.x + container.size.width - container.lineFragmentPadding
            guard right - left > 40 else { return }
            let now = Date()
            let over = e.isOver(at: now)
            let barH: CGFloat = 4
            let top = origin.y + used.maxY + 5
            let track = NSRect(x: left, y: top, width: right - left, height: barH)
            ink.withAlphaComponent(NotePane.darkNotes ? 0.14 : 0.10).setFill()
            NSBezierPath(roundedRect: track, xRadius: barH / 2, yRadius: barH / 2).fill()
            let fill = NSRect(x: left, y: top, width: max(barH, track.width * CGFloat(e.fraction(at: now))), height: barH)
            (over ? NotePane.pollOrange : NotePane.agentColor).setFill()
            NSBezierPath(roundedRect: fill, xRadius: barH / 2, yRadius: barH / 2).fill()
            let quiet = ink.withAlphaComponent(NotePane.darkNotes ? 0.45 : 0.48)
            let leftText = e.elapsedLabel(at: now, russian: russian) as NSString
            leftText.draw(at: NSPoint(x: left, y: top + barH + 4),
                          withAttributes: [.font: NotePane.metaFont,
                                           .foregroundColor: over ? (NotePane.darkNotes ? NotePane.pollOrange : Palette.action(light: true)) : quiet])
            let rightText = e.estimateLabel(russian: russian) as NSString
            let attrs: [NSAttributedString.Key: Any] = [.font: NotePane.metaFont, .foregroundColor: quiet]
            let w = rightText.size(withAttributes: attrs).width
            let leftW = leftText.size(withAttributes: [.font: NotePane.metaFont]).width
            if right - w > left + leftW + 12 {
                rightText.draw(at: NSPoint(x: right - w, y: top + barH + 4), withAttributes: attrs)
            }
        }
    }

    /// An answer option's radio: a ring, green when the agent recommends
    /// it, a blue dot when it is the person's answer (0.4.116).
    private func drawRadio(at c: NSPoint, chosen: Bool, recommended: Bool, stale: Bool = false, ink: NSColor, waiting: Bool = false) {
        let d: CGFloat = 16
        let ring = NSBezierPath(ovalIn: NSRect(x: c.x - d / 2 + 0.75, y: c.y - d / 2 + 0.75, width: d - 1.5, height: d - 1.5))
        ring.lineWidth = 1.5
        let blue = NotePane.agentColor
        // A question asked again later: grey rings, an old pick a grey dot.
        let pick = stale ? ink.withAlphaComponent(0.3) : blue
        let open = waiting ? NotePane.pollOrange : ink.withAlphaComponent(0.45)
        (stale ? ink.withAlphaComponent(0.22) : chosen ? blue : recommended ? Palette.success.dark : open).setStroke()
        ring.stroke()
        if chosen {
            pick.setFill()
            NSBezierPath(ovalIn: NSRect(x: c.x - 4, y: c.y - 4, width: 8, height: 8)).fill()
        }
    }

    /// Claude's mark: a burst of rounded rays of uneven length, terracotta.
    static let claudeRays: [CGFloat] = [1.0, 0.74, 0.94, 0.7, 0.98, 0.8, 0.9, 0.7, 1.0, 0.78, 0.9, 0.73]

    static func drawClaudeMark(center c: NSPoint, size d: CGFloat) {
        let rays = NSBezierPath()
        rays.lineWidth = d * 0.105
        rays.lineCapStyle = .round
        let r = d / 2 - rays.lineWidth / 2
        for (i, length) in claudeRays.enumerated() {
            let a = CGFloat(i) / CGFloat(claudeRays.count) * 2 * .pi + 0.12
            rays.move(to: NSPoint(x: c.x + cos(a) * r * 0.2, y: c.y + sin(a) * r * 0.2))
            rays.line(to: NSPoint(x: c.x + cos(a) * r * length, y: c.y + sin(a) * r * length))
        }
        Palette.claudeBrand.setStroke()
        rays.stroke()
    }

    /// The agent's own notes: a dashed frame, the title on its top line, a
    /// divider under it when the note goes on (0.4.105).
    private func drawServiceBlocks(storage: NSTextStorage, container: NSTextContainer, chars: NSRange,
                                   origin: NSPoint, ink: NSColor) {
        var seen = Set<Int>()
        let all = NSRange(location: 0, length: storage.length)
        storage.enumerateAttribute(.noteService, in: chars) { value, range, _ in
            guard let id = value as? Int, !seen.contains(id) else { return }
            seen.insert(id)
            var block = NSRange()
            _ = storage.attribute(.noteService, at: range.location, longestEffectiveRange: &block, in: all)
            let title = (storage.attribute(.noteServiceLabel, at: block.location, effectiveRange: nil) as? String) ?? ""
            let ns = storage.mutableString as NSString
            let labelLine = ns.lineRange(for: NSRange(location: block.location, length: 0))
            let labelRect = lineFragmentUsedRect(forGlyphAt: glyphIndexForCharacter(at: labelLine.location), effectiveRange: nil)
            let lastLine = ns.lineRange(for: NSRange(location: max(block.location, NSMaxRange(block) - 1), length: 0))
            // The last fragment of a wrapped line carries its spacing.
            let lastFragment = lineFragmentRect(forGlyphAt: glyphIndexForCharacter(at: max(lastLine.location, NSMaxRange(lastLine) - 1)), effectiveRange: nil)
            let hasContent = lastLine.location != labelLine.location
            let top = origin.y + labelRect.midY
            let bottom = hasContent
                ? origin.y + lastFragment.maxY - NotePane.fieldLineSpacing
                    - (ns.character(at: NSMaxRange(lastLine) - 1) == 0x0A ? NotePane.serviceGapAfter : 0)
                : top + 2 * NotePane.servicePad
            let left = origin.x + container.lineFragmentPadding
            let frame = NSRect(x: left, y: top, width: container.size.width - 2 * container.lineFragmentPadding, height: bottom - top)

            let attrs: [NSAttributedString.Key: Any] = [.font: NotePane.serviceLabelFont, .kern: 1.0,
                                                        .foregroundColor: ink.withAlphaComponent(0.45)]
            let size = (title as NSString).size(withAttributes: attrs)
            let labelX = frame.minX + 18
            let gapStart = labelX - 6, gapEnd = min(labelX + size.width + 6, frame.maxX - 14)
            let r = frame.insetBy(dx: 0.5, dy: 0.5), rad: CGFloat = 10
            let path = NSBezierPath()
            path.move(to: NSPoint(x: gapEnd, y: r.minY))
            path.line(to: NSPoint(x: r.maxX - rad, y: r.minY))
            path.appendArc(withCenter: NSPoint(x: r.maxX - rad, y: r.minY + rad), radius: rad, startAngle: 270, endAngle: 360)
            path.line(to: NSPoint(x: r.maxX, y: r.maxY - rad))
            path.appendArc(withCenter: NSPoint(x: r.maxX - rad, y: r.maxY - rad), radius: rad, startAngle: 0, endAngle: 90)
            path.line(to: NSPoint(x: r.minX + rad, y: r.maxY))
            path.appendArc(withCenter: NSPoint(x: r.minX + rad, y: r.maxY - rad), radius: rad, startAngle: 90, endAngle: 180)
            path.line(to: NSPoint(x: r.minX, y: r.minY + rad))
            path.appendArc(withCenter: NSPoint(x: r.minX + rad, y: r.minY + rad), radius: rad, startAngle: 180, endAngle: 270)
            path.line(to: NSPoint(x: gapStart, y: r.minY))
            path.lineWidth = 1
            path.setLineDash([4, 3], count: 2, phase: 0)
            ink.withAlphaComponent(NotePane.darkNotes ? 0.32 : 0.28).setStroke()
            path.stroke()
            (title as NSString).draw(at: NSPoint(x: labelX, y: top - size.height / 2), withAttributes: attrs)

            // Something below (tasks, the archive row): a hairline between.
            let rest = ns.substring(from: NSMaxRange(block))
            if rest.contains(where: { !$0.isWhitespace && $0 != "%" }) {
                ink.withAlphaComponent(NotePane.darkNotes ? 0.12 : 0.10).setFill()
                NSRect(x: frame.minX, y: bottom + (NotePane.serviceGapAfter + NotePane.fieldLineSpacing) / 2, width: frame.width, height: 1).fill(using: .sourceOver)
            }
        }
    }

    /// The answer row's ❯, as in front of Claude's input box.
    private func drawInputMark(at center: NSPoint, ink: NSColor) {
        let font = NSFont.systemFont(ofSize: 15, weight: .medium)
        let attrs: [NSAttributedString.Key: Any] = [.font: font, .foregroundColor: ink.withAlphaComponent(0.6)]
        let mark = "❯" as NSString
        let size = mark.size(withAttributes: attrs)
        mark.draw(at: NSPoint(x: center.x - size.width / 2, y: center.y - size.height / 2), withAttributes: attrs)
    }

    /// The agent's avatar: Claude's mark, no disc (0.4.110); the person's: a
    /// grey disc with their initial or a silhouette.
    private func drawAvatar(agent: Bool, at center: NSPoint, ink: NSColor) {
        let d = NotePane.avatarSize
        if agent {
            Self.drawClaudeMark(center: center, size: d)
            return
        }
        let disc = NSRect(x: center.x - d / 2, y: center.y - d / 2, width: d, height: d)
        (agent ? NotePane.agentColor : ink.withAlphaComponent(0.16)).setFill()
        NSBezierPath(ovalIn: disc).fill()
        let color = agent ? (NotePane.darkNotes ? Palette.neutral(0x1C1D1F) : Palette.ink) : ink
        guard let initial = agent ? "C" : NotePane.personInitial else {
            // Head and shoulders.
            ink.withAlphaComponent(0.75).setFill()
            NSBezierPath(ovalIn: NSRect(x: center.x - 3.2, y: center.y - 5.6, width: 6.4, height: 6.4)).fill()
            let body = NSBezierPath()
            body.move(to: NSPoint(x: center.x - 5.6, y: center.y + 6))
            body.curve(to: NSPoint(x: center.x + 5.6, y: center.y + 6),
                       controlPoint1: NSPoint(x: center.x - 5.6, y: center.y + 0.6),
                       controlPoint2: NSPoint(x: center.x + 5.6, y: center.y + 0.6))
            body.close()
            body.fill()
            return
        }
        let letter = initial as NSString
        let attrs: [NSAttributedString.Key: Any] = [.font: NSFont.systemFont(ofSize: 11, weight: .bold), .foregroundColor: color]
        let size = letter.size(withAttributes: attrs)
        letter.draw(at: NSPoint(x: center.x - size.width / 2, y: center.y - size.height / 2), withAttributes: attrs)
    }

    /// Green disc with a tick: confirmed and written. Red disc with a cross:
    /// a write failed. A faint ring with a tick: on its way to the page.
    func drawFieldMark(_ mark: NotePane.FieldMark, field: NSRect, centerY cy: CGFloat, ink: NSColor) {
        let d = NotePane.fieldMarkSize
        let circle = NSRect(x: field.maxX - NotePane.fieldMarkInset - d, y: cy - d / 2, width: d, height: d)
        let onDisc = NotePane.darkNotes ? Palette.neutral(0x1C1D1F) : Palette.ink
        let glyph = NSBezierPath()
        glyph.lineWidth = 1.8
        glyph.lineCapStyle = .round
        glyph.lineJoinStyle = .round
        switch mark {
        case .saved, .sending:
            glyph.move(to: NSPoint(x: circle.minX + d * 0.28, y: circle.midY + d * 0.02))
            glyph.line(to: NSPoint(x: circle.minX + d * 0.44, y: circle.midY + d * 0.18))
            glyph.line(to: NSPoint(x: circle.minX + d * 0.73, y: circle.midY - d * 0.17))
        case .failed:
            let a = d * 0.32, b = d * 0.68
            glyph.move(to: NSPoint(x: circle.minX + a, y: circle.minY + a))
            glyph.line(to: NSPoint(x: circle.minX + b, y: circle.minY + b))
            glyph.move(to: NSPoint(x: circle.minX + b, y: circle.minY + a))
            glyph.line(to: NSPoint(x: circle.minX + a, y: circle.minY + b))
        }
        switch mark {
        case .saved:
            Palette.success.dark.setFill()
            NSBezierPath(ovalIn: circle).fill()
            onDisc.setStroke()
        case .failed:
            Palette.error.dark.setFill()
            NSBezierPath(ovalIn: circle).fill()
            onDisc.setStroke()
        case .sending:
            let ring = NSBezierPath(ovalIn: circle.insetBy(dx: 0.75, dy: 0.75))
            ring.lineWidth = 1.5
            ink.withAlphaComponent(0.35).setStroke()
            ring.stroke()
        }
        glyph.stroke()
    }

    override func drawGlyphs(forGlyphRange glyphsToShow: NSRange, at origin: NSPoint) {
        guard let storage = textStorage, let container = textContainers.first else {
            super.drawGlyphs(forGlyphRange: glyphsToShow, at: origin)
            return
        }
        let chars = characterRange(forGlyphRange: glyphsToShow, actualGlyphRange: nil)
        // Only the visible text: a folded Done keeps its thousands of lines in
        // the text at 0.5 pt and clear, and drawing them on every keystroke
        // was a sixth of the main thread while typing (0.4.212).
        var shown: [NSRange] = []
        storage.enumerateAttribute(.noteHidden, in: chars, options: []) { value, range, _ in
            guard value == nil else { return }
            let part = NSIntersectionRange(glyphRange(forCharacterRange: range, actualCharacterRange: nil), glyphsToShow)
            if part.length > 0 { shown.append(part) }
        }
        for part in shown { super.drawGlyphs(forGlyphRange: part, at: origin) }
        let ink = (storage.length > 0 ? storage.attribute(.foregroundColor, at: 0, effectiveRange: nil) as? NSColor : nil)
            ?? (NotePane.darkNotes ? Palette.ink : Palette.shade).withAlphaComponent(0.85)
        // Badges opening under the pointer, over the task text (0.4.193).
        for (start, p) in badgeOpen where p > 0.01 && NSLocationInRange(start, chars) && start < storage.length {
            guard let badge = storage.attribute(.noteTaskBadge, at: start, effectiveRange: nil) as? NoteBadge,
                  storage.attribute(.noteHidden, at: start, effectiveRange: nil) == nil else { continue }
            let rect = archiveRowRect(lineStart: start, in: container).offsetBy(dx: origin.x, dy: origin.y)
            drawBadge(rect, badge, lit: hoveredArchive == start, ink: ink, open: p, tinted: hoveredTask == start)
        }
        // A section's task count, quiet after its title (0.4.122).
        storage.enumerateAttribute(.noteSectionCount, in: chars) { value, range, _ in
            guard let count = value as? Int, range.length > 0 else { return }
            let glyphs = glyphRange(forCharacterRange: range, actualCharacterRange: nil)
            let rect = boundingRect(forGlyphRange: glyphs, in: container)
            let font = NotePane.headingFont
            let glyph = glyphs.location
            let fragment = lineFragmentRect(forGlyphAt: glyph, effectiveRange: nil)
            let baseline = origin.y + fragment.minY + location(forGlyphAt: glyph).y
            let label = "\(count)" as NSString
            let attrs: [NSAttributedString.Key: Any] = [.font: font, .foregroundColor: ink.withAlphaComponent(0.32)]
            label.draw(at: NSPoint(x: origin.x + rect.maxX + 9, y: baseline - font.ascender), withAttributes: attrs)
        }
        storage.enumerateAttribute(.noteCommentEmpty, in: chars) { value, range, _ in
            guard let placeholder = value as? String else { return }
            let glyph = glyphIndexForCharacter(at: range.location)
            let line = lineFragmentRect(forGlyphAt: glyph, effectiveRange: nil)
            let baseline = line.minY + origin.y + location(forGlyphAt: glyph).y
            let font = NotePane.commentFont
            let x = origin.x + (textContainers.first?.lineFragmentPadding ?? 5)
                + (placeholder == "Comment" ? NotePane.commentInset : NotePane.inputTextIndent)
            (L(placeholder) as NSString).draw(at: NSPoint(x: x, y: baseline - font.ascender),
                                         withAttributes: [.font: font, .foregroundColor: ink.withAlphaComponent(0.4)])
        }
        storage.enumerateAttribute(.noteCheckbox, in: chars) { value, range, _ in
            guard let state = value as? String else { return }
            let checked = state == "x"
            let glyphs = glyphRange(forCharacterRange: range, actualCharacterRange: nil)
            var rect = boundingRect(forGlyphRange: glyphs, in: container)
            rect.origin.x += origin.x
            rect.origin.y += origin.y
            let fragment = lineFragmentRect(forGlyphAt: glyphs.location, effectiveRange: nil)
            let d: CGFloat = 17
            let font = NotePane.bodyFont
            // Centre on the text's capitals, not the line box (which
            // includes line spacing below), from the baseline the line really
            // has: a task with a poll stands lower in its line.
            let baseline = fragment.minY + origin.y + location(forGlyphAt: glyphs.location).y
            let cy = Self.markMiddle(baseline: baseline, font: font)
            let circle = NSRect(x: rect.minX + 1, y: cy - d / 2, width: d, height: d)
            if hoveredCheckbox == range.location {
                // Delete affordance: a white disc with a black cross; on a
                // light card it keeps a ring a little darker than an open one.
                Palette.ink.setFill()
                NSBezierPath(ovalIn: circle).fill()
                if !NotePane.darkNotes {
                    let ring = NSBezierPath(ovalIn: circle.insetBy(dx: 0.75, dy: 0.75))
                    ring.lineWidth = 1.5
                    ink.withAlphaComponent(0.7).setStroke()
                    ring.stroke()
                }
                let cross = NSBezierPath()
                let a = d * 0.33, b = d * 0.67
                cross.move(to: NSPoint(x: circle.minX + a, y: circle.minY + a))
                cross.line(to: NSPoint(x: circle.minX + b, y: circle.minY + b))
                cross.move(to: NSPoint(x: circle.minX + b, y: circle.minY + a))
                cross.line(to: NSPoint(x: circle.minX + a, y: circle.minY + b))
                cross.lineWidth = 1.8
                cross.lineCapStyle = .round
                Palette.neutral(0x111111).setStroke()
                cross.stroke()
            } else if checked {
                Palette.success.dark.setFill()
                NSBezierPath(ovalIn: circle).fill()
                let check = NSBezierPath()
                check.move(to: NSPoint(x: circle.minX + d * 0.28, y: circle.midY + d * 0.02))
                check.line(to: NSPoint(x: circle.minX + d * 0.44, y: circle.midY + d * 0.18))
                check.line(to: NSPoint(x: circle.minX + d * 0.73, y: circle.midY - d * 0.17))
                check.lineWidth = 1.8
                check.lineCapStyle = .round
                check.lineJoinStyle = .round
                // On dark cards the tick takes the card's near-black (0.4.81).
                (NotePane.darkNotes ? Palette.neutral(0x1C1D1F) : Palette.ink).setStroke()
                check.stroke()
            } else if state == ">" {
                // Working on it now: a faint ring and a turning arc.
                let blue = Palette.secondary(light: !NotePane.darkNotes)
                let ring = NSBezierPath(ovalIn: circle.insetBy(dx: 1, dy: 1))
                ring.lineWidth = 2
                blue.withAlphaComponent(0.2).setStroke()
                ring.stroke()
                let turn = CACurrentMediaTime().truncatingRemainder(dividingBy: 0.9) / 0.9
                let start = CGFloat(turn * 360)
                let arc = NSBezierPath()
                arc.appendArc(withCenter: NSPoint(x: circle.midX, y: circle.midY), radius: d / 2 - 1,
                              startAngle: start, endAngle: start + 100, clockwise: false)
                arc.lineWidth = 2
                arc.lineCapStyle = .round
                blue.setStroke()
                arc.stroke()
            } else if state == "!" {
                // Not done (0.4.101): a red disc with a cross; the reason is
                // in the comment field under the task.
                Palette.error.dark.setFill()
                NSBezierPath(ovalIn: circle).fill()
                let cross = NSBezierPath()
                let a = d * 0.32, b = d * 0.68
                cross.move(to: NSPoint(x: circle.minX + a, y: circle.minY + a))
                cross.line(to: NSPoint(x: circle.minX + b, y: circle.minY + b))
                cross.move(to: NSPoint(x: circle.minX + b, y: circle.minY + a))
                cross.line(to: NSPoint(x: circle.minX + a, y: circle.minY + b))
                cross.lineWidth = 1.8
                cross.lineCapStyle = .round
                (NotePane.darkNotes ? Palette.neutral(0x1C1D1F) : Palette.ink).setStroke()
                cross.stroke()
            } else if state == "~" {
                // Half done: a green ring, its left half filled.
                let green = Palette.success.dark
                NSGraphicsContext.saveGraphicsState()
                NSBezierPath(rect: NSRect(x: circle.minX, y: circle.minY, width: d / 2, height: d)).addClip()
                green.setFill()
                NSBezierPath(ovalIn: circle).fill()
                NSGraphicsContext.restoreGraphicsState()
                let ring = NSBezierPath(ovalIn: circle.insetBy(dx: 0.75, dy: 0.75))
                ring.lineWidth = 1.5
                green.setStroke()
                ring.stroke()
            } else {
                let ring = NSBezierPath(ovalIn: circle.insetBy(dx: 0.75, dy: 0.75))
                ring.lineWidth = 1.5
                ink.withAlphaComponent(0.45).setStroke()
                ring.stroke()
            }
        }
    }
}

extension NoteLayoutManager {
    /// The archive's row: a tinted pill with a chevron (right when closed,
    /// down when open) and the number of tasks inside at the right edge.
    func drawArchiveRows(storage: NSTextStorage, container: NSTextContainer, chars: NSRange,
                         origin: NSPoint, ink: NSColor) {
        let ns = storage.mutableString as NSString
        // Badges at the right end of task lines (0.4.185).
        var badged = Set<Int>()
        storage.enumerateAttribute(.noteTaskBadge, in: chars) { value, range, _ in
            guard let badge = value as? NoteBadge else { return }
            let line = ns.paragraphRange(for: NSRange(location: range.location, length: 0))
            guard badged.insert(line.location).inserted,
                  storage.attribute(.noteHidden, at: line.location, effectiveRange: nil) == nil else { return }
            // An opening badge covers the task text: drawn over the glyphs (`drawGlyphs`).
            guard (badgeOpen[line.location] ?? 0) <= 0.01 else { return }
            let rect = archiveRowRect(lineStart: line.location, in: container).offsetBy(dx: origin.x, dy: origin.y)
            drawBadge(rect, badge, lit: hoveredArchive == line.location, ink: ink, open: 0)
        }
        storage.enumerateAttribute(.noteArchiveHeader, in: chars) { value, range, _ in
            guard let count = value as? Int else { return }
            let line = ns.lineRange(for: NSRange(location: range.location, length: 0))
            let row = archiveRowRect(lineStart: line.location, in: container).offsetBy(dx: origin.x, dy: origin.y)
            let key = storage.attribute(.noteFoldKey, at: range.location, effectiveRange: nil) as? String ?? ""
            let open = (textContainers.first?.textView?.delegate as? NotePane)?.expandedFolds.contains(key) ?? false
            drawFoldRow(row, open: open, count: count, lit: hoveredArchive == line.location, ink: ink)
        }
    }

    /// The centre of a mark beside a line of text in `font`: the middle of
    /// its capitals, which the eye takes for the middle of the line. The
    /// middle of the lowercase (until 0.4.331) sat 2 pt low.
    static func markMiddle(baseline: CGFloat, font: NSFont) -> CGFloat {
        baseline - font.capHeight / 2
    }

    /// A fold row: frame, chevron, count; Done, Later.
    private func drawFoldRow(_ row: NSRect, open: Bool, count: Int?, lit: Bool, ink: NSColor) {
        do {
            let path = NSBezierPath(roundedRect: row, xRadius: 10, yRadius: 10)
            // Quiet: a frame only, a faint fill under the pointer, so it
            // neither shouts nor competes with other buttons.
            if lit {
                ink.withAlphaComponent(NotePane.darkNotes ? 0.07 : 0.045).setFill()
                path.fill()
            }
            ink.withAlphaComponent(NotePane.darkNotes ? (lit ? 0.34 : 0.2) : (lit ? 0.3 : 0.17)).setStroke()
            path.lineWidth = 1
            path.stroke()
            // Chevron.
            let c = NSPoint(x: row.minX + 16, y: row.midY)
            let s: CGFloat = 4.5
            let chevron = NSBezierPath()
            if open {
                chevron.move(to: NSPoint(x: c.x - s, y: c.y - s / 2))
                chevron.line(to: NSPoint(x: c.x, y: c.y + s / 2))
                chevron.line(to: NSPoint(x: c.x + s, y: c.y - s / 2))
            } else {
                chevron.move(to: NSPoint(x: c.x - s / 2, y: c.y - s))
                chevron.line(to: NSPoint(x: c.x + s / 2, y: c.y))
                chevron.line(to: NSPoint(x: c.x - s / 2, y: c.y + s))
            }
            chevron.lineWidth = 1.8
            chevron.lineCapStyle = .round
            chevron.lineJoinStyle = .round
            ink.withAlphaComponent(0.6).setStroke()
            chevron.stroke()
            guard let count else { return }
            let label = "\(count)" as NSString
            let attrs: [NSAttributedString.Key: Any] = [.font: NSFont.systemFont(ofSize: 15, weight: .medium),
                                                        .foregroundColor: ink.withAlphaComponent(0.55)]
            let size = label.size(withAttributes: attrs)
            label.draw(at: NSPoint(x: row.maxX - 14 - size.width, y: row.midY - size.height / 2), withAttributes: attrs)
        }
    }
}

/// Whether a path written in a note is on this Mac (26.12): the disk is
/// asked at most every 10 s per path. Every restyle and every board rebuild
/// asked it of every path in the note.
enum NotePaths {
    static let ttl: TimeInterval = 10
    private static let lock = NSLock()
    nonisolated(unsafe) private static var known: [String: (exists: Bool, folder: Bool, at: Date)] = [:]

    static func exists(_ fullPath: String, now: Date = Date()) -> (exists: Bool, folder: Bool) {
        lock.lock()
        let hit = known[fullPath]
        lock.unlock()
        if let hit, now.timeIntervalSince(hit.at) < ttl, now >= hit.at { return (hit.exists, hit.folder) }
        var dir: ObjCBool = false
        let exists = FileManager.default.fileExists(atPath: fullPath, isDirectory: &dir)
        lock.lock()
        if known.count > 4000 { known.removeAll() }
        known[fullPath] = (exists, dir.boolValue, now)
        lock.unlock()
        return (exists, dir.boolValue)
    }

    static func forget() {
        lock.lock()
        known.removeAll()
        lock.unlock()
    }
}
