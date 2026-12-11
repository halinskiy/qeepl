import AppKit

/// One Qeepl per support folder. macOS opens an app by its bundle id, and
/// any copy of Qeepl.app on the disk (an old build left in a temp folder, the
/// canary copy) may be the one it picks. Such a copy ran on the real folder
/// next to the real Qeepl (08.12): it took the control socket and the shells
/// from the pty keeper, and the person's terminals broke. So a copy that is
/// not /Applications/Qeepl.app hands the launch over to it, and a second
/// process on the same folder steps aside.
enum OnlyOne {
    static let installed = "/Applications/Qeepl.app"
    private static var lockFD: Int32 = -1

    /// Call before anything else runs; exits the process if it must not run.
    static func claimOrLeave() {
        guard NSClassFromString("XCTestCase") == nil else { return }
        let env = ProcessInfo.processInfo.environment
        let bundle = Bundle.main.bundleURL.standardizedFileURL.path
        if mustHandOver(bundle: bundle, env: env, installedExists: FileManager.default.fileExists(atPath: installed)) {
            Log.info("app", "a copy of Qeepl at \(bundle) was opened on the real folder; handing over to \(installed)")
            leave(opening: true)
        }
        let dir = SessionStore.directory
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        guard let fd = lock(dir, wait: 20) else {
            // Only another Qeepl app is a reason to leave: a lock held by
            // anything else (a leaked descriptor) must never keep Qeepl out.
            let others = NSRunningApplication.runningApplications(withBundleIdentifier: Bundle.main.bundleIdentifier ?? "com.empq.qeepl")
                .filter { $0.processIdentifier != getpid() && !$0.isTerminated }
            if others.isEmpty {
                Log.error("app", "the Qeepl lock is held but no other Qeepl runs; starting anyway")
                return
            }
            Log.info("app", "another Qeepl already runs on \(dir.path); this one (\(bundle)) leaves")
            leave(opening: false)
        }
        lockFD = fd  // held for the whole life of the process
    }

    /// The lock file. Opened close-on-exec: shells and the pty keeper are
    /// started by Qeepl, and in 0.4.396 they inherited the descriptor and
    /// with it the lock, so the Qeepl after an update waited for its own
    /// shells and left; the Mac stayed without Qeepl. A new name, because
    /// shells of 0.4.396 still hold the old file.
    static let lockName = "qeepl-instance.lock"

    /// The folder's lock, waiting up to `wait` seconds for a Qeepl that is
    /// quitting (an update, a restart); nil while another process holds it.
    static func lock(_ dir: URL, wait: TimeInterval = 0) -> Int32? {
        let fd = open(dir.appendingPathComponent(lockName).path, O_CREAT | O_RDWR | O_CLOEXEC, 0o600)
        guard fd >= 0 else { return nil }
        let until = Date().addingTimeInterval(wait)
        while flock(fd, LOCK_EX | LOCK_NB) != 0 {
            if Date() >= until { close(fd); return nil }
            usleep(200_000)
        }
        return fd
    }

    /// A copy outside /Applications runs only as a test copy.
    static func mustHandOver(bundle: String, env: [String: String], installedExists: Bool) -> Bool {
        env["QEEPL_SUPPORT_DIR"] == nil && bundle != installed && installedExists
    }

    private static func leave(opening: Bool) -> Never {
        let others = NSRunningApplication.runningApplications(withBundleIdentifier: Bundle.main.bundleIdentifier ?? "com.empq.qeepl")
            .filter { $0.processIdentifier != getpid() }
        if let running = others.first(where: { $0.bundleURL?.standardizedFileURL.path == installed }) ?? others.first {
            running.activate()
        } else if opening {
            let p = Process()
            p.executableURL = URL(fileURLWithPath: "/usr/bin/open")
            p.arguments = ["-n", installed]
            try? p.run()
            p.waitUntilExit()
        }
        exit(0)
    }
}
