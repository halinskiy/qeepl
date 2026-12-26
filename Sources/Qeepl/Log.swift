import Foundation

/// File logger: every diagnostic line lands in ~/Library/Logs/Qeepl/qeepl.log
/// so problems on a remote Mac can be read back over IPC (`qeeplctl logs`)
/// without a debugger. Errors are mirrored to the unified log via NSLog.
enum Log {
    private static let queue = DispatchQueue(label: "qeepl.log", qos: .utility)
    private static let maxBytes: UInt64 = 20 * 1024 * 1024

    static let directory: URL = {
        // Test copies (QEEPL_SUPPORT_DIR) keep their log next to their
        // session: two processes appending to one file corrupt it, each
        // writes at its own offset.
        if let override = ProcessInfo.processInfo.environment["QEEPL_SUPPORT_DIR"] {
            return URL(fileURLWithPath: override, isDirectory: true)
        }
        if let tests = SessionStore.testsDirectory { return tests }
        let base = FileManager.default.urls(for: .libraryDirectory, in: .userDomainMask)[0]
        return base.appendingPathComponent("Logs/Qeepl", isDirectory: true)
    }()
    static let fileURL = directory.appendingPathComponent("qeepl.log")

    private static var handle: FileHandle?
    /// Bytes written since the last rotation check; checked every ~512 KB so
    /// a process that runs for weeks still rotates (open()-time rotation
    /// alone never fires while the app stays up).
    private static var bytesSinceCheck: UInt64 = 0

    private static let stamp: ISO8601DateFormatter = {
        let f = ISO8601DateFormatter()
        f.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        return f
    }()

    static func info(_ tag: String, _ message: String) { write("INFO", tag, message) }
    static func warn(_ tag: String, _ message: String) { write("WARN", tag, message) }

    static func error(_ tag: String, _ message: String) {
        write("ERROR", tag, message)
        NSLog("Qeepl [%@] %@", tag, Redact.secrets(in: message))
        // Telemetry takes out what must not leave the Mac (paths, names).
        Telemetry.shared.error(tag, message)
    }

    private static func write(_ level: String, _ tag: String, _ message: String) {
        let now = Date()
        queue.async {
            // No token, key or license in the log (26.12): agents read it back.
            let line = "\(stamp.string(from: now)) [\(level)] [\(tag)] \(oneLine(Redact.secrets(in: message)))\n"
            if handle == nil { open() }
            guard let h = handle, let data = line.data(using: .utf8) else { return }
            do {
                try h.write(contentsOf: data)
                bytesSinceCheck += UInt64(data.count)
                if bytesSinceCheck > 524_288 {
                    bytesSinceCheck = 0
                    if let size = try? h.offset(), size > maxBytes {
                        try? h.close()
                        handle = nil
                        open()  // rotates: the file is over the cap
                    }
                }
            } catch {
                handle = nil
            }
        }
    }

    /// One message, one line (26.12): text from another Mac with a line break
    /// in it would make lines of its own, dated and levelled like real ones,
    /// and agents read the log back.
    static func oneLine(_ message: String) -> String {
        guard message.contains(where: \.isNewline) else { return message }
        var out = String.UnicodeScalarView()
        for scalar in message.unicodeScalars {
            switch scalar {
            case "\n": out.append(contentsOf: "\\n".unicodeScalars)
            case "\r": out.append(contentsOf: "\\r".unicodeScalars)
            case "\u{0B}", "\u{0C}", "\u{85}", "\u{2028}", "\u{2029}": out.append(" ")
            default: out.append(scalar)
            }
        }
        return String(out)
    }

    private static func open() {
        let fm = FileManager.default
        try? fm.createDirectory(at: directory, withIntermediateDirectories: true)
        // Rotate a grown log once per open: keep three previous generations
        // (0.4.95: 4 x 20 MB, weeks of history for "what happened").
        if let size = (try? fm.attributesOfItem(atPath: fileURL.path)[.size]) as? UInt64,
           size > maxBytes {
            func gen(_ n: Int) -> URL { directory.appendingPathComponent("qeepl.log.\(n)") }
            try? fm.removeItem(at: gen(3))
            try? fm.moveItem(at: gen(2), to: gen(3))
            try? fm.moveItem(at: gen(1), to: gen(2))
            try? fm.moveItem(at: fileURL, to: gen(1))
        }
        if !fm.fileExists(atPath: fileURL.path) {
            fm.createFile(atPath: fileURL.path, contents: nil)
        }
        handle = try? FileHandle(forWritingTo: fileURL)
        _ = try? handle?.seekToEnd()
    }

    /// Last `count` lines of the live log, for `qeeplctl logs`. Reads only
    /// the file's last 256 KB: `logs` is served on the main thread (IPC), and
    /// loading a multi-megabyte log there froze the UI on every call.
    static func tail(_ count: Int) -> [String] {
        let n = max(1, min(count, 500))
        return queue.sync {
            try? handle?.synchronize()
            guard let h = try? FileHandle(forReadingFrom: fileURL) else { return [] }
            defer { try? h.close() }
            let size = (try? h.seekToEnd()) ?? 0
            let want: UInt64 = 262_144
            try? h.seek(toOffset: size > want ? size - want : 0)
            guard let data = try? h.readToEnd() else { return [] }
            return lines(of: data, torn: size > want, count: n)
        }
    }

    /// The last `count` lines of a read from the log's end. A read that
    /// begins mid-file may cut a character in two: decoded leniently, so the
    /// whole tail is not lost for one torn byte (26.12: `logs` came back
    /// empty), and the torn first line is dropped.
    static func lines(of data: Data, torn: Bool, count: Int) -> [String] {
        let text = String(decoding: data, as: UTF8.self)
        var lines = text.split(separator: "\n", omittingEmptySubsequences: true)
        // The first line of a mid-file read is usually a torn fragment.
        if torn, lines.count > 1 { lines.removeFirst() }
        return lines.suffix(max(1, count)).map(String.init)
    }
}

extension ISO8601DateFormatter {
    /// Plain dates for replies and payloads ("2026-11-24T08:30:00Z"): one
    /// formatter, not one per task in every note reply (0.4.171). It is
    /// thread-safe.
    static let shared = ISO8601DateFormatter()
    /// Claude's transcript times carry milliseconds ("…T16:04:12.142Z").
    static let fractional: ISO8601DateFormatter = {
        let f = ISO8601DateFormatter()
        f.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        return f
    }()
}
