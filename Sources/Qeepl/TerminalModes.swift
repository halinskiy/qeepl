import Foundation

/// The screen modes a program switched on, followed from the output itself
/// (0.4.195): SwiftTerm keeps its engine private. A shell that outlives Qeepl
/// set them long ago, before the saved history tail starts, so a clean quit
/// writes them at the end of the history (`tail`) for the next Qeepl.
struct TerminalModes {
    /// DEC private modes that are on: cursor keys, mouse, focus, paste, alt screen.
    private(set) var on: Set<Int> = []
    /// `CSI ? 25 l`: the program hid the cursor.
    private(set) var cursorHidden = false
    /// Kitty keyboard flags stack (`CSI > n u` pushes, `CSI < n u` pops).
    private(set) var kitty: [Int] = []
    /// Bytes of an escape sequence cut by the end of a chunk.
    private var carry: [UInt8] = []

    static let tracked: Set<Int> = [1, 9, 47, 1000, 1002, 1003, 1004, 1005, 1006, 1015, 1047, 1049, 2004]

    mutating func reset() {
        on = []
        cursorHidden = false
        kitty = []
        carry = []
    }

    mutating func feed<S: Sequence>(_ bytes: S) where S.Element == UInt8 {
        var buf = carry
        buf.append(contentsOf: bytes)
        carry = []
        var i = 0
        let n = buf.count
        while i < n {
            guard buf[i] == 0x1B else { i += 1; continue }
            if i + 1 >= n { carry = Array(buf[i...]); return }
            if buf[i + 1] == 0x63 { reset(); i += 2; continue }        // ESC c
            guard buf[i + 1] == 0x5B else { i += 1; continue }         // ESC [
            var j = i + 2
            if j >= n { carry = Array(buf[i...]); return }
            let lead = buf[j]
            let privateLead = lead == 0x3F || lead == 0x3E || lead == 0x3C || lead == 0x3D   // ? > < =
            if privateLead { j += 1 }
            var params: [Int] = []
            var current: Int?
            var done = false
            while j < n, j - i < 40 {
                let b = buf[j]
                if b >= 0x30, b <= 0x39 {
                    current = (current ?? 0) * 10 + Int(b - 0x30)
                    if current! > 100_000 { break }
                } else if b == 0x3B {
                    params.append(current ?? 0); current = nil
                } else {
                    if let c = current { params.append(c) }
                    if privateLead { apply(lead: lead, final: b, params: params) }
                    j += 1
                    done = true
                    break
                }
                j += 1
            }
            if !done {
                if j >= n, j - i < 40 { carry = Array(buf[i...]); return }
                i += 2
                continue
            }
            i = j
        }
    }

    private mutating func apply(lead: UInt8, final: UInt8, params: [Int]) {
        switch (lead, final) {
        case (0x3F, 0x68), (0x3F, 0x6C):                              // CSI ? … h / l
            let set = final == 0x68
            for p in params {
                if p == 25 { cursorHidden = !set; continue }
                guard Self.tracked.contains(p) else { continue }
                if set { on.insert(p) } else { on.remove(p) }
            }
        case (0x3E, 0x75):                                            // CSI > n u
            kitty.append(params.first ?? 0)
            if kitty.count > 16 { kitty.removeFirst() }
        case (0x3C, 0x75):                                            // CSI < n u
            let count = max(1, params.first ?? 1)
            kitty.removeLast(min(count, kitty.count))
        case (0x3D, 0x75):                                            // CSI = flags ; mode u
            let flags = params.first ?? 0
            let mode = params.count > 1 ? params[1] : 1
            if kitty.isEmpty { kitty = [0] }
            switch mode {
            case 2: kitty[kitty.count - 1] |= flags
            case 3: kitty[kitty.count - 1] &= ~flags
            default: kitty[kitty.count - 1] = flags
            }
        default:
            break
        }
    }

    /// The sequences that switch the same modes on in a fresh terminal.
    var tail: String {
        var s = ""
        // The alternate screen first: the rest applies to the screen in front.
        for alt in [1049, 1047, 47] where on.contains(alt) { s += "\u{1b}[?\(alt)h" }
        for m in on.sorted() where ![1049, 1047, 47].contains(m) { s += "\u{1b}[?\(m)h" }
        if cursorHidden { s += "\u{1b}[?25l" }
        for f in kitty { s += "\u{1b}[>\(f)u" }
        return s
    }
}
