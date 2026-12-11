import Foundation

enum TerminalMouseInput {
    static let reset = "\u{1b}[?9l\u{1b}[?1000l\u{1b}[?1002l\u{1b}[?1003l"
        + "\u{1b}[?1005l\u{1b}[?1006l\u{1b}[?1015l\u{1b}[?1016l"

    /// A single packet produced by SwiftTerm: legacy/UTF-8, SGR (including
    /// pixel coordinates), or urxvt. Pasted text and keyboard CSI stay intact.
    static func isReport(_ data: Data) -> Bool {
        var bytes = data[...]
        if bytes.starts(with: [0x1b, 0x5b]) { bytes = bytes.dropFirst(2) }
        else if bytes.first == 0x9b { bytes = bytes.dropFirst() }
        else { return false }
        if bytes.first == 0x4d { return (4...13).contains(bytes.count) }
        guard bytes.last == 0x4d || bytes.last == 0x6d else { return false }
        bytes = bytes.dropLast()
        if bytes.first == 0x3c { bytes = bytes.dropFirst() }
        let fields = bytes.split(separator: 0x3b, omittingEmptySubsequences: false)
        return fields.count == 3 && fields.allSatisfy {
            !$0.isEmpty && $0.allSatisfy { (0x30...0x39).contains($0) }
        }
    }
}
