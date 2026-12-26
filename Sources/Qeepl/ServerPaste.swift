import AppKit

/// A picture or files pasted into a terminal on a server over ssh. Claude
/// there cannot read this Mac's pasteboard ("no image over SSH"), so they go
/// to the server through a second ssh of the same connection, into
/// ~/.cache/qeepl-paste, and their paths there are pasted in their place:
/// Claude on the server takes a pasted path of a picture as the picture.
enum ServerPaste {
    struct Item: Equatable {
        let name: String
        let data: Data?
        let file: URL?
    }

    /// Larger files are left out: a paste must not hang on minutes of upload.
    static let largest = 100 * 1024 * 1024

    /// What a paste would send: the files copied in Finder, or else a picture
    /// alone. Words on the pasteboard are pasted as words, as always.
    static func items(from pb: NSPasteboard, now: Date = Date()) -> [Item] {
        let stamp = Self.stamp(now)
        let files = (pb.readObjects(forClasses: [NSURL.self], options: [.urlReadingFileURLsOnly: true]) as? [URL]) ?? []
        let regular = files.filter { url in
            let values = try? url.resourceValues(forKeys: [.isRegularFileKey, .fileSizeKey])
            return values?.isRegularFile == true && (values?.fileSize ?? 0) <= largest
        }
        if !regular.isEmpty {
            return regular.map { Item(name: stamp + "-" + safeName($0.lastPathComponent), data: nil, file: $0) }
        }
        if pb.string(forType: .string) != nil { return [] }
        var png = pb.data(forType: .png)
        if png == nil, let image = NSImage(pasteboard: pb), let tiff = image.tiffRepresentation {
            png = NSBitmapImageRep(data: tiff)?.representation(using: .png, properties: [:])
        }
        guard let png, !png.isEmpty else { return [] }
        return [Item(name: "pasted-\(stamp).png", data: png, file: nil)]
    }

    static func stamp(_ date: Date) -> String {
        let f = DateFormatter()
        f.locale = Locale(identifier: "en_US_POSIX")
        f.dateFormat = "yyyyMMdd-HHmmss"
        return f.string(from: date)
    }

    /// A name the server's shell and Claude read as one word.
    static func safeName(_ name: String) -> String {
        let kept = name.unicodeScalars.map { CharacterSet.alphanumerics.contains($0) || "._-".unicodeScalars.contains($0) ? Character($0) : "-" }
        let s = String(kept).trimmingCharacters(in: CharacterSet(charactersIn: "-"))
        return s.isEmpty ? "file" : s
    }

    /// Writes what comes in on stdin to the file and says its full path.
    static func remoteCommand(name: String) -> String {
        let script = #"d="$HOME/.cache/qeepl-paste"; mkdir -p "$d" && cat > "$d/$1" && printf "%s" "$d/$1""#
        return "sh -c " + TerminalPane.shellQuote(script) + " qeepl-paste " + TerminalPane.shellQuote(name)
    }

    /// The ssh that carries one item: the window's connection, without a
    /// terminal, never asking for a password.
    static func arguments(connection: [String], name: String) -> [String] {
        var options = connection.dropFirst().filter { $0 != "-t" && $0 != "-tt" }
        options.insert(contentsOf: ["-T", "-o", "BatchMode=yes", "-o", "ConnectTimeout=10"], at: 0)
        return [connection.first ?? "ssh"] + options + [remoteCommand(name: name)]
    }

    /// Sends the items one by one; `done` gets the paths on the server in
    /// their order, or what went wrong, on the main queue.
    static func upload(_ items: [Item], connection: [String], done: @escaping @Sendable ([String], String?) -> Void) {
        DispatchQueue.global(qos: .userInitiated).async {
            var paths: [String] = []
            for item in items {
                let p = Process()
                p.executableURL = URL(fileURLWithPath: "/usr/bin/env")
                p.arguments = arguments(connection: connection, name: item.name)
                let out = Pipe(), err = Pipe()
                p.standardOutput = out
                p.standardError = err
                let input = Pipe()
                if let file = item.file {
                    // A file that cannot be read is not sent: with the pipe
                    // in its place and nothing ever closing it, the server's
                    // `cat` waited and the paste never ended (26.12).
                    guard let handle = try? FileHandle(forReadingFrom: file) else {
                        DispatchQueue.main.async { done(paths, "cannot read \(file.lastPathComponent)") }
                        return
                    }
                    p.standardInput = handle
                } else {
                    p.standardInput = input
                }
                do { try p.run() } catch {
                    DispatchQueue.main.async { done(paths, error.localizedDescription) }
                    return
                }
                if item.file == nil {
                    try? input.fileHandleForWriting.write(contentsOf: item.data ?? Data())
                    try? input.fileHandleForWriting.close()
                }
                let said = out.fileHandleForReading.readDataToEndOfFile()
                let complaint = err.fileHandleForReading.readDataToEndOfFile()
                p.waitUntilExit()
                let path = String(decoding: said, as: UTF8.self).trimmingCharacters(in: .whitespacesAndNewlines)
                guard p.terminationStatus == 0, path.hasPrefix("/") else {
                    let why = String(decoding: complaint, as: UTF8.self).trimmingCharacters(in: .whitespacesAndNewlines)
                    DispatchQueue.main.async { done(paths, why.isEmpty ? "ssh \(p.terminationStatus)" : String(why.suffix(200))) }
                    return
                }
                paths.append(path)
            }
            DispatchQueue.main.async { done(paths, nil) }
        }
    }
}
