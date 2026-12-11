import AppKit

extension CanvasViewController {
    @objc func findWindowAction(_ sender: Any?) {
        windowSearch.isHidden = false
        refreshWindowSearch(moveCamera: true)
        view.window?.makeFirstResponder(windowSearch.field)
        windowSearch.field.selectText(nil)
    }

    func refreshWindowSearch(moveCamera: Bool) {
        guard !windowSearch.isHidden else { return }
        let previousID = searchSelection?.id
        let query = windowSearch.query
        searchMatches = canvasWindows.filter { !WindowTitleSearch.ranges(in: $0.title, query: query).isEmpty }
            .sorted {
                if $0.frame.minY != $1.frame.minY { return $0.frame.minY < $1.frame.minY }
                if $0.frame.minX != $1.frame.minX { return $0.frame.minX < $1.frame.minX }
                return $0.id < $1.id
            }
        searchSelection = searchMatches.first { $0.id == previousID } ?? searchMatches.first
        for w in canvasWindows { w.titleSearchQuery = query }
        updateWindowSearchSelection(moveCamera: moveCamera || searchSelection?.id != previousID)
    }

    func stepWindowSearch(_ delta: Int) {
        guard !searchMatches.isEmpty else { return }
        let current = searchMatches.firstIndex { $0 === searchSelection } ?? 0
        let count = searchMatches.count
        searchSelection = searchMatches[((current + delta) % count + count) % count]
        updateWindowSearchSelection(moveCamera: true)
    }

    private func updateWindowSearchSelection(moveCamera: Bool) {
        for w in canvasWindows { w.isSearchResult = w === searchSelection }
        windowSearch.showCount(index: searchMatches.firstIndex { $0 === searchSelection }, total: searchMatches.count)
        guard moveCamera, let w = searchSelection else { return }
        w.isParked = false
        worldView.addSubview(w, positioned: .below, relativeTo: textLayer)
        // Do not activate/unlock the result or move the first responder out of
        // the search field. Camera navigation is explicitly requested by Find.
        let padded = w.frame.insetBy(dx: -70, dy: -100)
        let viewport = scrollView.contentView.frame.size
        let fit = min(viewport.width / padded.width, viewport.height / padded.height)
        animator.fly(toCenter: NSPoint(x: w.frame.midX, y: w.frame.midY), zoom: min(1, max(0.08, fit)))
    }

    /// `activatingResult`: Esc or the close button goes to the window found;
    /// a click elsewhere goes where it was made.
    func closeWindowSearch(activatingResult: Bool = true) {
        let found = activatingResult ? searchSelection : nil
        windowSearch.isHidden = true
        for w in canvasWindows {
            w.titleSearchQuery = ""
            w.isSearchResult = false
        }
        searchMatches = []
        searchSelection = nil
        if let found, !found.isLocked, !found.isClosing {
            activateWindow(found, raise: true, focus: true)
        } else if activatingResult {
            view.window?.makeFirstResponder(worldView)
        }
    }

    func setLockedWindowOpacity(_ value: Double) {
        LockedWindowAppearance.setOpacity(value)
        for w in canvasWindows { w.refreshOpacity() }
    }
}
