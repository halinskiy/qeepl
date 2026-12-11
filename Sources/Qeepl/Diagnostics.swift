import AppKit
import Darwin

/// Life-of-the-app diagnostics (0.4.95). 11.11 Qeepl closed twice with only
/// "quit requested, sender pid=0" in the log and nobody could tell who or
/// what closed it. Now every way in and out of the app leaves a line: who
/// launched it, who asked it to quit (with the process chain and command
/// line), hold ⌘Q, signals, a previous run that died without a clean quit,
/// and the Mac around it (sleep, lock, memory pressure, frontmost app).
/// This is my own app: the local log keeps everything, titles too.
enum ProcessLookup {
    static func path(_ pid: pid_t) -> String? {
        var buf = [CChar](repeating: 0, count: 4 * Int(MAXPATHLEN))
        guard proc_pidpath(pid, &buf, UInt32(buf.count)) > 0 else { return nil }
        return String(cString: buf)
    }

    static func name(_ pid: pid_t) -> String {
        if let app = NSRunningApplication(processIdentifier: pid)?.localizedName { return app }
        return path(pid).map { URL(fileURLWithPath: $0).lastPathComponent } ?? "?"
    }

    static func parent(_ pid: pid_t) -> pid_t? {
        var info = proc_bsdinfo()
        let size = Int32(MemoryLayout<proc_bsdinfo>.size)
        guard proc_pidinfo(pid, PROC_PIDTBSDINFO, 0, &info, size) == size else { return nil }
        return pid_t(info.pbi_ppid)
    }

    /// argv joined by spaces, from KERN_PROCARGS2 (argc, exec path, padding, argv).
    static func commandLine(_ pid: pid_t, limit: Int = 240) -> String? {
        var mib: [Int32] = [CTL_KERN, KERN_PROCARGS2, pid]
        var size = 0
        guard sysctl(&mib, 3, nil, &size, nil, 0) == 0, size > 4 else { return nil }
        var buf = [UInt8](repeating: 0, count: size)
        guard sysctl(&mib, 3, &buf, &size, nil, 0) == 0, size > 4 else { return nil }
        let argc = buf.withUnsafeBytes { $0.load(as: Int32.self) }
        var i = 4
        while i < size, buf[i] != 0 { i += 1 }   // exec path
        while i < size, buf[i] == 0 { i += 1 }   // padding
        var args: [String] = []
        while i < size, args.count < Int(argc) {
            let start = i
            while i < size, buf[i] != 0 { i += 1 }
            args.append(String(decoding: buf[start..<i], as: UTF8.self))
            i += 1
        }
        let line = args.joined(separator: " ")
        return line.count > limit ? String(line.prefix(limit)) + "…" : line
    }

    /// "osascript[812] `osascript -e quit app "Qeepl"` ← zsh[700] ← claude[650] ← Qeepl[1]"
    static func describe(_ pid: pid_t, depth: Int = 5) -> String {
        guard pid > 0 else { return "pid \(pid)" }
        var parts: [String] = []
        var current = pid
        for level in 0..<depth {
            var part = "\(name(current))[\(current)]"
            if level == 0, let cmd = commandLine(current) { part += " `\(cmd)`" }
            parts.append(part)
            guard let p = parent(current), p > 1, p != current else {
                if current != 1 { parts.append("launchd[1]") }
                break
            }
            current = p
        }
        return parts.joined(separator: " ← ")
    }
}

func fourCC(_ code: UInt32) -> String {
    let bytes = [24, 16, 8, 0].map { UInt8((code >> $0) & 0xFF) }
    let s = String(decoding: bytes, as: UTF8.self)
    return bytes.allSatisfy({ $0 >= 32 && $0 < 127 }) ? s : String(code)
}

/// Process resources for the periodic stats line.
enum ResourceStats {
    static func line() -> String {
        var info = proc_taskinfo()
        let size = Int32(MemoryLayout<proc_taskinfo>.size)
        let pid = getpid()
        var rss = 0.0, threads = 0
        if proc_pidinfo(pid, PROC_PIDTASKINFO, 0, &info, size) == size {
            rss = Double(info.pti_resident_size) / 1_048_576
            threads = Int(info.pti_threadnum)
        }
        var phys = task_vm_info_data_t()
        var count = mach_msg_type_number_t(MemoryLayout<task_vm_info_data_t>.size / MemoryLayout<natural_t>.size)
        let kr = withUnsafeMutablePointer(to: &phys) {
            $0.withMemoryRebound(to: integer_t.self, capacity: Int(count)) {
                task_info(mach_task_self_, task_flavor_t(TASK_VM_INFO), $0, &count)
            }
        }
        let footprint = kr == KERN_SUCCESS ? Double(phys.phys_footprint) / 1_048_576 : 0
        var usage = rusage()
        getrusage(RUSAGE_SELF, &usage)
        let cpu = Double(usage.ru_utime.tv_sec + usage.ru_stime.tv_sec)
            + Double(usage.ru_utime.tv_usec + usage.ru_stime.tv_usec) / 1_000_000
        let fdBytes = proc_pidinfo(pid, PROC_PIDLISTFDS, 0, nil, 0)
        let fds = fdBytes > 0 ? Int(fdBytes) / MemoryLayout<proc_fdinfo>.size : 0
        let children = proc_listchildpids(pid, nil, 0)
        return String(format: "footprint=%.0fMB rss=%.0fMB cpu=%.0fs threads=%d fds=%d children=%d thermal=%@",
                      footprint, rss, cpu, threads, fds, children, thermalName())
    }

    static func thermalName() -> String {
        switch ProcessInfo.processInfo.thermalState {
        case .nominal: return "nominal"
        case .fair: return "fair"
        case .serious: return "serious"
        case .critical: return "critical"
        @unknown default: return "?"
        }
    }
}

/// What the previous run left behind, so a run that died without a clean
/// quit (SIGKILL, jetsam, power loss, a hang force-quit) shows up on the
/// next launch. Lives next to the log, so test copies keep their own.
struct RunState: Codable {
    var pid: Int32
    var version: String
    var build: String
    var launchedAt: Date
    var aliveAt: Date
    var clean = false
    var quitReason: String?
    var quitAt: Date?

    static let url = Log.directory.appendingPathComponent("run-state.json")

    static func load() -> RunState? {
        guard let data = try? Data(contentsOf: url) else { return nil }
        let d = JSONDecoder()
        d.dateDecodingStrategy = .iso8601
        return try? d.decode(RunState.self, from: data)
    }

    func save() {
        let e = JSONEncoder()
        e.dateEncodingStrategy = .iso8601
        guard let data = try? e.encode(self) else { return }
        try? data.write(to: Self.url, options: .atomic)
    }
}

@MainActor
enum Lifecycle {
    /// Set by the code path that quits on purpose (hold ⌘Q, update install,
    /// a signal) right before NSApp.terminate, so the quit line says why.
    static var quitReason: String?
    private static var state: RunState?
    private static var aliveTimer: Timer?
    private static var observers: [NSObjectProtocol] = []
    private static var memorySource: DispatchSourceMemoryPressure?
    private static var signalSource: DispatchSourceRead?
    private static var lastFrontmost = ""
    private static let launched = Date()

    // MARK: Launch

    /// The open-application event, captured in applicationWillFinishLaunching.
    static var launchEvent: NSAppleEventDescriptor?

    static func appWillLaunch() {
        let me = getpid()
        var who = "parent " + ProcessLookup.describe(getppid(), depth: 3)
        if let event = launchEvent {
            let sender = event.attributeDescriptor(forKeyword: keySenderPIDAttr)?.int32Value ?? 0
            who += ", event \(fourCC(event.eventClass))/\(fourCC(event.eventID))"
            if sender > 0, sender != me { who += " from " + ProcessLookup.describe(sender) }
        }
        let updated = UserDefaults.standard.bool(forKey: "update.relaunchInBackground")
        var boot = timeval()
        var size = MemoryLayout<timeval>.size
        var mib: [Int32] = [CTL_KERN, KERN_BOOTTIME]
        let bootAt = sysctl(&mib, 2, &boot, &size, nil, 0) == 0
            ? Date(timeIntervalSince1970: TimeInterval(boot.tv_sec)) : nil
        Log.info("life", "launched pid=\(me) by \(who)\(updated ? ", after an update" : "")"
                 + (bootAt.map { ", Mac up since \(stamp($0))" } ?? ""))
        reportPreviousRun()
        state = RunState(pid: me, version: AppDelegate.versionString, build: AppDelegate.buildString,
                         launchedAt: launched, aliveAt: Date())
        state?.save()
    }

    private static func reportPreviousRun() {
        guard let prev = RunState.load() else { return }
        let down = Int(Date().timeIntervalSince(prev.quitAt ?? prev.aliveAt))
        if prev.clean {
            Log.info("life", "previous run pid=\(prev.pid) \(prev.version) quit at \(stamp(prev.quitAt ?? prev.aliveAt))"
                     + " (\(prev.quitReason ?? "?")), closed for \(duration(down))")
            return
        }
        let reports = crashReports(since: prev.launchedAt)
        let how = reports.isEmpty
            ? "no crash report: killed (SIGKILL, force quit, memory) or the Mac lost power"
            : "crash report \(reports.joined(separator: ", "))"
        Log.error("life", "previous run pid=\(prev.pid) \(prev.version) (\(prev.build)) ended without a clean quit;"
                  + " last alive \(stamp(prev.aliveAt)), \(how)")
        Telemetry.shared.track("abrupt_exit", ["version": prev.version, "build": prev.build,
                                               "crash_report": !reports.isEmpty,
                                               "session_s": Int(prev.aliveAt.timeIntervalSince(prev.launchedAt))])
    }

    private static func crashReports(since: Date) -> [String] {
        let fm = FileManager.default
        let dirs = [fm.homeDirectoryForCurrentUser.appendingPathComponent("Library/Logs/DiagnosticReports"),
                    URL(fileURLWithPath: "/Library/Logs/DiagnosticReports")]
        var found: [String] = []
        for dir in dirs {
            let files = (try? fm.contentsOfDirectory(at: dir, includingPropertiesForKeys: [.contentModificationDateKey])) ?? []
            for f in files where f.lastPathComponent.hasPrefix("Qeepl") || f.lastPathComponent.contains("Qeepl") {
                let m = (try? f.resourceValues(forKeys: [.contentModificationDateKey]))?.contentModificationDate
                if let m, m >= since { found.append(f.lastPathComponent) }
            }
        }
        return found
    }

    // MARK: Running

    static func start() {
        aliveTimer = Timer.scheduledTimer(withTimeInterval: 60, repeats: true) { _ in
            MainActor.assumeIsolated {
                state?.aliveAt = Date()
                state?.save()
            }
        }
        aliveTimer?.tolerance = 10
        installSignalHandlers()
        watchSystem()
    }

    static func logStats(windows: Int, working: Int) {
        Log.info("stats", ResourceStats.line() + " windows=\(windows) agents_working=\(working)"
                 + " up=\(duration(Int(Date().timeIntervalSince(launched))))")
    }

    // MARK: Quit

    /// One line with everything known about this quit request.
    static func describeQuit(event: NSAppleEventDescriptor?, canvas: CanvasViewController?) -> String {
        var parts: [String] = []
        if let quitReason { parts.append("reason: \(quitReason)") }
        if let event {
            var e = "apple event \(fourCC(event.eventClass))/\(fourCC(event.eventID))"
            let sender = event.attributeDescriptor(forKeyword: keySenderPIDAttr)?.int32Value ?? 0
            if sender > 0 { e += " from " + ProcessLookup.describe(sender) }
            if let why = event.paramDescriptor(forKeyword: kAEQuitReason) {
                e += ", system quit reason \(fourCC(why.typeCodeValue != 0 ? why.typeCodeValue : why.enumCodeValue))"
            }
            parts.append(e)
        } else if quitReason == nil {
            parts.append("no apple event, current event: " + describe(NSApp?.currentEvent))
        }
        let front = NSWorkspace.shared.frontmostApplication
        parts.append("frontmost \(front?.localizedName ?? "?")[\(front?.processIdentifier ?? 0)]")
        if let canvas {
            let all = canvas.canvasWindows
            if let active = all.first(where: { $0.isActiveWindow }) {
                parts.append("active window \(active.id.prefix(8)) \"\(active.title)\"")
            }
            let busy = all.filter {
                switch $0.agentState { case .working, .asking: return true; default: return false }
            }
            parts.append("\(all.count) windows, \(busy.count) agents working"
                         + (busy.isEmpty ? "" : " (" + busy.map { "\($0.id.prefix(8)) \"\($0.title)\"" }
                            .joined(separator: ", ") + ")"))
        }
        parts.append("up \(duration(Int(Date().timeIntervalSince(launched))))")
        return parts.joined(separator: "; ")
    }

    static func describe(_ event: NSEvent?) -> String {
        guard let event else { return "none" }
        switch event.type {
        case .keyDown, .keyUp:
            return "key \(event.type == .keyDown ? "down" : "up") code=\(event.keyCode)"
                + " chars=\(event.charactersIgnoringModifiers ?? "")"
                + " mods=\(modifiers(event.modifierFlags))\(event.isARepeat ? " repeat" : "")"
        case .leftMouseDown, .leftMouseUp, .rightMouseDown, .rightMouseUp:
            return "mouse \(event.type.rawValue) in \(event.window?.title ?? "menu")"
        default:
            return "type \(event.type.rawValue)"
        }
    }

    static func modifiers(_ f: NSEvent.ModifierFlags) -> String {
        var s = ""
        if f.contains(.control) { s += "⌃" }
        if f.contains(.option) { s += "⌥" }
        if f.contains(.shift) { s += "⇧" }
        if f.contains(.command) { s += "⌘" }
        return s.isEmpty ? "-" : s
    }

    static func didTerminate() {
        state?.clean = true
        state?.quitAt = Date()
        state?.quitReason = quitReason ?? "quit"
        state?.save()
        Log.info("life", "clean quit after \(duration(Int(Date().timeIntervalSince(launched)))); "
                 + ResourceStats.line())
    }

    // MARK: Signals

    private static func installSignalHandlers() {
        var fds: [Int32] = [-1, -1]
        guard pipe(&fds) == 0 else { return }
        signalWriteFD = fds[1]
        _ = fcntl(fds[1], F_SETFL, O_NONBLOCK)
        for sig in [SIGTERM, SIGINT, SIGHUP] {
            var action = sigaction()
            action.__sigaction_u.__sa_sigaction = qeeplSignalHandler
            action.sa_flags = SA_SIGINFO
            sigemptyset(&action.sa_mask)
            sigaction(sig, &action, nil)
        }
        let source = DispatchSource.makeReadSource(fileDescriptor: fds[0], queue: .main)
        source.setEventHandler {
            var b: UInt8 = 0
            _ = read(fds[0], &b, 1)
            MainActor.assumeIsolated {
                let name = String(cString: strsignal(caughtSignal))
                let from = caughtSignalPID > 0 ? ProcessLookup.describe(caughtSignalPID) : "unknown sender"
                let why = "signal \(caughtSignal) (\(name)) from \(from)"
                Log.warn("life", why + "; quitting cleanly")
                Telemetry.shared.track("signal_quit", ["signal": Int(caughtSignal),
                                                       "sender": ProcessLookup.name(caughtSignalPID)])
                quitReason = why
                AppDelegate.quitConfirmed = true
                NSApp.terminate(nil)
            }
        }
        source.resume()
        signalSource = source
    }

    // MARK: The Mac around the app

    private static func watchSystem() {
        let ws = NSWorkspace.shared.notificationCenter
        func on(_ center: NotificationCenter, _ name: Notification.Name, _ text: @escaping (Notification) -> String) {
            observers.append(center.addObserver(forName: name, object: nil, queue: .main) { n in
                Log.info("system", text(n))
            })
        }
        on(ws, NSWorkspace.willSleepNotification) { _ in "Mac going to sleep" }
        on(ws, NSWorkspace.didWakeNotification) { _ in "Mac woke up" }
        on(ws, NSWorkspace.screensDidSleepNotification) { _ in "displays asleep" }
        on(ws, NSWorkspace.screensDidWakeNotification) { _ in "displays awake" }
        on(ws, NSWorkspace.willPowerOffNotification) { _ in "Mac logging out / restarting / shutting down" }
        on(ws, NSWorkspace.sessionDidResignActiveNotification) { _ in "user session inactive (switched user or login window)" }
        on(ws, NSWorkspace.sessionDidBecomeActiveNotification) { _ in "user session active again" }
        on(ws, NSWorkspace.didLaunchApplicationNotification) { n in
            let app = n.userInfo?[NSWorkspace.applicationUserInfoKey] as? NSRunningApplication
            return "app launched: \(app?.localizedName ?? "?")[\(app?.processIdentifier ?? 0)] \(app?.bundleIdentifier ?? "")"
        }
        on(ws, NSWorkspace.didTerminateApplicationNotification) { n in
            let app = n.userInfo?[NSWorkspace.applicationUserInfoKey] as? NSRunningApplication
            return "app quit: \(app?.localizedName ?? "?")[\(app?.processIdentifier ?? 0)]"
        }
        observers.append(ws.addObserver(forName: NSWorkspace.didActivateApplicationNotification, object: nil,
                                        queue: .main) { n in
            let app = n.userInfo?[NSWorkspace.applicationUserInfoKey] as? NSRunningApplication
            let name = app?.localizedName ?? "?"
            MainActor.assumeIsolated {
                guard name != lastFrontmost else { return }
                lastFrontmost = name
                Log.info("system", "frontmost: \(name)[\(app?.processIdentifier ?? 0)]")
            }
        })
        let dist = DistributedNotificationCenter.default()
        on(dist, Notification.Name("com.apple.screenIsLocked")) { _ in "screen locked" }
        on(dist, Notification.Name("com.apple.screenIsUnlocked")) { _ in "screen unlocked" }
        on(dist, Notification.Name("com.apple.screensaver.didstart")) { _ in "screensaver started" }
        on(dist, Notification.Name("com.apple.screensaver.didstop")) { _ in "screensaver stopped" }
        on(.default, ProcessInfo.thermalStateDidChangeNotification) { _ in
            "thermal state \(ResourceStats.thermalName())"
        }
        on(.default, Notification.Name.NSProcessInfoPowerStateDidChange) { _ in
            "low power mode \(ProcessInfo.processInfo.isLowPowerModeEnabled ? "on" : "off")"
        }
        on(.default, NSApplication.didChangeScreenParametersNotification) { _ in
            "displays: " + NSScreen.screens.map {
                "\($0.localizedName) \(Int($0.frame.width))×\(Int($0.frame.height))@\(Int($0.backingScaleFactor))x"
            }.joined(separator: ", ")
        }
        let mem = DispatchSource.makeMemoryPressureSource(eventMask: [.warning, .critical, .normal], queue: .main)
        mem.setEventHandler {
            let e = mem.data
            let level = e.contains(.critical) ? "critical" : e.contains(.warning) ? "warning" : "normal"
            let line = "memory pressure \(level); " + ResourceStats.line()
            if level == "normal" { Log.info("system", line) } else { Log.warn("system", line) }
        }
        mem.resume()
        memorySource = mem
    }

    // MARK: Formatting

    private static let stampFormatter: DateFormatter = {
        let f = DateFormatter()
        f.dateFormat = "dd.MM HH:mm:ss"
        return f
    }()

    static func stamp(_ d: Date) -> String { stampFormatter.string(from: d) }

    static func duration(_ s: Int) -> String {
        if s < 120 { return "\(s)s" }
        if s < 7200 { return "\(s / 60)m" }
        if s < 172_800 { return "\(s / 3600)h\(s % 3600 / 60)m" }
        return "\(s / 86400)d\(s % 86400 / 3600)h"
    }
}

// Signal handler state: only async-signal-safe work happens in the handler
// (store two ints, write one byte); the log line is written on main.
private var signalWriteFD: Int32 = -1
private var caughtSignal: Int32 = 0
private var caughtSignalPID: pid_t = 0

private func qeeplSignalHandler(_ sig: Int32, _ info: UnsafeMutablePointer<__siginfo>?,
                                _ ctx: UnsafeMutableRawPointer?) {
    if caughtSignal != 0 {
        // Second signal while the clean quit is stuck: die the old way.
        signal(sig, SIG_DFL)
        raise(sig)
        return
    }
    caughtSignal = sig
    caughtSignalPID = info?.pointee.si_pid ?? 0
    var b: UInt8 = 1
    _ = write(signalWriteFD, &b, 1)
}
