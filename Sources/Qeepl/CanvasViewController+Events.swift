import AppKit
import SwiftTerm

extension CanvasViewController {
    // MARK: - Event monitors

    func installEventMonitors() {
        let down = NSEvent.addLocalMonitorForEvents(matching: [.leftMouseDown, .rightMouseDown, .otherMouseDown]) { [weak self] event in
            guard let self, let window = self.view.window, event.window === window,
                  let content = window.contentView else { return event }
            // A resting window's picture takes no clicks: the live one must be there first.
            self.wakeRestingWindow(atWindowPoint: event.locationInWindow)
            if event.type == .rightMouseDown, self.notificationHistory.presentContextMenu(for: event) { return nil }
            if self.spacePanning { return event }  // the space-pan monitor consumes it
            let p = content.convert(event.locationInWindow, from: nil)
            var hit: NSView? = content.hitTest(p)
            // A click anywhere but the search bar ends a window search: a
            // search left open kept its result lit, a sleeping window could
            // not be put to sleep (30.11).
            if !self.windowSearch.isHidden, !(hit?.isDescendant(of: self.windowSearch) ?? false) {
                self.closeWindowSearch(activatingResult: false)
            }
            // A locked window: right-click unlocks it; other clicks pass to
            // the app below a transparent canvas, as empty background does.
            if let h = hit, h.isDescendant(of: self.scrollView), h.enclosingCanvasWindow == nil {
                let wp = self.worldView.convert(event.locationInWindow, from: nil)
                if let locked = self.canvasWindows.last(where: { $0.isLocked && $0.frame.contains(wp) }) {
                    if event.type == .rightMouseDown {
                        self.setLocked(locked, false)
                        return nil
                    }
                    return event
                }
            }
            // Text tool: a left click places text right where it lands, over
            // windows too. A click on existing canvas text edits it instead.
            if self.tool == .text, event.type == .leftMouseDown,
               let h = hit, h.isDescendant(of: self.scrollView) {
                var probe: NSView? = h
                while let v = probe {
                    if let item = v as? CanvasTextItem {
                        item.beginEditing()
                        return nil
                    }
                    probe = v.superview
                }
                let worldPoint = self.worldView.convert(event.locationInWindow, from: nil)
                self.addTextItem(at: NSPoint(x: worldPoint.x.rounded(),
                                             y: (worldPoint.y - 20).rounded()))
                return nil
            }
            var sawTitlebar = false
            var terminal: PaneTerminalView?
            while let v = hit {
                if v is TitlebarView { sawTitlebar = true }
                if let t = v as? PaneTerminalView { terminal = t }
                if let cw = v as? CanvasWindowView {
                    // Select tool: clicking a window selects it without
                    // handing keyboard focus to its content.
                    let flags = event.modifierFlags.intersection([.command, .option, .control, .shift])
                    let extend = flags == .command || flags == .shift
                    if self.tool == .select, event.type == .leftMouseDown {
                        self.selectWindow(cw, extendingSelection: extend)
                        window.makeFirstResponder(self.worldView)
                        if extend { return nil }
                        self.plainPress(on: cw, header: sawTitlebar)
                        return event
                    }
                    // Reserve modifiers on chrome; inside content they remain
                    // text selection and Cmd-click links.
                    if sawTitlebar, event.type == .leftMouseDown, extend {
                        self.selectWindow(cw, extendingSelection: true)
                        window.makeFirstResponder(self.worldView)
                        return nil
                    }
                    // Option+click on a window's body toggles it in and out of
                    // the selection (Figma's shift+click). The titlebar keeps
                    // option for its own job: dragging without snapping.
                    // Except on the words of Claude's box: there Option and
                    // a click move its cursor, as in Terminal (30.11).
                    if event.type == .leftMouseDown, flags == .option,
                       terminal?.boxCell(atWindowPoint: event.locationInWindow) != nil {
                        self.activateWindow(cw, raise: true, focus: true)
                        return event
                    }
                    if event.type == .leftMouseDown, !sawTitlebar,
                       flags == .option {
                        self.selectWindow(cw, extendingSelection: true)
                        window.makeFirstResponder(self.worldView)
                        return nil
                    }
                    if event.type == .leftMouseDown, flags.isEmpty { self.plainPress(on: cw, header: sawTitlebar) }
                    self.activateWindow(cw, raise: true, focus: event.type == .leftMouseDown)
                    break
                }
                if v is CanvasTextItem {
                    self.deselectAll()
                    break
                }
                hit = v.superview
            }
            return event
        }
        // Scroll routing: plain scroll pans the canvas from anywhere, over
        // windows too; Option+scroll scrolls the content of the window under
        // the pointer. Cmd+scroll zooms toward the pointer.
        let wheel = NSEvent.addLocalMonitorForEvents(matching: .scrollWheel) { [weak self] event in
            guard let self, event.window === self.view.window else { return event }
            RestWork.note(event)
            if self.notificationHistory.routeScroll(event) { return nil }
            // The What's New panel scrolls itself, not the canvas (0.4.124).
            if self.whatsNewPanel.routeScroll(event) { return nil }
            if self.settingsPanel.routeScroll(event) { return nil }
            if self.notePicker.routeScroll(event) { return nil }
            if self.terminalPicker(at: event)?.routeScroll(event) == true { return nil }
            // Nothing on the canvas yet: the camera stays on the plus.
            if self.cameraLockedOnEmptyCanvas { return nil }
            let flags = event.modifierFlags.intersection(.deviceIndependentFlagsMask)
            if flags.contains(.command) {
                self.zoomWheel(event)
                return nil
            }
            // The owner (canvas or the window under the pointer) is decided when a
            // trackpad gesture begins and kept through its momentum, so a
            // window sliding under the pointer mid-pan cannot swallow the
            // rest of the gesture. Plain mouse wheels have no phases and
            // decide per event.
            let fresh = event.phase.contains(.began) || event.phase.contains(.mayBegin)
                || (event.phase.isEmpty && event.momentumPhase.isEmpty)
            // Scrolling moves the canvas (0.4.24); Option+scroll scrolls the
            // window under the pointer, active or not.
            if fresh || self.wheelOwnerIsCanvas == nil {
                let wp = self.worldView.convert(event.locationInWindow, from: nil)
                let overWindow = self.canvasWindows.contains { !$0.isLocked && $0.frame.contains(wp) }
                self.wheelOwnerIsCanvas = !(flags.contains(.option) && overWindow)
            }
            guard self.wheelOwnerIsCanvas == true else {
                let wp = self.worldView.convert(event.locationInWindow, from: nil)
                let under = self.canvasWindows.reversed().first(where: { !$0.isLocked && $0.frame.contains(wp) })
                // The window scrolls: it is itself again, not its picture from
                // the camera's last move (01.12: right after a pan, Claude's box
                // went down under a still conversation, which followed only once
                // the picture went).
                under?.dropMotionPicture()
                if let target = under, target.kind == .terminal || target.kind == .remote {
                    // With the simple view shown the wheel scrolls it, wherever in the
                    // window: the terminal under it never goes back into its history
                    // (0.4.248: the view gave way and the text changed at the slightest scroll).
                    let simple = (target.contentPane as? TerminalPane)?.simple ?? (target.contentPane as? RemoteTerminalPane)?.simple
                    if let simple, simple.ownsWheel {
                        simple.scroll(event)
                        return nil
                    }
                    return PaneTerminalView.contentScrollEvent(event)
                }
                return event
            }
            if self.ignoresPanMomentum(event) { return nil }
            self.panWheel(event)
            return nil
        }
        // Tool hotkeys, layout-independent (key codes): V cursor, H hand,
        // M select, T text. Only from the canvas itself: typing in a
        // terminal, a note or a browser must stay typing.
        // ⌘A and Shift+arrows in Claude's box: its selection is Qeepl's own.
        let boxKeys = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { [weak self] event in
            guard let self, event.window === self.view.window else { return event }
            if self.escapeDrag(event) { return nil }
            guard let term = self.view.window?.firstResponder as? PaneTerminalView,
                  let selection = term.inputSelection else { return event }
            let mods = event.modifierFlags.intersection([.command, .option, .control, .shift])
            let paste = InputSelection.isKey(event, "v", keyCode: 9)
            // Esc puts away Claude's box brought up over the words read back,
            // before anything reads it as Claude's Esc (09.12: it stopped
            // Claude, the box stayed).
            if event.keyCode == 53, mods.isEmpty, term.simpleDismissFloating?() == true { return nil }
            if self.terminalTakesUndo(event) { return nil }
            let typing = !mods.contains(.command) || paste
            if typing { selection.noteTyping() }
            // Ctrl+V is Claude's own paste of a picture: over ssh it cannot
            // read this Mac's pasteboard, so the picture goes to the server.
            if mods == .control, paste, term.pasteToServer?() == true { return nil }
            if (mods == .command || mods == .control), paste {
                term.notePastedPicture()
            }
            // The key may replace the held selection first (a paste over it).
            let taken = selection.handle(event)
            // Backspace or Delete took a selection out: the person is writing.
            if taken, event.keyCode == 51 || event.keyCode == 117 { term.simplePersonTyped?() }
            if typing { term.dropHeldSelection() }   // a key ends a held selection, as a press does
            return taken ? nil : event
        }
        let toolKeys = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { [weak self] event in
            guard let self, event.window === self.view.window,
                  event.modifierFlags.intersection(.deviceIndependentFlagsMask).isEmpty,
                  self.view.window?.firstResponder is WorldView,
                  CanvasChrome.showsTools else { return event }   // hidden tools: no unseen tool switches
            switch event.keyCode {
            case 9: self.setTool(.cursor)   // V
            case 4: self.setTool(.hand)     // H
            case 46: self.setTool(.select)  // M
            case 17: self.setTool(.text)    // T
            default: return event
            }
            return nil
        }
        // Same router as NSWindow.performKeyEquivalent, before content keyDown.
        let canvasKeys = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { [weak self] event in
            return self?.handleCanvasShortcut(event) == true ? nil : event
        }
        // Space-bar pan (Figma-style): hold Space and drag with the left button
        // to pan from anywhere. The space bar still types where someone is
        // actually typing: in the focused terminal under the pointer, in the
        // URL field, or in a focused text input on a web page.
        let spaceKey = NSEvent.addLocalMonitorForEvents(matching: [.keyDown, .keyUp]) { [weak self] event in
            guard let self, event.window === self.view.window, event.keyCode == 49 else { return event }
            if event.type == .keyDown {
                if self.spacePanning { return nil }  // swallow auto-repeat
                if event.isARepeat || self.spaceBelongsToTyping() { return event }
                self.spacePanning = true
                NSCursor.openHand.set()
                return nil
            }
            guard self.spacePanning else { return event }
            self.spacePanning = false
            if !self.spaceDragging { NSCursor.arrow.set() }
            return nil
        }
        let spaceMouse = NSEvent.addLocalMonitorForEvents(matching: [.leftMouseDown, .leftMouseDragged, .leftMouseUp]) { [weak self] event in
            guard let self else { return event }
            switch event.type {
            case .leftMouseDown:
                // The hand tool pans with a plain drag, exactly like holding
                // Space; the toolbar and minimap stay clickable.
                guard self.spacePanning || self.tool == .hand,
                      event.window === self.view.window else { return event }
                if self.tool == .hand, !self.spacePanning,
                   let content = self.view.window?.contentView,
                   let h = content.hitTest(content.convert(event.locationInWindow, from: nil)),
                   !h.isDescendant(of: self.scrollView) {
                    return event
                }
                self.spaceDragging = true
                self.animator.cancel()
                NSCursor.closedHand.set()
                return nil
            case .leftMouseDragged:
                guard self.spaceDragging else { return event }
                var origin = self.cameraOrigin()
                origin.x -= event.deltaX / self.seenZoom
                origin.y -= event.deltaY / self.seenZoom
                self.applyOrigin(origin)
                return nil
            case .leftMouseUp:
                guard self.spaceDragging else { return event }
                self.spaceDragging = false
                (self.spacePanning || self.tool == .hand ? NSCursor.openHand : NSCursor.arrow).set()
                return nil
            default:
                return event
            }
        }
        // The middle mouse button held is the hand (Kostya 25.12: «зажимаю
        // среднюю кнопку мыши, не тянется рука»), over windows too.
        let middle = NSEvent.addLocalMonitorForEvents(matching: [.otherMouseDown, .otherMouseDragged, .otherMouseUp]) { [weak self] event in
            self?.handleMiddlePan(event) ?? event
        }
        // Panes reassert their own cursors (I-beam, pointer) via tracking areas;
        // suppress that while the hand is out.
        let cursor = NSEvent.addLocalMonitorForEvents(matching: [.cursorUpdate]) { [weak self] event in
            guard let self,
                  self.spacePanning || self.spaceDragging || self.tool == .hand else { return event }
            (self.spaceDragging ? NSCursor.closedHand : NSCursor.openHand).set()
            return nil
        }
        // Pinch zooms the canvas from anywhere (Figma-style), over any
        // window's content. Same for the two-finger double-tap.
        let pinch = NSEvent.addLocalMonitorForEvents(matching: [.magnify, .smartMagnify]) { [weak self] event in
            guard let self else { return event }
            return self.routePinch(event) ? nil : event
        }
        let grips = installGripCursorMonitor()
        eventMonitors = [grips as Any, down as Any, wheel as Any, boxKeys as Any, toolKeys as Any,
                         canvasKeys as Any, spaceKey as Any, spaceMouse as Any, middle as Any, cursor as Any,
                         pinch as Any]
    }

    /// Middle button down on the canvas (a window included) takes the hand
    /// until it is let go, as Space does with the left button. Over the
    /// toolbar, the minimap, the settings or a picture opened big it does
    /// nothing new. Returns nil for an event it took.
    func handleMiddlePan(_ event: NSEvent) -> NSEvent? {
        guard [.otherMouseDown, .otherMouseDragged, .otherMouseUp].contains(event.type) else { return event }
        let mine = event.window === view.window
        return middlePan(event.type, button: event.buttonNumber, inCanvasWindow: mine, at: event.locationInWindow,
                         dx: mine || middlePanning ? event.deltaX : 0, dy: mine || middlePanning ? event.deltaY : 0) ? nil : event
    }

    /// The middle pan by the facts of an event; true when it took it.
    func middlePan(_ type: NSEvent.EventType, button: Int, inCanvasWindow: Bool, at point: NSPoint,
                   dx: CGFloat = 0, dy: CGFloat = 0) -> Bool {
        switch type {
        case .otherMouseDown:
            guard button == 2, inCanvasWindow, let content = view.window?.contentView,
                  let h = content.hitTest(content.convert(point, from: nil)),
                  h.isDescendant(of: scrollView) else { return false }
            middlePanning = true
            spaceDragging = true
            animator.cancel()
            NSCursor.closedHand.set()
            return true
        case .otherMouseDragged:
            guard middlePanning else { return false }
            var origin = cameraOrigin()
            origin.x -= dx / seenZoom
            origin.y -= dy / seenZoom
            applyOrigin(origin)
            return true
        case .otherMouseUp:
            guard middlePanning else { return false }
            middlePanning = false
            spaceDragging = false
            (spacePanning || tool == .hand ? NSCursor.openHand : NSCursor.arrow).set()
            return true
        default:
            return false
        }
    }

    /// A new physical scroll may pan again. Momentum from before the pinch
    /// cannot keep committing the lens and moving its anchor every frame.
    func ignoresPanMomentum(_ event: NSEvent) -> Bool {
        if !event.momentumPhase.isEmpty { return ignoresPanMomentumAfterZoom }
        if event.phase.contains(.began) || event.phase.contains(.mayBegin) || event.phase.isEmpty {
            ignoresPanMomentumAfterZoom = false
        }
        return false
    }

    @discardableResult
    func routePinch(_ event: NSEvent) -> Bool {
        let stallMark = StallWatch.begin("pinch"); defer { StallWatch.end(stallMark) }
        let now = ProcessInfo.processInfo.systemUptime
        guard let window = view.window else {
            logZoom("no-canvas-window", event: event, now: now)
            return false
        }
        guard event.window === window else {
            logZoom("wrong-window", event: event, now: now)
            return false
        }
        let newGesture = event.phase.contains(.began) || event.phase.contains(.mayBegin)
            || now - lastPinchEventAt > 0.5
        lastPinchEventAt = now
        StallWatch.gestureAt = now
        RestWork.note(event)
        if newGesture { logZoom("received", event: event, now: now) }
        if event.timestamp > 0, now - event.timestamp > 0.1 {
            logZoom("delayed-input", event: event, now: now)
        }
        guard !cameraLockedOnEmptyCanvas else {
            logZoom("empty-canvas", event: event, now: now)
            return true
        }
        userMovedCamera()
        ignoresPanMomentumAfterZoom = true
        if event.type == .smartMagnify {
            handleSmartMagnify(event)
            return true
        }
        let before = seenZoom
        let requested = before * (1 + event.magnification)
        guard requested.isFinite, requested > 0 else {
            logZoom("invalid-delta", event: event, now: now)
            return true
        }
        if event.magnification == 0 {
            if newGesture { logZoom("zero-delta", event: event, now: now) }
            return true
        }
        zoomCamera(to: requested, atWindowPoint: event.locationInWindow)
        if abs(seenZoom - before) < 0.000001 {
            let limited = requested <= scrollView.minMagnification || requested >= scrollView.maxMagnification
            logZoom(limited ? "zoom-limit" : "no-change", event: event, now: now)
        }
        return true
    }

    /// Reasons are independently throttled: a continuous pinch cannot fill
    /// the log, and a rejection is still visible after its receipt was logged.
    func logZoom(_ reason: String, event: NSEvent, now: TimeInterval) {
        guard now - (zoomDiagnosticTimes[reason] ?? -.infinity) >= 2 else { return }
        zoomDiagnosticTimes[reason] = now
        let age = event.timestamp > 0 ? max(0, now - event.timestamp) * 1000 : 0
        let delta = event.type == .magnify ? event.magnification : 0
        Log.info("zoom", "\(reason) phase=\(event.phase.rawValue) delta=\(delta) "
                 + "eventWindow=\(event.window?.windowNumber ?? -1) canvasWindow=\(view.window?.windowNumber ?? -1) "
                 + "ageMs=\(Int(min(age, 3_600_000))) zoom=\(seenZoom) lens=\(lens != nil) "
                 + "pan=\(panSmoother.isActive) dragging=\(isPersonDragging)")
    }

    func canvasWindow(containing responder: NSResponder?) -> CanvasWindowView? {
        var view = responder as? NSView
        // AppKit shares a field editor at NSWindow level. Its delegate, not
        // its superview, identifies the canvas window that owns a text field.
        if let editor = view as? NSTextView, editor.isFieldEditor,
           let field = editor.delegate as? NSView { view = field }
        while let current = view {
            if let w = current as? CanvasWindowView { return w }
            view = current.superview
        }
        return nil
    }

    var focusedTextItem: CanvasTextItem? {
        var probe = view.window?.firstResponder as? NSView
        while let current = probe {
            if let item = current as? CanvasTextItem { return item }
            probe = current.superview
        }
        return nil
    }

    /// Kept independent of pane types: typing, editing and unreserved keys
    /// return false and follow AppKit's usual path.
    @discardableResult
    /// ⌘Z and ⌘⇧Z go to what was typed in the focused terminal when that
    /// came after the canvas's last step; otherwise they move windows back
    /// (29.11). Asked by both key routes (the box keys and the canvas's own
    /// shortcuts): the canvas's ran first and took every ⌘Z, so the typing
    /// was never undone (30.11).
    func terminalTakesUndo(_ event: NSEvent) -> Bool {
        let mods = event.modifierFlags.intersection([.command, .option, .control, .shift])
        guard event.keyCode == 6, mods == .command || mods == [.command, .shift],
              let window = view.window, event.window === window,
              let term = window.firstResponder as? PaneTerminalView, let selection = term.inputSelection else { return false }
        Log.info("simple", "\(mods == .command ? "⌘Z" : "⌘⇧Z") in a terminal: typed \(Int(-selection.touchedAt.timeIntervalSinceNow))s ago, "
                 + "canvas step \(Int(-lastStepAt.timeIntervalSinceNow))s ago, box \(selection.showsBox)")
        guard selection.touchedAt > lastStepAt else { return false }
        if selection.showsBox {
            mods == .command ? selection.undo() : selection.redo()
            return true
        }
        if let pane = canvasWindow(containing: term)?.contentPane as? TerminalPane, pane.busyReason() == nil {
            // The shell at its prompt: Ctrl+_ is zsh's and bash's undo; they keep no redo.
            if mods == .command {
                selection.touchedAt = Date()
                selection.send(Data([0x1F]))
            }
            return true
        }
        return false
    }

    /// ⌘A with the keys in a terminal that shows Claude's box selects what
    /// is typed in the box. The canvas's router sees the key before the box's
    /// own monitor, and it took every window of the canvas instead (03.12: a
    /// white frame round the terminal and nothing selected in the box).
    func terminalTakesSelectAll(_ event: NSEvent) -> Bool {
        let mods = event.modifierFlags.intersection([.command, .option, .control, .shift])
        guard event.type == .keyDown, event.keyCode == 0, mods == .command,
              let window = view.window, event.window === window,
              let term = window.firstResponder as? PaneTerminalView, let selection = term.inputSelection,
              selection.showsBox else { return false }
        return selection.handle(event)
    }

    func handleCanvasShortcut(_ event: NSEvent) -> Bool {
        if event.type == .keyDown, terminalTakesUndo(event) { return true }
        if terminalTakesSelectAll(event) { return true }
        guard let window = view.window, event.window === window,
              window.attachedSheet == nil, NSApp.modalWindow == nil,
              let command = CanvasShortcut.resolve(keyCode: event.keyCode,
                  modifiers: event.modifierFlags, onCanvas: window.firstResponder is WorldView)
        else { return false }
        // A task just closed on a note's board comes back, unless the canvas changed since.
        if command == .undo, let pane = (window.firstResponder as? NoteBoardView)?.pane,
           pane.closedTaskAt > lastStepAt, pane.undoCloseTask() { return true }
        // Text being edited (a note, canvas text, a field) keeps its own ⌘Z.
        if command == .undo || command == .redo,
           let text = window.firstResponder as? NSTextView, text.isEditable { return false }
        // ⌘W with the keys in Settings closes Settings, not a window behind it.
        if settingsPanel.ownsFocus(window.firstResponder) {
            if command == .close { settingsPanel.close(); return true }
            if command == .undo || command == .redo { return false }
        }
        let onCanvas = window.firstResponder is WorldView
        // Keyboard focus may move within a native field without a
        // mouseDown on the wrapper. Close/cycle must still use its real owner.
        if let focused = canvasWindow(containing: window.firstResponder), focused !== activeWindow {
            activateWindow(focused, raise: false, focus: false)
        }
        switch command {
        case .terminalFont(let change):
            if let mirror = activeWindow?.contentPane as? RemoteTerminalPane {
                mirror.onFontChange?(change)
            } else {
                change.applyLocally()
            }
        case .findWindow: findWindowAction(nil)
        case .close: closeActiveWindowAction(nil)
        case .closeAll: closeAllWindowsAction(nil)
        case .newTerminal: newTerminalAction(nil)
        case .newNote: newNoteAction(nil)
        case .zoomIn: zoomInAction(nil)
        case .zoomOut: zoomOutAction(nil)
        case .actualSize: zoomActualAction(nil)
        case .overview: overviewAction(nil)
        case .cycle(let delta): cycleWindow(delta, focus: !onCanvas)
        case .cycleFromCanvas(let delta): cycleWindow(delta, focus: false)
        case .enterWindow:
            if let activeWindow { activateWindow(activeWindow, raise: true, focus: true) }
        case .undo: undoCanvas()
        case .redo: redoCanvas()
        case .reopenClosed: reopenClosedWindow()
        }
        return true
    }

    /// Space types in native text, a terminal or a focused web input,
    /// regardless of pointer location. Otherwise it starts a canvas pan.
    private func spaceBelongsToTyping() -> Bool {
        guard let window = view.window else { return false }
        // Native text includes unframed canvas text and the shared URL field
        // editor, neither necessarily has an active canvas window ancestor.
        if window.firstResponder is NSText || window.firstResponder is NSTextField { return true }
        guard let active = activeWindow else { return false }
        // Where the POINTER is does not matter: as long as keyboard focus
        // sits in a terminal or a text field, Space types a space (moving
        // the mouse off the window used to hijack it into a pan). Panning
        // with Space still works when focus rests on the canvas itself, and
        // the hand tool (H) pans regardless.
        guard let responder = window.firstResponder as? NSView,
              responder.isDescendant(of: active) else { return false }
        if responder is NSText || responder is NSTextField { return true }  // URL bar's field editor
        switch active.kind {
        case .terminal, .remote:
            return true
        case .note:
            // A focused note's NSTextView is an NSText, caught above.
            return false
        }
    }

    /// The key window changed or went away mid-gesture; drop the pan state.
    func cancelSpacePan() {
        guard spacePanning || spaceDragging else { return }
        spacePanning = false
        spaceDragging = false
        middlePanning = false
        NSCursor.arrow.set()
    }

    private func panWheel(_ event: NSEvent) {
        animator.cancel()
        guard event.hasPreciseScrollingDeltas, !Self.panDirect else {
            let factor: CGFloat = event.hasPreciseScrollingDeltas ? 1 : 6
            moveCamera(screenDX: event.scrollingDeltaX * factor, screenDY: event.scrollingDeltaY * factor)
            return
        }
        panSmoother.feed(dx: event.scrollingDeltaX, dy: event.scrollingDeltaY, at: event.timestamp)
    }

    static let panDirect = ProcessInfo.processInfo.environment["QEEPL_PAN_DIRECT"] == "1"

    /// Moves the camera by a screen-space delta (trackpad direction).
    func moveCamera(screenDX dx: CGFloat, screenDY dy: CGFloat) {
        let zoom = seenZoom
        var origin = cameraOrigin()
        origin.x -= dx / zoom
        origin.y -= dy / zoom
        applyOrigin(origin)
    }

    func benchPan(dx: CGFloat, dy: CGFloat) {
        if Self.panDirect {
            moveCamera(screenDX: dx, screenDY: dy)
        } else {
            panSmoother.feed(dx: dx, dy: dy, at: CACurrentMediaTime())
        }
    }

    private func zoomWheel(_ event: NSEvent) {
        userMovedCamera()
        ignoresPanMomentumAfterZoom = true
        let factor: CGFloat = event.hasPreciseScrollingDeltas ? 1 : 6
        let delta = event.scrollingDeltaY * factor
        guard abs(delta) > 0.0001 else { return }
        zoomCamera(to: seenZoom * exp(delta * 0.0045), atWindowPoint: event.locationInWindow)
    }
}
