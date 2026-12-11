import AppKit

enum TerminalKeyboard {
    /// SwiftTerm reports Ctrl+с as CSI 1089::99;5u. Codex's crossterm
    /// ignores the third (base-layout) key code, so it sees Cyrillic с,
    /// not Ctrl+C. Promote the reported ASCII fallback for non-Latin Ctrl
    /// letters, keeping Kitty's modifiers, repeat and release information.
    /// Latin layouts retain their own bindings (e.g. Dvorak Ctrl+J).
    static func compatibleControlKeys(_ data: ArraySlice<UInt8>) -> ArraySlice<UInt8> {
        guard data.count >= 8, data.count <= 96,
              data.starts(with: [0x1b, 0x5b]), data.last == 0x75 else { return data }
        let body = data.dropFirst(2).dropLast()
        guard body.allSatisfy({ (48...57).contains($0) || $0 == 58 || $0 == 59 }) else { return data }
        var fields = String(decoding: body, as: UTF8.self).components(separatedBy: ";")
        guard fields.count >= 2 else { return data }
        let keys = fields[0].components(separatedBy: ":")
        guard keys.count == 3, let primary = UInt32(keys[0]), primary > 127,
              let base = UInt32(keys[2]), (97...122).contains(base),
              let modifierField = fields[1].split(separator: ":", omittingEmptySubsequences: false).first,
              let encodedModifiers = UInt32(modifierField),
              encodedModifiers > 0 else { return data }
        let modifiers = encodedModifiers - 1
        // Ctrl, optionally Shift and lock states; leave Alt/Super/Hyper/Meta alone.
        guard modifiers & 4 != 0, modifiers & 58 == 0 else { return data }
        fields[0] = String(base)
        if modifiers & 1 != 0, !keys[1].isEmpty {
            fields[0] += ":\(base - 32)"
        }
        return ArraySlice(Array(("\u{1b}[" + fields.joined(separator: ";") + "u").utf8))
    }

    static func isPasteKey(_ event: NSEvent) -> Bool {
        let text = event.charactersIgnoringModifiers?.lowercased() ?? ""
        if text == "v" { return true }
        // AppKit can give a C0 character for Ctrl+V or a Cyrillic letter.
        // Preserve other printable ASCII bindings on non-QWERTY layouts.
        if let scalar = text.unicodeScalars.first, (32...126).contains(scalar.value) { return false }
        return event.keyCode == 9
    }
}
