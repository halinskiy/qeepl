import Foundation
import CryptoKit
import Darwin

/// Acknowledged chunks bound memory on both Macs; no file contents ever go
/// through NSPasteboard. All filesystem work runs on a utility queue.
enum RemoteFileTransfer {
    static let version = 1
    /// A host that takes a batch without pasting it (`quiet`, 0.4.515) says
    /// `fileQuiet` in its hello.
    static let quietVersion = 1
    static let chunkBytes = 262_144
    static let maxFiles = 64
    static let maxFileBytes = 1_073_741_824
    static let maxBatchBytes = 2_147_483_648
    static let timeout: TimeInterval = 60

    struct Failure: LocalizedError {
        let message: String
        init(_ message: String) { self.message = message }
        var errorDescription: String? { message }
    }

    static func validName(_ name: String) -> Bool {
        !name.isEmpty && name != "." && name != ".." && name.utf8.count <= 255
            && !name.contains("/") && !hasControlCharacters(name)
    }

    private static func hasControlCharacters(_ text: String) -> Bool {
        text.unicodeScalars.contains { CharacterSet.controlCharacters.contains($0) }
    }

    static func pasteText(for paths: [String]) throws -> String {
        guard !paths.isEmpty, paths.allSatisfy({ $0.hasPrefix("/") && !hasControlCharacters($0) }) else {
            throw Failure("The destination path contains characters that cannot be pasted safely")
        }
        return paths.map { "'" + $0.replacingOccurrences(of: "'", with: "'\\''") + "'" }.joined(separator: " ") + " "
    }

    static func hex(_ digest: SHA256.Digest) -> String {
        digest.map { String(format: "%02x", $0) }.joined()
    }

    /// Only our unfinished batch folders are disposable after an app crash.
    static func removeAbandonedTransfers(in root: URL) {
        guard let children = try? FileManager.default.contentsOfDirectory(at: root, includingPropertiesForKeys: nil) else { return }
        for child in children where child.lastPathComponent.hasPrefix(".incoming-") {
            let suffix = String(child.lastPathComponent.dropFirst(".incoming-".count))
            if UUID(uuidString: suffix) != nil { try? FileManager.default.removeItem(at: child) }
        }
    }
}

/// One receiver per authenticated connection. Its methods are confined to a
/// serial I/O queue; paths are published only after every size/hash matches.
final class RemoteFileTransferReceiver {
    private let root: URL
    private var transfer: String?
    private var directory: URL?
    private var finalDirectory: URL?
    private var files: [(name: String, size: Int)] = []
    private var index = 0
    private var offset = 0
    private var file: FileHandle?
    private var hash = SHA256()
    private var committed = false

    init(root: URL) { self.root = root }

    func receive(_ request: [String: Any]) throws -> [String: Any] {
        guard let id = request["transfer"] as? String, UUID(uuidString: id) != nil else {
            throw RemoteFileTransfer.Failure("Invalid file transfer ID")
        }
        let command = request["cmd"] as? String
        if command == "file-begin" {
            guard transfer == nil else { throw RemoteFileTransfer.Failure("A file transfer is already running") }
            guard let target = request["id"] as? String, !target.isEmpty,
                  let manifest = request["files"] as? [[String: Any]],
                  (1...RemoteFileTransfer.maxFiles).contains(manifest.count) else {
                throw RemoteFileTransfer.Failure("Drop between 1 and 64 files")
            }
            var total = 0
            let checked = try manifest.map { item -> (name: String, size: Int) in
                guard let name = item["name"] as? String, RemoteFileTransfer.validName(name),
                      let size = item["size"] as? Int, (0...RemoteFileTransfer.maxFileBytes).contains(size) else {
                    throw RemoteFileTransfer.Failure("Invalid filename or file over 1 GB")
                }
                total += size
                guard total <= RemoteFileTransfer.maxBatchBytes else {
                    throw RemoteFileTransfer.Failure("A file drop cannot exceed 2 GB")
                }
                return (name, size)
            }
            let fm = FileManager.default
            try fm.createDirectory(at: root, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
            // Never use the peer's ID as an on-disk name: connections may
            // reuse an ID, and a second drop must never overwrite a first.
            let localID = UUID().uuidString
            let incoming = root.appendingPathComponent(".incoming-" + localID, isDirectory: true)
            try fm.createDirectory(at: incoming, withIntermediateDirectories: false, attributes: [.posixPermissions: 0o700])
            directory = incoming
            finalDirectory = root.appendingPathComponent(localID, isDirectory: true)
            transfer = id
            files = checked
            do { try openCurrentFile() } catch { cancel(); throw error }
            return ack(id, step: "begin")
        }
        guard transfer == id, !committed else { throw RemoteFileTransfer.Failure("File transfer is no longer active") }
        switch command {
        case "file-chunk":
            guard request["index"] as? Int == index, request["offset"] as? Int == offset,
                  index < files.count, let encoded = request["data"] as? String,
                  encoded.utf8.count <= ((RemoteFileTransfer.chunkBytes + 2) / 3) * 4,
                  let bytes = Data(base64Encoded: encoded), !bytes.isEmpty,
                  bytes.count <= RemoteFileTransfer.chunkBytes, bytes.count <= files[index].size - offset,
                  let file else { throw RemoteFileTransfer.Failure("Invalid or out-of-order file chunk") }
            try file.write(contentsOf: bytes)
            hash.update(data: bytes)
            offset += bytes.count
            return ack(id, step: "chunk", fields: ["index": index, "offset": offset])
        case "file-end":
            guard request["index"] as? Int == index, index < files.count,
                  offset == files[index].size, let expected = request["sha256"] as? String,
                  expected == RemoteFileTransfer.hex(hash.finalize()) else {
                throw RemoteFileTransfer.Failure("File size or checksum did not match; nothing was pasted")
            }
            try file?.synchronize()
            try file?.close()
            file = nil
            let finishedIndex = index
            index += 1
            offset = 0
            hash = SHA256()
            if index < files.count { try openCurrentFile() }
            return ack(id, step: "file", fields: ["index": finishedIndex])
        case "file-commit":
            guard index == files.count, let directory, let finalDirectory else {
                throw RemoteFileTransfer.Failure("The file transfer is incomplete; nothing was pasted")
            }
            try FileManager.default.moveItem(at: directory, to: finalDirectory)
            self.directory = finalDirectory
            committed = true
            let paths = files.enumerated().map { finalDirectory.appendingPathComponent(String($0.offset), isDirectory: true).appendingPathComponent($0.element.name).path }
            // Validate before the caller ever addresses the terminal.
            _ = try RemoteFileTransfer.pasteText(for: paths)
            return ack(id, step: "complete", fields: ["paths": paths])
        default:
            throw RemoteFileTransfer.Failure("Unknown file transfer command")
        }
    }

    private func openCurrentFile() throws {
        guard let directory else { throw RemoteFileTransfer.Failure("File transfer directory is missing") }
        let folder = directory.appendingPathComponent(String(index), isDirectory: true)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: false, attributes: [.posixPermissions: 0o700])
        let path = folder.appendingPathComponent(files[index].name).path
        let fd = Darwin.open(path, O_WRONLY | O_CREAT | O_EXCL | O_NOFOLLOW, 0o600)
        guard fd >= 0 else { throw NSError(domain: NSPOSIXErrorDomain, code: Int(errno)) }
        file = FileHandle(fileDescriptor: fd, closeOnDealloc: true)
    }

    private func ack(_ id: String, step: String, fields: [String: Any] = [:]) -> [String: Any] {
        fields.merging(["event": "file-transfer", "transfer": id, "ok": true, "step": step]) { _, new in new }
    }

    /// Called only after the exact terminal received its quoted paths.
    func acceptCompleted() {
        guard committed else { return }
        directory = nil
        cancel()
    }

    func cancel() {
        try? file?.close()
        file = nil
        if let directory { try? FileManager.default.removeItem(at: directory) }
        directory = nil
        finalDirectory = nil
        transfer = nil
        files = []
        index = 0
        offset = 0
        hash = SHA256()
        committed = false
    }

    deinit { cancel() }
}

/// Main-queue protocol coordinator. Disk writes and checksums stay off the UI
/// queue. A pipelining peer cannot queue an unbounded number of writes.
final class RemoteFileTransferHostSession {
    private let receiver: RemoteFileTransferReceiver
    private let queue: DispatchQueue
    private let resolveTarget: (String) -> AnyObject?
    private let paste: (String, String) -> Bool
    private let respond: ([String: Any]) -> Void
    private let timeout: TimeInterval
    private var deadline: DispatchWorkItem?
    private var generation = 0
    private var activeID: String?
    private var target = ""
    // Profile copies preserve window IDs. Pin this particular pane for one
    // batch, rather than letting an async commit target a replacement pane.
    private weak var targetObject: AnyObject?
    private var processing = false
    /// This batch pastes nothing: the sender puts the paths into its own words.
    private var quiet = false

    init(root: URL, queue: DispatchQueue = DispatchQueue(label: "qeepl.file-receiver", qos: .utility),
         timeout: TimeInterval = RemoteFileTransfer.timeout,
         resolveTarget: @escaping (String) -> AnyObject?,
         paste: @escaping (String, String) -> Bool,
         respond: @escaping ([String: Any]) -> Void) {
        receiver = RemoteFileTransferReceiver(root: root)
        self.queue = queue
        self.timeout = timeout
        self.resolveTarget = resolveTarget
        self.paste = paste
        self.respond = respond
    }

    func receive(_ request: [String: Any]) {
        guard let id = request["transfer"] as? String, UUID(uuidString: id) != nil else { return }
        if request["cmd"] as? String == "file-cancel" {
            if id == activeID { cancel() }
            return
        }
        if request["cmd"] as? String == "file-begin", activeID == nil {
            activeID = id
            target = request["id"] as? String ?? ""
            targetObject = resolveTarget(target)
            quiet = request["quiet"] as? Bool == true
        }
        guard activeID == id, !processing else {
            fail(id, "Invalid or overlapping file transfer")
            return
        }
        guard targetStillAvailable() else {
            fail(id, "The destination terminal is closed, locked or frozen; nothing was pasted")
            return
        }
        deadline?.cancel()
        let token = generation
        let timeoutItem = DispatchWorkItem { [weak self] in
            guard let self, self.generation == token, self.activeID == id else { return }
            self.fail(id, "File transfer timed out; drop the files again")
        }
        deadline = timeoutItem
        DispatchQueue.main.asyncAfter(deadline: .now() + timeout, execute: timeoutItem)
        processing = true
        queue.async { [weak self, receiver] in
            let result = Result { try receiver.receive(request) }
            DispatchQueue.main.async { [weak self] in
                guard let self, self.generation == token, self.activeID == id else { return }
                self.processing = false
                switch result {
                case .failure(let error): self.fail(id, error.localizedDescription)
                case .success(let ack):
                    if ack["step"] as? String == "complete" {
                        guard let paths = ack["paths"] as? [String],
                              let text = try? RemoteFileTransfer.pasteText(for: paths),
                              self.targetStillAvailable(), self.quiet || self.paste(self.target, text) else {
                            self.fail(id, "The destination terminal is closed, locked or frozen; nothing was pasted")
                            return
                        }
                        // Queue before accepting another begin, so only this
                        // completed batch survives a later disconnect.
                        self.queue.async { receiver.acceptCompleted() }
                        self.deadline?.cancel()
                        self.deadline = nil
                        self.activeID = nil
                        self.targetObject = nil
                        self.quiet = false
                        self.generation += 1
                    }
                    self.respond(ack)
                }
            }
        }
    }

    private func targetStillAvailable() -> Bool {
        guard let targetObject, let current = resolveTarget(target) else { return false }
        return current === targetObject
    }

    private func fail(_ id: String, _ message: String) {
        cancel()
        respond(["event": "file-transfer", "transfer": id, "ok": false, "error": message])
    }

    func cancel() {
        generation += 1
        deadline?.cancel()
        deadline = nil
        activeID = nil
        targetObject = nil
        processing = false
        quiet = false
        queue.async { [receiver] in receiver.cancel() }
    }

    deinit {
        deadline?.cancel()
        queue.async { [receiver] in receiver.cancel() }
    }
}

/// Source descriptor stays open for the whole transfer. fstat rejects pipes,
/// directories and changed sources; O_NOFOLLOW rejects symlinks explicitly.
private final class RemoteTransferSource {
    let url: URL
    let handle: FileHandle
    let size: Int
    private let original: stat
    private let scopedAccess: Bool

    init(url: URL) throws {
        guard url.isFileURL, RemoteFileTransfer.validName(url.lastPathComponent) else {
            throw RemoteFileTransfer.Failure("Drop regular files with valid filenames")
        }
        let scoped = url.startAccessingSecurityScopedResource()
        let fd = Darwin.open(url.path, O_RDONLY | O_NOFOLLOW | O_NONBLOCK)
        guard fd >= 0 else {
            if scoped { url.stopAccessingSecurityScopedResource() }
            throw RemoteFileTransfer.Failure("Cannot read \(url.lastPathComponent). Symbolic links are not supported")
        }
        var info = stat()
        guard fstat(fd, &info) == 0, (info.st_mode & S_IFMT) == S_IFREG else {
            Darwin.close(fd)
            if scoped { url.stopAccessingSecurityScopedResource() }
            throw RemoteFileTransfer.Failure("Folders and special files are not supported. Compress the folder first")
        }
        guard info.st_size >= 0, info.st_size <= RemoteFileTransfer.maxFileBytes else {
            Darwin.close(fd)
            if scoped { url.stopAccessingSecurityScopedResource() }
            throw RemoteFileTransfer.Failure("\(url.lastPathComponent) is over the 1 GB file limit")
        }
        self.url = url
        handle = FileHandle(fileDescriptor: fd, closeOnDealloc: true)
        size = Int(info.st_size)
        original = info
        scopedAccess = scoped
    }

    func validateUnchanged() throws {
        var current = stat()
        guard fstat(handle.fileDescriptor, &current) == 0,
              current.st_size == original.st_size,
              current.st_mtimespec.tv_sec == original.st_mtimespec.tv_sec,
              current.st_mtimespec.tv_nsec == original.st_mtimespec.tv_nsec,
              current.st_ctimespec.tv_sec == original.st_ctimespec.tv_sec,
              current.st_ctimespec.tv_nsec == original.st_ctimespec.tv_nsec else {
            throw RemoteFileTransfer.Failure("\(url.lastPathComponent) changed while being sent; drop it again")
        }
    }

    deinit {
        try? handle.close()
        if scopedAccess { url.stopAccessingSecurityScopedResource() }
    }
}

/// All state and reads are confined to `queue`; callbacks run on main. The
/// next chunk is not read until the host has written and acknowledged this
/// one, which supplies backpressure even on a very slow link.
final class RemoteFileTransferSender {
    let id = UUID().uuidString
    private let urls: [URL]
    private let target: String
    private let queue = DispatchQueue(label: "qeepl.file-sender", qos: .utility)
    private let timeout: TimeInterval
    private let send: ([String: Any]) -> Void
    private let completed: ([String]) -> Void
    private let failed: (String) -> Void
    private let progress: (Int, Int) -> Void
    /// The host keeps the files and only says their paths, pasting nothing
    /// (0.4.515: the bot puts them into its own words).
    private let quiet: Bool
    private var sources: [RemoteTransferSource] = []
    private var index = 0
    private var offset = 0
    private var totalBytes = 0
    private var sentBytes = 0
    private var hash = SHA256()
    private var expectedStep = ""
    private var active = true
    private var deadline: DispatchWorkItem?
    private var lastProgress = Date.distantPast

    init(urls: [URL], target: String, quiet: Bool = false, timeout: TimeInterval = RemoteFileTransfer.timeout,
         send: @escaping ([String: Any]) -> Void,
         completed: @escaping ([String]) -> Void, failed: @escaping (String) -> Void,
         progress: @escaping (Int, Int) -> Void = { _, _ in }) {
        self.urls = urls
        self.target = target
        self.quiet = quiet
        self.timeout = timeout
        self.send = send
        self.completed = completed
        self.failed = failed
        self.progress = progress
    }

    func start() {
        queue.async { [self] in
            guard active, expectedStep.isEmpty else { return }
            do {
                guard (1...RemoteFileTransfer.maxFiles).contains(urls.count) else {
                    throw RemoteFileTransfer.Failure("Drop between 1 and 64 files")
                }
                sources = try urls.map { try RemoteTransferSource(url: $0) }
                totalBytes = sources.reduce(0) { $0 + $1.size }
                guard totalBytes <= RemoteFileTransfer.maxBatchBytes else {
                    throw RemoteFileTransfer.Failure("A file drop cannot exceed 2 GB")
                }
                var begin: [String: Any] = ["cmd": "file-begin", "id": target,
                                            "files": sources.map { ["name": $0.url.lastPathComponent, "size": $0.size] as [String: Any] }]
                if quiet { begin["quiet"] = true }
                transmit(begin, expecting: "begin")
            } catch { fail(error.localizedDescription) }
        }
    }

    func receive(_ reply: [String: Any]) {
        queue.async { [self] in
            guard active, reply["transfer"] as? String == id else { return }
            deadline?.cancel()
            deadline = nil
            guard reply["ok"] as? Bool == true else {
                fail(reply["error"] as? String ?? "File transfer failed")
                return
            }
            guard !expectedStep.isEmpty, reply["step"] as? String == expectedStep else {
                fail("Invalid file acknowledgement; nothing was pasted")
                return
            }
            switch expectedStep {
            case "begin": sendNextChunk()
            case "chunk":
                guard reply["index"] as? Int == index, reply["offset"] as? Int == offset else {
                    fail("Invalid file offset acknowledgement; nothing was pasted")
                    return
                }
                sendNextChunk()
            case "file":
                guard reply["index"] as? Int == index else {
                    fail("Invalid file acknowledgement; nothing was pasted")
                    return
                }
                index += 1
                offset = 0
                hash = SHA256()
                if index == sources.count { transmit(["cmd": "file-commit"], expecting: "complete") }
                else { sendNextChunk() }
            case "complete":
                guard let paths = reply["paths"] as? [String], paths.count == sources.count else {
                    fail("Host did not confirm the transferred paths")
                    return
                }
                active = false
                sources = []
                DispatchQueue.main.async { [completed] in completed(paths) }
            default: fail("Invalid file acknowledgement")
            }
        }
    }

    private func sendNextChunk() {
        do {
            let source = sources[index]
            try source.validateUnchanged()
            if offset == source.size {
                guard (try source.handle.read(upToCount: 1) ?? Data()).isEmpty else {
                    throw RemoteFileTransfer.Failure("\(source.url.lastPathComponent) changed while being sent")
                }
                try source.validateUnchanged()
                transmit(["cmd": "file-end", "index": index, "sha256": RemoteFileTransfer.hex(hash.finalize())], expecting: "file")
                return
            }
            let count = min(RemoteFileTransfer.chunkBytes, source.size - offset)
            let bytes = try source.handle.read(upToCount: count) ?? Data()
            guard bytes.count == count else {
                throw RemoteFileTransfer.Failure("\(source.url.lastPathComponent) was truncated while being sent")
            }
            hash.update(data: bytes)
            let start = offset
            offset += bytes.count
            sentBytes += bytes.count
            transmit(["cmd": "file-chunk", "index": index, "offset": start, "data": bytes.base64EncodedString()], expecting: "chunk")
            if Date().timeIntervalSince(lastProgress) >= 1 {
                lastProgress = Date()
                let sent = sentBytes, total = totalBytes
                DispatchQueue.main.async { [progress] in progress(sent, total) }
            }
        } catch { fail(error.localizedDescription) }
    }

    private func transmit(_ message: [String: Any], expecting step: String) {
        expectedStep = step
        let request = message.merging(["transfer": id]) { _, new in new }
        let item = DispatchWorkItem { [weak self] in
            self?.fail("File transfer timed out; reconnect and drop the files again")
        }
        deadline = item
        queue.asyncAfter(deadline: .now() + timeout, execute: item)
        DispatchQueue.main.async { [send] in send(request) }
    }

    func cancel(_ message: String = "File transfer cancelled") {
        queue.async { [self] in fail(message) }
    }

    private func fail(_ message: String) {
        guard active else { return }
        active = false
        deadline?.cancel()
        deadline = nil
        sources = []
        DispatchQueue.main.async { [failed] in failed(message) }
    }

    deinit { deadline?.cancel() }
}
