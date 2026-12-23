import AppKit
import Sparkle

/// Sparkle wiring: hourly background checks, silent download, then a small
/// in-window banner offering "Restart to Update". Dismissing the banner still
/// installs the staged update on the next quit (Sparkle keeps it).
final class UpdateController: NSObject, SPUUpdaterDelegate {
    static let shared = UpdateController()
    private var updater: SPUUpdater?
    private let driver = BannerUpdateDriver()

    /// The keeper preserves running terminals. Only avoid restarting between keystrokes.
    static let typingPause: TimeInterval = 3

    static func typingPauseBlocker(quietFor quiet: TimeInterval) -> String? {
        guard quiet >= typingPause else {
            return "typing continued \(Int(max(0, quiet.isFinite ? quiet : 0))) s ago; waiting for a 3 s pause"
        }
        return nil
    }

    @MainActor
    static func autoInstallBlocker() -> String? {
        if ProcessInfo.processInfo.environment["QEEPL_IGNORE_USER_INPUT"] != nil { return nil }
        let quiet = [CGEventType.keyDown, .keyUp, .flagsChanged].map {
            CGEventSource.secondsSinceLastEventType(.combinedSessionState, eventType: $0)
        }.min() ?? .infinity
        return typingPauseBlocker(quietFor: quiet) ?? busyBlocker(perCore: MacLoad.nowPerCore, cores: MacLoad.coresNow)
    }

    /// A Mac this busy restarts slowly, and its keeper answers late (0.4.503,
    /// 23.12: the Air updated under a booting simulator and lost five agents).
    static func busyBlocker(perCore: Double, cores: Int) -> String? {
        guard perCore > MacLoad.busyAbove else { return nil }
        return "the Mac is busy (load \(Int(perCore * Double(cores))) on \(cores) cores); waiting for it to calm down"
    }

    func start() {
        guard let feed = Bundle.main.object(forInfoDictionaryKey: "SUFeedURL") as? String else {
            Log.info("update", "no SUFeedURL in Info.plist (dev build); Sparkle disabled")
            return
        }
        // A test copy (its own QEEPL_SUPPORT_DIR) never updates: Sparkle put
        // the released Qeepl over it and relaunched it without the variable,
        // and it came up on the real support folder, took the control socket
        // and removed it on quit (29.11: the working Qeepl lost its socket).
        if ProcessInfo.processInfo.environment["QEEPL_SUPPORT_DIR"] != nil {
            Log.info("update", "test copy (QEEPL_SUPPORT_DIR): Sparkle disabled")
            return
        }
        let u = SPUUpdater(hostBundle: .main, applicationBundle: .main,
                           userDriver: driver, delegate: self)
        u.automaticallyChecksForUpdates = true
        // Downloads go through the banner (0.4.164). A silent background
        // download was staged to install on quit with nothing shown, and
        // while it waited Sparkle stopped reading the feed: 24.11 both Macs
        // sat on 0.4.158 with 0.4.159 staged while 0.4.160…0.4.163 came out.
        u.automaticallyDownloadsUpdates = false
        u.updateCheckInterval = 3600
        do {
            try u.start()
            updater = u
            Log.info("update", "sparkle started, feed=\(feed)")
        } catch {
            Log.error("update", "sparkle start failed: \(error.localizedDescription)")
        }
        startFeedWatch()
    }

    // MARK: - The feed, read by Qeepl itself (0.4.164)

    private var feedTimer: Timer?
    static let feedWatchEvery: TimeInterval = 15 * 60

    /// Every 15 minutes the appcast is read directly; a release newer than
    /// this Qeepl and than the one the banner offers wakes a check, whatever
    /// state Sparkle sits in.
    private func startFeedWatch() {
        guard updater != nil, feedTimer == nil else { return }
        let t = Timer(timeInterval: Self.feedWatchEvery, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated { self?.lookAtFeed() }
        }
        t.tolerance = 60
        RunLoop.main.add(t, forMode: .common)
        feedTimer = t
        DispatchQueue.main.asyncAfter(deadline: .now() + 90) { [weak self] in self?.lookAtFeed() }
    }

    private func lookAtFeed() {
        UpdateFeed.latestVersion { [weak self] latest in
            guard let self, let latest,
                  Self.shouldWake(running: AppDelegate.versionString, latest: latest, offered: self.driver.offeredVersion) else { return }
            Log.info("update", "the feed has \(latest), this Mac runs \(AppDelegate.versionString): checking")
            self.checkWhenFree()
        }
    }

    /// A check is due when the feed has a release newer than this Qeepl and
    /// than what the banner offers already.
    nonisolated static func shouldWake(running: String, latest: String, offered: String?) -> Bool {
        guard version(latest, isNewerThan: running) else { return false }
        if let offered, !version(latest, isNewerThan: offered) { return false }
        return true
    }

    /// Menu "Check for Updates…" (0.4.11): the person asked, so a found update
    /// installs and relaunches without the banner, and "up to date" is said
    /// out loud. `qeeplctl update` stays quiet (agents call it while I work).
    func checkFromMenu() {
        driver.installWhenReady = true
        driver.reportResult = true
        if !checkNow() { Toast.shared.show(L("Updates are off in this build"), kind: .info) }
    }

    func installFromAgent() -> Bool { driver.installFromAgent() }

    /// `qeeplctl update` / menu action. Returns false when Sparkle never
    /// started (a bare dev binary without Info.plist keys).
    @discardableResult
    func checkNow() -> Bool {
        guard let u = updater, u.canCheckForUpdates else {
            // A check is already running (the hourly one, a download): the
            // person's request still counts once it lands.
            return updater != nil
        }
        Telemetry.shared.track("update_check", ["manual": true])
        u.checkForUpdates()
        return true
    }

    /// A check as soon as Sparkle is free again (right after a skipped
    /// download its session is still closing). Always a user-initiated check:
    /// the found update downloads and, with `installWhenReady`, installs at
    /// once; a quiet background check left versions waiting (0.4.164).
    func checkWhenFree(attempts: Int = 20) {
        guard let u = updater else { return }
        if u.canCheckForUpdates {
            u.checkForUpdates()
            return
        }
        guard attempts > 0 else { Log.warn("update", "updater stayed busy; the hourly check will find the newest"); return }
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.5) { [weak self] in
            self?.checkWhenFree(attempts: attempts - 1)
        }
    }

    /// Numeric semver comparison ("0.3.15" vs "0.3.9"); used to keep two
    /// linked Macs on the same Qeepl.
    nonisolated static func version(_ a: String, isNewerThan b: String) -> Bool {
        let av = a.split(separator: ".").map { Int($0) ?? 0 }
        let bv = b.split(separator: ".").map { Int($0) ?? 0 }
        for i in 0..<max(av.count, bv.count) {
            let x = i < av.count ? av[i] : 0
            let y = i < bv.count ? bv[i] : 0
            if x != y { return x > y }
        }
        return false
    }
}

/// The newest version in the Sparkle feed, read directly (0.4.146): Sparkle
/// itself resumes an already downloaded update instead of reading the feed.
enum UpdateFeed {
    static func versions(inAppcast xml: String) -> [String] {
        let pattern = "<sparkle:shortVersionString>([^<]+)</sparkle:shortVersionString>"
        guard let re = try? NSRegularExpression(pattern: pattern) else { return [] }
        let ns = xml as NSString
        return re.matches(in: xml, range: NSRange(location: 0, length: ns.length)).map {
            ns.substring(with: $0.range(at: 1)).trimmingCharacters(in: .whitespacesAndNewlines)
        }
    }

    static func newest(_ versions: [String]) -> String? {
        versions.max { UpdateController.version($1, isNewerThan: $0) }
    }

    /// A newer release than the downloaded one, and newer than this app.
    static func shouldReplace(staged: String, latest: String, running: String = AppDelegate.versionString) -> Bool {
        UpdateController.version(latest, isNewerThan: staged) && UpdateController.version(latest, isNewerThan: running)
    }

    @MainActor static func latestVersion(timeout: TimeInterval = 6, _ done: @escaping @MainActor (String?) -> Void) {
        guard let feed = Bundle.main.object(forInfoDictionaryKey: "SUFeedURL") as? String,
              let url = URL(string: feed) else { done(nil); return }
        var request = URLRequest(url: url, cachePolicy: .reloadIgnoringLocalCacheData, timeoutInterval: timeout)
        request.setValue("no-cache", forHTTPHeaderField: "Cache-Control")
        URLSession.shared.dataTask(with: request) { data, _, error in
            let latest = data.flatMap { String(data: $0, encoding: .utf8) }.flatMap { newest(versions(inAppcast: $0)) }
            if let error { Log.warn("update", "feed look failed: \(error.localizedDescription)") }
            DispatchQueue.main.async { MainActor.assumeIsolated { done(latest) } }
        }.resume()
    }
}

