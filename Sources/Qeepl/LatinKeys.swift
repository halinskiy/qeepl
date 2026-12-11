import AppKit
import Carbon.HIToolbox

/// Window search (Cmd+F) types Latin by key position whatever the layout is
/// (0.4.92): every title is English, so "ыуфкср" typed on a Russian layout
/// was always a miss. The letter a key gives on the current layout maps to
/// what the same key gives on the ASCII-capable layout (ABC/US); ASCII
/// characters stay as they are, so a pasted query keeps its punctuation.
enum LatinKeys {
    private static var cache: (source: String, map: [Character: Character])?

    static func latin(_ text: String) -> String {
        guard text.unicodeScalars.contains(where: { !$0.isASCII }) else { return text }
        let map = currentMap()
        return String(text.map { map[$0] ?? $0 })
    }

    /// Current layout's non-ASCII characters → the Latin character of the
    /// same key. Rebuilt only when the input source changes.
    static func currentMap() -> [Character: Character] {
        guard let current = TISCopyCurrentKeyboardLayoutInputSource()?.takeRetainedValue() else {
            return fallback
        }
        let id = stringProperty(current, kTISPropertyInputSourceID) ?? ""
        if let cache, cache.source == id { return cache.map }
        var map = fallback
        if let ascii = TISCopyCurrentASCIICapableKeyboardLayoutInputSource()?.takeRetainedValue() {
            map.merge(keyMap(from: current, to: ascii)) { _, layout in layout }
        }
        cache = (id, map)
        return map
    }

    /// Non-ASCII characters of `from` → the ASCII character of the same key on `to`.
    static func keyMap(from source: TISInputSource, to ascii: TISInputSource) -> [Character: Character] {
        var map: [Character: Character] = [:]
        withLayout(source) { from in
            withLayout(ascii) { to in
                for code in UInt16(0)..<128 {
                    for shift in [false, true] {
                        guard let a = translate(from, code, shift), let b = translate(to, code, shift),
                              a.unicodeScalars.contains(where: { !$0.isASCII }),
                              b.unicodeScalars.allSatisfy({ $0.isASCII && $0.value >= 0x20 && $0.value < 0x7F })
                        else { continue }
                        map[a] = b
                    }
                }
            }
        }
        return map
    }

    /// ЙЦУКЕН → QWERTY for Russian and Ukrainian, in case the layout data is
    /// unavailable (some input methods have none).
    static let fallback: [Character: Character] = {
        var map: [Character: Character] = [:]
        let lower = Array("йцукенгшщзхъфывапролджэячсмитьбюіїє")
        let latin = Array("qwertyuiop[]asdfghjkl;'zxcvbnm,.s]'")
        let upperLatin = Array("QWERTYUIOP{}ASDFGHJKL:\"ZXCVBNM<>S}\"")
        for (i, c) in lower.enumerated() {
            map[c] = latin[i]
            if let upper = String(c).uppercased().first, upper != c { map[upper] = upperLatin[i] }
        }
        return map
    }()

    private static func stringProperty(_ source: TISInputSource, _ key: CFString) -> String? {
        guard let raw = TISGetInputSourceProperty(source, key) else { return nil }
        return Unmanaged<CFString>.fromOpaque(raw).takeUnretainedValue() as String
    }

    private static func withLayout(_ source: TISInputSource, _ body: (UnsafePointer<UCKeyboardLayout>) -> Void) {
        guard let raw = TISGetInputSourceProperty(source, kTISPropertyUnicodeKeyLayoutData) else { return }
        let data = Unmanaged<CFData>.fromOpaque(raw).takeUnretainedValue()
        guard let bytes = CFDataGetBytePtr(data) else { return }
        bytes.withMemoryRebound(to: UCKeyboardLayout.self, capacity: 1) { body($0) }
    }

    private static func translate(_ layout: UnsafePointer<UCKeyboardLayout>, _ code: UInt16, _ shift: Bool) -> Character? {
        var dead: UInt32 = 0
        var length = 0
        var chars = [UniChar](repeating: 0, count: 4)
        let modifiers: UInt32 = shift ? UInt32(shiftKey >> 8) & 0xFF : 0
        let status = UCKeyTranslate(layout, code, UInt16(kUCKeyActionDown), modifiers, UInt32(LMGetKbdType()),
                                    OptionBits(kUCKeyTranslateNoDeadKeysMask), &dead, chars.count, &length, &chars)
        guard status == noErr, length == 1 else { return nil }
        return Character(String(utf16CodeUnits: chars, count: 1))
    }
}
