import AppKit

/// (0.4.185): a note as a list. The task under the
/// pointer gets a faint tint and its time at the right; a quiet field opens
/// under it as a "Reply…" line; a taken poll or a finished conversation is a
/// badge at the task's right end.
extension NoteLayoutManager {
    func drawHover(storage: NSTextStorage, container: NSTextContainer, origin: NSPoint, ink: NSColor) {
        var rows = revealedTasks?() ?? []
        if let h = hoveredTask {
            rows.removeAll { $0.taskLine == h }
            rows.append((h, 1))
        }
        let ns = storage.mutableString as NSString
        for (start, alpha) in rows where start < ns.length && alpha > 0.01 {
            guard storage.attribute(.noteHidden, at: start, effectiveRange: nil) == nil else { continue }
            let task = ns.paragraphRange(for: NSRange(location: start, length: 0))
            // The task and its quiet lines under it.
            var end = NSMaxRange(task)
            while end < ns.length, storage.attribute(.noteInlineField, at: end, effectiveRange: nil) != nil {
                end = NSMaxRange(ns.paragraphRange(for: NSRange(location: end, length: 0)))
            }
            let glyphs = glyphRange(forCharacterRange: NSRange(location: task.location, length: end - task.location), actualCharacterRange: nil)
            var rect = NSRect.null
            enumerateLineFragments(forGlyphRange: glyphs) { _, used, _, _, _ in rect = rect.union(used) }
            guard !rect.isNull else { continue }
            let pad = container.lineFragmentPadding
            let box = NSRect(x: origin.x + pad - 8, y: origin.y + rect.minY - 5,
                             width: container.size.width - 2 * pad + 16, height: rect.height + 11)
            ink.withAlphaComponent((NotePane.darkNotes ? 0.06 : 0.045) * alpha).setFill()
            NSBezierPath(roundedRect: box, xRadius: 8, yRadius: 8).fill()
            guard start == hoveredTask else { continue }
            drawTaskTime(storage: storage, task: task, container: container, origin: origin, ink: ink)
        }
    }

    /// The task's time at the right end of its last line, when the line
    /// leaves room for it: at the block's right edge, left of the badge's
    /// circle when the badge shares that line.
    private func drawTaskTime(storage: NSTextStorage, task: NSRange, container: NSTextContainer, origin: NSPoint, ink: NSColor) {
        let ns = storage.mutableString as NSString
        guard let key = NoteText.taskKey(ns.substring(with: task).trimmingCharacters(in: .newlines)),
              let label = taskTime?(key) as NSString? else { return }
        let attrs: [NSAttributedString.Key: Any] = [.font: NotePane.metaFont,
                                                    .foregroundColor: ink.withAlphaComponent(NotePane.darkNotes ? 0.42 : 0.45)]
        let size = label.size(withAttributes: attrs)
        var right = container.size.width - container.lineFragmentPadding
        var last = NSMaxRange(task) - 1
        while last > task.location, ns.character(at: last) == 0x0A { last -= 1 }
        let glyph = glyphIndexForCharacter(at: last)
        let used = lineFragmentUsedRect(forGlyphAt: glyph, effectiveRange: nil)
        if storage.attribute(.noteTaskBadge, at: task.location, effectiveRange: nil) is NoteBadge,
           lineFragmentRect(forGlyphAt: glyphIndexForCharacter(at: task.location), effectiveRange: nil).minY == used.minY {
            right -= NoteBadge.collapsed + 8
        }
        let text = boundingRect(forGlyphRange: NSRange(location: glyph, length: 1), in: container)
        guard text.maxX + 14 < right - size.width else { return }
        let font = NotePane.bodyFont
        let baseline = used.minY + font.ascender
        label.draw(at: NSPoint(x: origin.x + right - size.width, y: origin.y + baseline - NotePane.metaFont.ascender - 1),
                   withAttributes: attrs)
    }

    /// Quiet lines under tasks: the empty one, while open, says "Reply…"
    /// over a hairline; the person's words get their saved tick.
    func drawInlineFields(storage: NSTextStorage, container: NSTextContainer, chars: NSRange, origin: NSPoint, ink: NSColor) {
        let all = NSRange(location: 0, length: storage.length)
        var seen = Set<Int>()
        storage.enumerateAttribute(.noteInlineField, in: chars) { value, range, _ in
            guard let key = value as? String else { return }
            var block = NSRange()
            _ = storage.attribute(.noteInlineField, at: range.location, longestEffectiveRange: &block, in: all)
            guard seen.insert(block.location).inserted,
                  storage.attribute(.noteHidden, at: block.location, effectiveRange: nil) == nil else { return }
            let quiet = storage.attribute(.noteQuietField, at: block.location, effectiveRange: nil) != nil
            let p = quiet ? (revealProgress?(key) ?? 0) : 1
            guard p > 0.02 else { return }
            let glyph = glyphIndexForCharacter(at: block.location)
            let fragment = lineFragmentRect(forGlyphAt: glyph, effectiveRange: nil)
            let left = origin.x + container.lineFragmentPadding + NotePane.fieldIndent
            let right = origin.x + container.size.width - container.lineFragmentPadding
            let font = NotePane.commentFont
            if quiet {
                // Clipped to the line's current height: it wipes in as it opens.
                NSGraphicsContext.saveGraphicsState()
                NSBezierPath(rect: NSRect(x: left - 2, y: origin.y + fragment.minY, width: right - left + 4, height: fragment.height)).addClip()
                let baseline = origin.y + fragment.minY + NotePane.inlineGapBefore * p + font.ascender
                // The interface's language, as every other word of Qeepl's
                // (29.11: "Ответить" on a Mac set to English).
                let word = (L("Reply") + "…") as NSString
                word.draw(at: NSPoint(x: left, y: baseline - font.ascender),
                          withAttributes: [.font: font, .foregroundColor: ink.withAlphaComponent(0.38 * p)])
                ink.withAlphaComponent((NotePane.darkNotes ? 0.16 : 0.14) * p).setFill()
                NSRect(x: left, y: (baseline + 5).rounded() + 0.5, width: right - left, height: 1).fill(using: .sourceOver)
                NSGraphicsContext.restoreGraphicsState()
                return
            }
            if let mark = fieldRuns?(block).first?.mark {
                let line = lineFragmentUsedRect(forGlyphAt: glyph, effectiveRange: nil)
                let field = NSRect(x: left, y: origin.y + line.minY, width: right - left, height: line.height)
                let baseline = origin.y + fragment.minY + location(forGlyphAt: glyph).y
                drawFieldMark(mark, field: field, centerY: Self.markMiddle(baseline: baseline, font: font), ink: ink)
            }
        }
    }

    /// A badge: a pill with a tick and the answer (a taken poll) or a speech
    /// bubble and the number of turns (a conversation); outlined while its
    /// field is open. Folded to a circle with the sign; `open` of the way to
    /// the words, which then cover the task text (paper under them).
    func drawBadge(_ r: NSRect, _ badge: NoteBadge, lit: Bool, ink: NSColor, open: CGFloat = 1, tinted: Bool = false) {
        let pill = NSBezierPath(roundedRect: r, xRadius: r.height / 2, yRadius: r.height / 2)
        let green = Palette.success.dark
        let poll = badge.kind == .poll
        let tint = poll ? green : ink
        if open > 0.01, let paper = paper?() {
            paper.setFill()
            NSBezierPath(roundedRect: r.insetBy(dx: -4, dy: 0), xRadius: r.height / 2, yRadius: r.height / 2).fill()
            if tinted {
                // The task's hover tint goes on over the paper.
                ink.withAlphaComponent(NotePane.darkNotes ? 0.06 : 0.045).setFill()
                NSBezierPath(roundedRect: r.insetBy(dx: -4, dy: 0), xRadius: r.height / 2, yRadius: r.height / 2).fill()
            }
        }
        tint.withAlphaComponent((poll ? 0.16 : 0.08) + (lit ? 0.07 : 0)).setFill()
        pill.fill()
        if badge.open {
            tint.withAlphaComponent(poll ? 0.55 : 0.3).setStroke()
            pill.lineWidth = 1
            pill.stroke()
        }
        let fg = poll ? (NotePane.darkNotes ? green : Palette.success.light) : ink.withAlphaComponent(0.7)
        let inset = (NoteBadge.collapsed - NoteBadge.iconWidth) / 2
        let icon = NSRect(x: r.minX + inset + (NoteBadge.pad - inset) * min(1, open), y: r.midY - 6.5, width: NoteBadge.iconWidth, height: 13)
        let path = NSBezierPath()
        if poll {
            path.move(to: NSPoint(x: icon.minX + 1.5, y: icon.minY + 7))
            path.line(to: NSPoint(x: icon.minX + 5, y: icon.minY + 10.5))
            path.line(to: NSPoint(x: icon.minX + 11.5, y: icon.minY + 3))
            path.lineWidth = 1.8
        } else {
            path.appendRoundedRect(NSRect(x: icon.minX + 0.75, y: icon.minY + 1.5, width: 11.5, height: 8.5), xRadius: 3, yRadius: 3)
            path.move(to: NSPoint(x: icon.minX + 3, y: icon.minY + 10))
            path.line(to: NSPoint(x: icon.minX + 2.5, y: icon.minY + 12.75))
            path.line(to: NSPoint(x: icon.minX + 6.5, y: icon.minY + 10))
            path.lineWidth = 1.3
        }
        path.lineCapStyle = .round
        path.lineJoinStyle = .round
        fg.setStroke()
        path.stroke()
        guard open > 0.01 else { return }
        let attrs: [NSAttributedString.Key: Any] = [.font: NoteBadge.font, .foregroundColor: fg.withAlphaComponent(fg.alphaComponent * open)]
        let text = badge.shown as NSString
        let size = text.size(withAttributes: attrs)
        NSGraphicsContext.saveGraphicsState()
        pill.addClip()
        text.draw(at: NSPoint(x: icon.maxX + 5, y: r.midY - size.height / 2), withAttributes: attrs)
        NSGraphicsContext.restoreGraphicsState()
    }
}
