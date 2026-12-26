import Foundation
import Darwin
#if canImport(AppKit)
import AppKit
#endif

/// Self-contained, dependency-free telemetry client (shared lineage with
/// PTS / WGrid / Quirky). Diagnostic-grade: every event carries a full
/// environment envelope, a rolling breadcrumb trail is attached to errors and
/// crashes, and crashes (both NSException and fatal signals) are persisted to
/// disk and shipped on the next launch.
///
/// Privacy: this NEVER captures screen contents, recognised text, window
/// titles, clipboard, file paths or keystrokes. Only diagnostic signal:
/// counts, durations, success/failure, permission state, hardware/OS,
/// backtraces and app bundle identifiers. Error texts and crash reports go
/// through `Redact.forTelemetry` first (26.12): `Log.error` lines carried
/// `/Users/<name>` paths and the Mac's name.
public final class Telemetry {
    public static let shared = Telemetry()
    private init() {}

    // MARK: Config
    private var app = "?"
    private var ver = "?"
    private var build = "?"
    private var tester: String?
    private var endpoint: URL?
    private var ingestKey: String?
    private var started = false

    // MARK: Identity / session
    private var installID = ""
    private let sessionID = UUID().uuidString
    private var seq = 0
    private let launch = Date()

    // MARK: Infra
    private let q = DispatchQueue(label: "telemetry.queue", qos: .utility)
    private var queueURL: URL!
    private var crashDir: URL!

    // MARK: Breadcrumbs (rolling ring of recent events)
    private var breadcrumbs: [[String: Any]] = []
    private let breadcrumbMax = 40

    // MARK: Counters (aggregated high-frequency events)
    private var counters: [String: [String: Int]] = [:]
    private var throttle = ErrorThrottle()

    // MARK: Cached environment
    private lazy var osString = Self.osString()
    private lazy var arch = Self.arch()
    private lazy var model = Self.sysctlString("hw.model")

    // MARK: - Lifecycle

    /// Call once, early in applicationDidFinishLaunching.
    public func start(app: String, version: String, build: String,
                      endpoint: String, ingestKey: String? = nil, tester: String? = nil) {
        guard !started else { return }
        started = true
        self.app = app; self.ver = version; self.build = build; self.tester = tester
        self.ingestKey = ingestKey

        // Endpoint may be overridden at runtime without a rebuild.
        let epStr = ProcessInfo.processInfo.environment["TELEMETRY_ENDPOINT"]
            ?? UserDefaults.standard.string(forKey: "telemetry.endpoint")
            ?? endpoint
        self.endpoint = URL(string: epStr)

        installID = Self.persistedInstallID()

        let support = (try? FileManager.default.url(for: .applicationSupportDirectory,
            in: .userDomainMask, appropriateFor: nil, create: true)) ?? URL(fileURLWithPath: NSTemporaryDirectory())
        let dir = support.appendingPathComponent(app, isDirectory: true).appendingPathComponent("telemetry", isDirectory: true)
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        queueURL = dir.appendingPathComponent("queue.jsonl")
        crashDir = dir

        openCrashFile()
        installCrashHandlers()

        // Ship any crash reports left by a previous run, plus any unsent queue.
        q.async {
            self.drainCrashFiles()
            self.emitSysinfo()
        }
        track("launch", ["cold": true, "launch_s": round3(Date().timeIntervalSince(launch))])

        // Flushes are armed by new events (scheduleFlush), not by a repeating
        // timer: an idle app with an empty queue no longer wakes every 30 s,
        // and an offline one backs off instead of re-reading the queue file
        // twice a minute forever.
        DispatchQueue.main.async { [weak self] in
            #if canImport(AppKit)
            NotificationCenter.default.addObserver(forName: NSApplication.willTerminateNotification,
                object: nil, queue: .main) { [weak self] _ in self?.terminate() }
            #endif
        }
        flush() // send launch + leftovers promptly
    }

    private func terminate() {
        track("quit", ["session_s": Int(Date().timeIntervalSince(launch))])
        // Clean exit: no crash happened, drop our crash sentinel file.
        Self.closeCrashFile(remove: crashDir?.appendingPathComponent("\(sessionID).crash"))
        flushSync(timeout: 2.0)
    }

    // MARK: - Public API

    /// Record an arbitrary event. `data` must be JSON-serialisable and free of
    /// private content.
    public func track(_ type: String, _ data: [String: Any] = [:]) {
        q.async {
            self.seq += 1
            var ev = self.envelope(type: type)
            if !data.isEmpty { ev["data"] = Self.jsonSafe(data) }
            self.pushBreadcrumb(type: type, data: data)
            self.append(ev)
            self.refreshCrashContext()
        }
    }

    /// Record a recoverable error with the breadcrumb trail attached.
    /// The same error over and over is sent a few times an hour, the rest only
    /// counted (`ErrorThrottle`, 0.4.157).
    public func error(_ location: String, _ message: String, _ extra: [String: Any] = [:]) {
        q.async {
            let location = Redact.forTelemetry(location), message = Redact.forTelemetry(message)
            guard self.throttle.admit(location, message) else {
                self.counters["errors_repeated", default: [:]][String(location.prefix(40)), default: 0] += 1
                self.scheduleFlush()
                return
            }
            self.seq += 1
            var d: [String: Any] = ["where": location, "message": message, "breadcrumbs": self.breadcrumbs]
            for (k, v) in extra { d[k] = v }
            var ev = self.envelope(type: "error")
            ev["data"] = Self.jsonSafe(d)
            self.pushBreadcrumb(type: "error", data: ["where": location])
            self.append(ev)
            self.refreshCrashContext()
            self.flush()
        }
    }

    /// Accumulate a high-frequency counter; flushed as one aggregated event.
    public func bump(_ counter: String, group: String = "counters", by n: Int = 1) {
        q.async {
            self.counters[group, default: [:]][counter, default: 0] += n
            self.scheduleFlush()
        }
    }

    // MARK: - Flush scheduling (on q)

    /// Normal batching window; grows on failures up to 30 min, back to 30 s
    /// on the first successful send.
    private var flushDelay: TimeInterval = 30
    private var flushScheduled = false

    /// One-shot flush, armed by whatever produced data (append, bump) or by
    /// a failed send's backoff. Must run on `q`.
    private func scheduleFlush(after delay: TimeInterval? = nil) {
        guard !flushScheduled else { return }
        flushScheduled = true
        q.asyncAfter(deadline: .now() + (delay ?? flushDelay)) { [weak self] in
            guard let self else { return }
            self.flushScheduled = false
            self.doFlush(sync: false)
        }
    }

    /// Periodic liveness ping (call from the app if it has a natural tick).
    public func heartbeat(_ extra: [String: Any] = [:]) {
        var d: [String: Any] = ["uptime_s": Int(Date().timeIntervalSince(launch))]
        for (k, v) in extra { d[k] = v }
        track("heartbeat", d)
    }

    // MARK: - Envelope / breadcrumbs

    private func envelope(type: String) -> [String: Any] {
        var e: [String: Any] = [
            "app": app, "ver": ver, "build": build,
            "install_id": installID, "session_id": sessionID,
            "seq": seq, "type": type, "ts": Self.iso(Date()),
            "os": osString, "arch": arch, "model": model,
        ]
        if let t = tester { e["tester"] = t }
        return e
    }

    private func pushBreadcrumb(type: String, data: [String: Any]) {
        var b: [String: Any] = ["s": seq, "t": type, "ts": Self.iso(Date())]
        // keep breadcrumbs tiny: only scalar summary fields
        for (k, v) in data where (v is String || v is Int || v is Bool || v is Double) {
            b[k] = v
        }
        breadcrumbs.append(b)
        if breadcrumbs.count > breadcrumbMax { breadcrumbs.removeFirst(breadcrumbs.count - breadcrumbMax) }
    }

    private func emitSysinfo() {
        var d: [String: Any] = [
            "physical_mem_gb": round3(Double(ProcessInfo.processInfo.physicalMemory) / 1_073_741_824),
            "cpu_cores": ProcessInfo.processInfo.processorCount,
            "locale": Locale.current.identifier,
            "os_full": ProcessInfo.processInfo.operatingSystemVersionString,
        ]
        #if canImport(AppKit)
        d["displays"] = NSScreen.screens.map { s -> [String: Any] in
            ["w": Int(s.frame.width), "h": Int(s.frame.height), "scale": s.backingScaleFactor]
        }
        if let appearance = NSApp?.effectiveAppearance.bestMatch(from: [.darkAqua, .aqua]) {
            d["appearance"] = appearance == .darkAqua ? "dark" : "light"
        }
        #endif
        track("sysinfo", d)
    }

    // MARK: - Queue (append-only jsonl; sent lines removed on success)

    private func append(_ ev: [String: Any]) {
        guard let url = queueURL,
              let data = try? JSONSerialization.data(withJSONObject: ev) else { return }
        var line = data
        line.append(0x0A) // \n
        if let fh = try? FileHandle(forWritingTo: url) {
            defer { try? fh.close() }
            let size = (try? fh.seekToEnd()) ?? 0
            // Offline for weeks must not grow the queue forever: past the cap
            // it is cut to half, the oldest routine events first, errors and
            // crashes last; how many went is sent with the counters (26.12).
            if size > Self.queueCap, let raw = try? String(contentsOf: url, encoding: .utf8) {
                let lines = raw.split(separator: "\n", omittingEmptySubsequences: true)
                let cut = Self.trimmed(lines, toBytes: Self.queueCap / 2)
                if cut.dropped > 0 { counters["telemetry_queue", default: [:]]["dropped", default: 0] += cut.dropped }
                let kept = cut.kept.isEmpty ? "" : cut.kept.joined(separator: "\n") + "\n"
                try? kept.write(to: url, atomically: true, encoding: .utf8)
                if let fresh = try? FileHandle(forWritingTo: url) {
                    defer { try? fresh.close() }
                    _ = try? fresh.seekToEnd()
                    try? fresh.write(contentsOf: line)
                }
                return
            }
            try? fh.write(contentsOf: line)
        } else {
            try? line.write(to: url)
        }
        scheduleFlush()
    }

    static let queueCap = 5_242_880

    /// The queue cut to `bytes`: the oldest events go first, but routine ones
    /// (counters, heartbeats, tracks) before errors and crashes. The order of
    /// what stays is kept.
    static func trimmed(_ lines: [Substring], toBytes bytes: Int) -> (kept: [Substring], dropped: Int) {
        var total = lines.reduce(0) { $0 + $1.utf8.count + 1 }
        guard total > bytes else { return (lines, 0) }
        func important(_ line: Substring) -> Bool {
            line.contains("\"type\":\"error\"") || line.contains("\"type\":\"crash\"")
        }
        var drop = Set<Int>()
        for pass in [false, true] {
            for (i, line) in lines.enumerated() where total > bytes && !drop.contains(i) && important(line) == pass {
                drop.insert(i)
                total -= line.utf8.count + 1
            }
        }
        let kept = lines.enumerated().filter { !drop.contains($0.offset) }.map(\.element)
        return (kept, drop.count)
    }

    private func emitCounters() {
        for (group, counts) in counters where !counts.isEmpty {
            seq += 1
            var ev = envelope(type: group)
            ev["data"] = counts
            append(ev)
        }
        counters.removeAll()
    }

    private func flush() {
        q.async { self.doFlush(sync: false) }
    }

    private func flushSync(timeout: TimeInterval) {
        let sem = DispatchSemaphore(value: 0)
        q.async { self.doFlush(sync: true, done: { sem.signal() }) }
        _ = sem.wait(timeout: .now() + timeout)
    }

    /// One send at a time (0.4.157). Every error flushed at once, and while a
    /// send was on its way the next one posted the same lines again; each
    /// success then dropped its count from the head of the queue, so some
    /// events reached the server many times (a tester: one event 17 times) and
    /// others were dropped unsent.
    private var sending = false
    private var flushAgain = false

    private func doFlush(sync: Bool, done: (() -> Void)? = nil) {
        emitCounters()
        if sending { flushAgain = true; done?(); return }
        guard let ep = endpoint, let url = queueURL,
              let raw = try? String(contentsOf: url, encoding: .utf8), !raw.isEmpty else { done?(); return }
        let allLines = raw.split(separator: "\n", omittingEmptySubsequences: true).map(String.init)
        let batch = Array(allLines.prefix(300))
        guard !batch.isEmpty else { done?(); return }
        let events = batch.compactMap { line -> Any? in
            (line.data(using: .utf8)).flatMap { try? JSONSerialization.jsonObject(with: $0) }
        }
        guard let payload = try? JSONSerialization.data(withJSONObject: ["events": events]) else { done?(); return }

        var req = URLRequest(url: ep, timeoutInterval: sync ? 2 : 15)
        req.httpMethod = "POST"
        req.setValue("application/json", forHTTPHeaderField: "content-type")
        if let k = ingestKey { req.setValue(k, forHTTPHeaderField: "x-ik") }
        req.httpBody = payload

        let sentCount = batch.count
        let sent = Set(batch)
        let more = allLines.count > sentCount
        sending = true
        let task = URLSession.shared.dataTask(with: req) { [weak self] _, resp, _ in
            guard let self = self else { done?(); return }
            if let http = resp as? HTTPURLResponse, (200..<300).contains(http.statusCode) {
                self.q.async {
                    self.sending = false
                    if self.flushAgain { self.flushAgain = false; self.scheduleFlush(after: 2) }
                    self.dropSentLines(sent)
                    self.flushDelay = 30
                    // A backlog (after being offline) drains in quick steps
                    // instead of one batch per window.
                    if more { self.scheduleFlush(after: 2) }
                    done?()
                }
            } else {
                // Keep the queue; back off: 30 s, 1, 2, 4… up to 30 min.
                self.q.async {
                    self.sending = false
                    self.flushAgain = false
                    self.flushDelay = min(self.flushDelay * 2, 1800)
                    if !sync { self.scheduleFlush() }
                    done?()
                }
            }
        }
        task.resume()
    }

    /// The lines that went, by their text: the queue may have been cut while
    /// they were on their way, and dropping the first n then took unsent ones.
    private func dropSentLines(_ sent: Set<String>) {
        guard let url = queueURL,
              let raw = try? String(contentsOf: url, encoding: .utf8) else { return }
        let lines = raw.split(separator: "\n", omittingEmptySubsequences: true).map(String.init)
        let remaining = lines.filter { !sent.contains($0) }
        if remaining.isEmpty {
            try? FileManager.default.removeItem(at: url)
        } else {
            try? (remaining.joined(separator: "\n") + "\n").write(to: url, atomically: true, encoding: .utf8)
        }
    }

    // MARK: - Crash capture

    private static var crashFD: Int32 = -1
    private static var crashContext = ContiguousArray<CChar>([0])

    private func openCrashFile() {
        let path = crashDir.appendingPathComponent("\(sessionID).crash").path
        Self.crashFD = open(path, O_WRONLY | O_CREAT | O_TRUNC, 0o644)
    }

    private func refreshCrashContext() {
        var ctx = envelope(type: "crash")
        ctx["data"] = ["breadcrumbs": breadcrumbs, "captured": "context at last event before crash"]
        guard let d = try? JSONSerialization.data(withJSONObject: ctx),
              var s = String(data: d, encoding: .utf8) else { return }
        s += "\n"
        var arr = ContiguousArray<CChar>()
        arr.append(contentsOf: s.utf8CString)
        Self.crashContext = arr
    }

    /// Exceptions AppKit reports on its own (display-cycle crashes never
    /// reach the uncaught-exception handler): same sentinel format, plus a
    /// log line so `qeeplctl logs` shows the reason too.
    func noteException(_ exc: NSException) {
        Telemetry.writeCrashFD(marker: "\n--NSEXCEPTION \(exc.name.rawValue)--\nreason: \(exc.reason ?? "")\n"
            + exc.callStackSymbols.joined(separator: "\n") + "\n")
        Log.error("crash", "NSException \(exc.name.rawValue): \(exc.reason ?? "no reason")")
    }

    private func installCrashHandlers() {
        NSSetUncaughtExceptionHandler { exc in
            Telemetry.writeCrashFD(marker: "\n--NSEXCEPTION \(exc.name.rawValue)--\nreason: \(exc.reason ?? "")\n"
                + exc.callStackSymbols.joined(separator: "\n") + "\n")
        }
        for sig in [SIGABRT, SIGSEGV, SIGBUS, SIGILL, SIGFPE, SIGTRAP] {
            signal(sig) { s in Telemetry.handleSignal(s) }
        }
    }

    /// Async-signal-safe-ish: write pre-serialised context + backtrace to the
    /// already-open fd, then re-raise the default handler.
    private static func handleSignal(_ s: Int32) {
        if crashFD >= 0 {
            crashContext.withUnsafeBufferPointer { p in
                if let base = p.baseAddress { _ = write(crashFD, base, strlen(base)) }
            }
            _ = "\n--SIGNAL ".withCString { write(crashFD, $0, strlen($0)) }
            writeInt(crashFD, s)
            _ = "--\n".withCString { write(crashFD, $0, strlen($0)) }
            var frames = [UnsafeMutableRawPointer?](repeating: nil, count: 128)
            let n = backtrace(&frames, 128)
            backtrace_symbols_fd(&frames, n, crashFD)
        }
        signal(s, SIG_DFL)
        raise(s)
    }

    private static func writeCrashFD(marker: String) {
        guard crashFD >= 0 else { return }
        crashContext.withUnsafeBufferPointer { p in
            if let base = p.baseAddress { _ = write(crashFD, base, strlen(base)) }
        }
        _ = marker.withCString { write(crashFD, $0, strlen($0)) }
    }

    private static func closeCrashFile(remove url: URL?) {
        if crashFD >= 0 { close(crashFD); crashFD = -1 }
        if let url = url { try? FileManager.default.removeItem(at: url) }
    }

    private static func writeInt(_ fd: Int32, _ v: Int32) {
        withUnsafeTemporaryAllocation(of: CChar.self, capacity: 16) { buf in
            var n = v < 0 ? 0 : v, i = 15
            if n == 0 { buf[i] = 48; i -= 1 }
            while n > 0 && i >= 0 { buf[i] = CChar(48 + Int(n % 10)); n /= 10; i -= 1 }
            _ = write(fd, buf.baseAddress!.advanced(by: i + 1), 15 - i)
        }
    }

    /// On next launch, convert leftover .crash files into crash events.
    private func drainCrashFiles() {
        let files = (try? FileManager.default.contentsOfDirectory(at: crashDir,
            includingPropertiesForKeys: nil)) ?? []
        for f in files where f.pathExtension == "crash" {
            if f.lastPathComponent == "\(sessionID).crash" { continue } // our own fresh sentinel
            defer { try? FileManager.default.removeItem(at: f) }
            guard let content = try? String(contentsOf: f, encoding: .utf8), !content.isEmpty else { continue }
            let parts = content.split(separator: "\n", maxSplits: 1, omittingEmptySubsequences: false)
            if let first = parts.first, let d = first.data(using: .utf8),
               var ev = (try? JSONSerialization.jsonObject(with: d)) as? [String: Any] {
                var data = (ev["data"] as? [String: Any]) ?? [:]
                data["report"] = parts.count > 1 ? Redact.forTelemetry(String(parts[1])) : ""
                ev["data"] = data
                ev["type"] = "crash"
                append(ev)
            } else {
                var ev = envelope(type: "crash")
                ev["data"] = ["report": Redact.forTelemetry(content)]
                append(ev)
            }
        }
    }

    // MARK: - Environment helpers

    private static func persistedInstallID() -> String {
        let key = "telemetry.install_id"
        if let v = UserDefaults.standard.string(forKey: key) { return v }
        let v = UUID().uuidString
        UserDefaults.standard.set(v, forKey: key)
        return v
    }

    private static func osString() -> String {
        let v = ProcessInfo.processInfo.operatingSystemVersion
        return "macOS \(v.majorVersion).\(v.minorVersion).\(v.patchVersion)"
    }

    private static func arch() -> String {
        #if arch(arm64)
        return "arm64"
        #elseif arch(x86_64)
        return "x86_64"
        #else
        return sysctlString("hw.machine")
        #endif
    }

    private static func sysctlString(_ name: String) -> String {
        var size = 0
        sysctlbyname(name, nil, &size, nil, 0)
        guard size > 0 else { return "?" }
        var buf = [CChar](repeating: 0, count: size)
        sysctlbyname(name, &buf, &size, nil, 0)
        return String(cString: buf)
    }

    private static let isoFormatter: ISO8601DateFormatter = {
        let f = ISO8601DateFormatter()
        f.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        return f
    }()

    private static func iso(_ d: Date) -> String {
        isoFormatter.string(from: d)
    }

    /// Drop anything that isn't cleanly JSON-serialisable so a bad payload can
    /// never break the queue.
    private static func jsonSafe(_ d: [String: Any]) -> [String: Any] {
        JSONSerialization.isValidJSONObject(d) ? d : ["_unserialisable": String(describing: d)]
    }
}

private func round3(_ v: Double) -> Double { (v * 1000).rounded() / 1000 }

/// The same error (place and message, memory addresses aside) goes out at
/// most `perHour` times an hour; the rest only count (0.4.157). From 0.4.148 a
/// hand-cursor bug raised on every mouse move over a button: three Macs sent
/// over 10,000 rows in a few hours and filled the telemetry database's daily
/// write limit on my Cloudflare.
struct ErrorThrottle {
    static let perHour = 5
    private var seen: [String: (count: Int, since: Date)] = [:]

    static func key(_ location: String, _ message: String) -> String {
        location + "|" + String(message.replacingOccurrences(of: "0x[0-9a-fA-F]+", with: "0x", options: .regularExpression).prefix(200))
    }

    /// True when this one may go out.
    mutating func admit(_ location: String, _ message: String, now: Date = Date()) -> Bool {
        let key = Self.key(location, message)
        var s = seen[key] ?? (0, now)
        if now.timeIntervalSince(s.since) > 3600 { s = (0, now) }
        s.count += 1
        seen[key] = s
        if seen.count > 500 { seen = seen.filter { now.timeIntervalSince($0.value.since) <= 3600 } }
        return s.count <= Self.perHour
    }
}
