import AppKit

/// (0.4.185): an empty field under a task takes no
/// room, so a note reads as a list, task under task. The pointer resting on a
/// task opens its field smoothly and the tasks below slide down; leaving it
/// closes it and they slide back. The caret in the field keeps it open. Each
/// frame changes only that one line's paragraph style.
extension NotePane {
    static let revealDuration: CFTimeInterval = 0.2
    /// The pointer rests this long before a field opens: crossing or reading
    /// the list does not open every task on the way (0.18 s
    /// opened too soon, "three, even four seconds"; 29.11: a second faster).
    static let hoverRest: TimeInterval = 1.25
    /// And leaves this long before it closes: going down into the field
    /// under the task never shuts it.
    static let leaveGrace: TimeInterval = 0.12

    /// How open a task's quiet field is, eased (0…1).
    func revealed(_ key: String) -> CGFloat {
        let t = min(1, max(0, revealProgress[key] ?? 0))
        return t * t * (3 - 2 * t)
    }

    /// The pointer is over this task or its field (its key), or over none.
    func hoverTask(_ key: String?) {
        guard key != pointerTaskKey else { return }
        pointerTaskKey = key
        hoverWork?.cancel()
        let work = DispatchWorkItem { [weak self] in
            guard let self, self.pointerTaskKey == key else { return }
            self.hoverRevealKey = key
            self.updateReveal()
        }
        hoverWork = work
        DispatchQueue.main.asyncAfter(deadline: .now() + (key == nil ? Self.leaveGrace : Self.hoverRest), execute: work)
    }

    /// The caret in a quiet field keeps it open.
    func caretMovedForReveal() {
        guard let storage = textView.textStorage, storage.length > 0 else { return }
        let sel = textView.selectedRange()
        let at = min(sel.location, storage.length - 1)
        let key = sel.length == 0 ? storage.attribute(.noteQuietField, at: at, effectiveRange: nil) as? String : nil
        guard key != caretRevealKey else { return }
        caretRevealKey = key
        updateReveal()
    }

    func updateReveal() {
        revealTargets = Set([hoverRevealKey, caretRevealKey].compactMap { $0 })
        let keys = Set(revealProgress.keys).union(revealTargets)
        let moving = keys.contains { (revealProgress[$0] ?? 0) != (revealTargets.contains($0) ? 1 : 0) }
        guard moving, revealTimer == nil else { return }
        lastRevealTick = CACurrentMediaTime()
        let timer = Timer(timeInterval: 1.0 / 60, repeats: true) { [weak self] _ in self?.tickReveal() }
        RunLoop.main.add(timer, forMode: .common)
        revealTimer = timer
        noteVisualChanged()
    }

    private func tickReveal() {
        let now = CACurrentMediaTime()
        let step = CGFloat((now - lastRevealTick) / Self.revealDuration)
        lastRevealTick = now
        var changed: [String] = []
        for key in Set(revealProgress.keys).union(revealTargets) {
            let target: CGFloat = revealTargets.contains(key) ? 1 : 0
            let current = revealProgress[key] ?? 0
            guard current != target else { continue }
            let next = target > current ? min(target, current + step) : max(target, current - step)
            if next <= 0 { revealProgress.removeValue(forKey: key) } else { revealProgress[key] = next }
            changed.append(key)
        }
        guard !changed.isEmpty else {
            revealTimer?.invalidate()
            revealTimer = nil
            noteVisualChanged()
            return
        }
        applyReveal(changed)
    }

    /// The new height of those lines; nothing else in the note is restyled.
    func applyReveal(_ keys: [String]) {
        guard let storage = textView.textStorage else { return }
        storage.beginEditing()
        for key in keys {
            guard let line = quietLines[key], NSMaxRange(line) <= storage.length, line.length > 0,
                  storage.attribute(.noteQuietField, at: line.location, effectiveRange: nil) as? String == key,
                  let current = storage.attribute(.paragraphStyle, at: line.location, effectiveRange: nil) as? NSParagraphStyle
            else { continue }
            let p = revealed(key)
            let style = current.mutableCopy() as! NSMutableParagraphStyle
            style.lineSpacing = Self.fieldLineSpacing * p
            style.minimumLineHeight = 0
            style.maximumLineHeight = max(0.01, Self.inlineLineHeight * p)
            style.paragraphSpacingBefore = Self.inlineGapBefore * p
            storage.addAttribute(.paragraphStyle, value: style, range: line)
        }
        storage.endEditing()
        textView.needsDisplay = true
    }

    /// Task lines whose field is open or closing, with how far: the layout
    /// manager tints them like the one under the pointer.
    func revealedTaskLines() -> [(taskLine: Int, p: CGFloat)] {
        // Asked by every draw: the stored text, not a copy of it (26.12).
        let ns: NSString = textView.textStorage?.mutableString ?? (textView.string as NSString)
        return revealProgress.keys.compactMap { key in
            guard let line = quietLines[key], line.location > 0, line.location <= ns.length else { return nil }
            return (ns.lineRange(for: NSRange(location: line.location - 1, length: 0)).location, revealed(key))
        }
    }
}
