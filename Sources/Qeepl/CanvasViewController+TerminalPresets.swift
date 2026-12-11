import AppKit

extension CanvasViewController {
    // MARK: - Terminal presets (0.4.162)

    /// A person opening a terminal (Cmd+T, Cmd+N, New Terminal, New Terminal
    /// Here) gets it at once, its shell already running, with the preset
    /// picker over it. Agents' terminals (IPC `term`, MCP `qeepl_term`) and
    /// restored ones come through `addTerminal` and never show it.
    @discardableResult
    func newTerminalByPerson(frame: NSRect?) -> CanvasWindowView {
        let w = addTerminal(frame: frame)
        let presets = TerminalPresets.shared.inUse
        guard !presets.isEmpty, let pane = w.contentPane as? TerminalPane else { return w }
        let picker = TerminalPresetPicker(frame: pane.bounds)
        picker.autoresizingMask = [.width, .height]
        picker.open(presets: presets, light: pane.isLight, background: TerminalLook.of(light: pane.isLight).background)
        picker.onChoose = { [weak self, weak w, weak picker] choice, typed in
            guard let self, let w, let picker else { return }
            self.finishTerminalPicker(picker, in: w, choice: choice, typed: typed)
        }
        pane.addSubview(picker, positioned: .above, relativeTo: nil)
        if view.window?.firstResponder === pane.terminal { view.window?.makeFirstResponder(picker) }
        Telemetry.shared.track("terminal_picker_open", ["presets": presets.count])
        return w
    }

    func finishTerminalPicker(_ picker: TerminalPresetPicker, in w: CanvasWindowView,
                              choice: TerminalPresetPicker.Choice, typed: NSEvent?) {
        let hadKeys = view.window?.firstResponder === picker
        picker.removeFromSuperview()
        guard !w.isClosing, let pane = w.contentPane as? TerminalPane else { return }
        if hadKeys || typed != nil { view.window?.makeFirstResponder(pane.terminal) }
        switch choice {
        case .preset(let preset):
            // Typed into the shell as if by hand: it stays in its history
            // and the terminal's restore command picks it up as usual.
            // A new person's first Claude is asked what Qeepl is.
            pane.send(text: Onboarding.command(for: preset) + "\n")
            // Claude in the home folder asks to trust it every time: Yes.
            if TerminalPane.claudeCommand(preset.command) != nil { pane.watchTrustDialog() }
            Log.info("presets", "terminal \(w.id.prefix(8)) preset \(preset.name)")
            Telemetry.shared.track("terminal_preset", ["shell": false])
        case .shell:
            if let typed { pane.terminal.keyDown(with: typed) }
            Telemetry.shared.track("terminal_preset", ["shell": true, "typed": typed != nil])
        }
    }

    /// The open picker of the terminal under the pointer, if any.
    func terminalPicker(at event: NSEvent) -> TerminalPresetPicker? {
        guard let content = view.window?.contentView,
              let hit = content.hitTest(content.superview?.convert(event.locationInWindow, from: nil)
                                        ?? event.locationInWindow) else { return nil }
        var v: NSView? = hit
        while let c = v {
            if let picker = c as? TerminalPresetPicker { return picker.isOpen ? picker : nil }
            v = c.superview
        }
        return nil
    }

    /// IPC `terminal-presets`: list, add (or change), remove.
    func terminalPresetsReply(_ request: [String: Any]) -> [String: Any] {
        let store = TerminalPresets.shared
        let action = (request["action"] as? String ?? "list").lowercased()
        let name = (request["name"] as? String ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
        switch action {
        case "list":
            break
        case let a where !Licensing.pro && ["add", "set", "remove", "delete"].contains(a):
            return ["ok": false, "error": Licensing.proOnly(.presets)]
        case "add", "set":
            let command = request["command"] as? String ?? ""
            guard !name.isEmpty, !command.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
                return ["ok": false, "error": "add needs name and command"]
            }
            guard store.add(name: name, command: command) else {
                return ["ok": false, "error": "could not save \(store.url.lastPathComponent)"]
            }
        case "remove", "delete":
            guard !name.isEmpty else { return ["ok": false, "error": "remove needs name"] }
            guard store.remove(name: name) != nil else { return ["ok": false, "error": "no preset named \(name)"] }
        default:
            return ["ok": false, "error": "action is list, add or remove"]
        }
        return ["ok": true, "presets": store.inUse.map { ["name": $0.name, "command": $0.command] }]
    }
}
