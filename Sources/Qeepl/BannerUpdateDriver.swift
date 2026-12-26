import AppKit
import Sparkle

/// Custom SPUUserDriver: no Sparkle windows, just the banner. The one
/// hard-won rule (see another app): terminate the host in EXACTLY one place,
/// `showInstallingUpdate`: a second terminate wedges the update forever.
@MainActor
final class BannerUpdateDriver: NSObject, SPUUserDriver {
    private var pendingVersion = ""
    private var expectedBytes: UInt64 = 0
    private var receivedBytes: UInt64 = 0
    private var lastShownPercent = -1
    private var lastBlocker: String?
    /// Set by the menu check: install as soon as it is downloaded.
    var installWhenReady = false
    /// Set by the menu check: say "up to date" or the error in a toast.
    var reportResult = false

    func show(_ request: SPUUpdatePermissionRequest,
              reply: @escaping (SUUpdatePermissionResponse) -> Void) {
        reply(.init(automaticUpdateChecks: true, sendSystemProfile: false))
    }

    func showUserInitiatedUpdateCheck(cancellation: @escaping () -> Void) {
        Log.info("update", "check started")
    }

    func showUpdateFound(with appcastItem: SUAppcastItem, state: SPUUserUpdateState,
                         reply: @escaping (SPUUserUpdateChoice) -> Void) {
        pendingVersion = appcastItem.displayVersionString
        Log.info("update", "found \(pendingVersion) (build \(appcastItem.versionString)), stage \(state.stage.rawValue)")
        Telemetry.shared.track("update_found",
                               ["version": pendingVersion, "stage": state.stage.rawValue])
        switch state.stage {
        case .downloaded:
            // Resumed from an earlier download. A newer release may be out
            // since: then that one is fetched, not this one installed and the
            // newest left for one more restart (0.4.164).
            let staged = pendingVersion
            UpdateFeed.latestVersion { [weak self] latest in
                guard let self else { reply(.dismiss); return }
                if let latest, UpdateFeed.shouldReplace(staged: staged, latest: latest) {
                    Log.info("update", "\(staged) was downloaded earlier, \(latest) is out: fetching \(latest)")
                    Telemetry.shared.track("update_newer_instead", ["staged": staged, "latest": latest, "resumed": true])
                    reply(.skip)
                    UpdateController.shared.checkWhenFree()
                    return
                }
                self.offerRestart(reply: reply)
            }
        case .installing:
            offerRestart(reply: reply)
        default:
            // Download silently; the banner shows progress without buttons.
            UpdateBanner.shared.show(text: "Updating…", buttonTitle: nil, progress: 0, onButton: nil)
            reply(.install)
        }
    }

    func showUpdateReleaseNotes(with downloadData: SPUDownloadData) {}
    func showUpdateReleaseNotesFailedToDownloadWithError(_ error: Error) {}

    func showUpdateNotFoundWithError(_ error: Error, acknowledgement: @escaping () -> Void) {
        Log.info("update", "up to date")
        UpdateBanner.shared.hide()
        if reportResult { Toast.shared.show(L("Qeepl %@ is up to date", "\(AppDelegate.versionString)"), kind: .success) }
        reportResult = false
        installWhenReady = false
        acknowledgement()
    }

    func showUpdaterError(_ error: Error, acknowledgement: @escaping () -> Void) {
        Log.error("update", "updater error: \(error.localizedDescription)")
        UpdateBanner.shared.hide()
        if reportResult { Toast.shared.show(L("Update check failed: %@", "\(error.localizedDescription)"), kind: .error) }
        reportResult = false
        installWhenReady = false
        acknowledgement()
    }

    func showDownloadInitiated(cancellation: @escaping () -> Void) {
        expectedBytes = 0
        receivedBytes = 0
        lastShownPercent = -1
        Log.info("update", "download started")
    }

    func showDownloadDidReceiveExpectedContentLength(_ expectedContentLength: UInt64) {
        expectedBytes = expectedContentLength
    }

    func showDownloadDidReceiveData(ofLength length: UInt64) {
        receivedBytes += length
        guard expectedBytes > 0 else { return }
        let percent = min(Int(Double(receivedBytes) / Double(expectedBytes) * 100), 100)
        // Re-rendering the banner on every URLSession chunk re-laid it out
        // hundreds of times per download; only whole-percent steps matter.
        guard percent != lastShownPercent else { return }
        lastShownPercent = percent
        UpdateBanner.shared.show(text: "Updating \(percent)%", buttonTitle: nil,
                                 progress: Double(percent) / 100, onButton: nil)
    }

    func showDownloadDidStartExtractingUpdate() {
        Log.info("update", "extracting")
        UpdateBanner.shared.show(text: "Preparing…", buttonTitle: nil, progress: 1, onButton: nil)
    }

    func showExtractionReceivedProgress(_ progress: Double) {}

    func showReady(toInstallAndRelaunch reply: @escaping (SPUUserUpdateChoice) -> Void) {
        Log.info("update", "ready to install \(pendingVersion)")
        Telemetry.shared.track("update_ready", ["version": pendingVersion])
        offerRestart(reply: reply)
    }

    private var autoInstallTimer: Timer?
    private var pendingInstall: (() -> Void)?
    /// The version offered for a restart right now, if any.
    var offeredVersion: String? { pendingInstall == nil ? nil : pendingVersion }

    /// Explicit IPC/MCP install: equivalent to the banner button, without
    /// taking the mouse or activating Qeepl over the user's current app.
    func installFromAgent() -> Bool {
        guard let pendingInstall else { return false }
        UserDefaults.standard.set(!NSApp.isActive, forKey: "update.relaunchInBackground")
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.2) { pendingInstall() }
        return true
    }

    /// The "обновитесь" banner. Restart installs now; closing the banner
    /// defers the install to the next quit (reply .dismiss keeps the update).
    /// When nothing is at stake (all terminals idle, nobody at the keyboard)
    /// the update installs itself instead of waiting for a click: a host Mac
    /// nobody looks at was stuck on a crashy version for half a day once.
    private func offerRestart(reply: @escaping (SPUUserUpdateChoice) -> Void) {
        var replied = false
        let once: (SPUUserUpdateChoice) -> Void = { [weak self] choice in
            guard !replied else { return }
            replied = true
            self?.autoInstallTimer?.invalidate()
            self?.autoInstallTimer = nil
            self?.pendingInstall = nil
            reply(choice)
        }
        // Every install goes to the newest version: a version
        // downloaded earlier is what Sparkle resumes on every later check, so
        // a release that came out meanwhile needed a second restart.
        // The feed look before an install takes up to 6 s: the poll stops at
        // once, and a second click meanwhile does not start another (26.12:
        // the timer went on asking the feed and logging an install a second).
        var installing = false
        let install = { [weak self] in
            guard !installing else { return }
            installing = true
            self?.autoInstallTimer?.invalidate()
            self?.autoInstallTimer = nil
            guard let self else { once(.install); return }
            self.installNewest(once)
        }
        pendingInstall = install
        if installWhenReady {
            installWhenReady = false
            reportResult = false
            Log.info("update", "installing \(pendingVersion): asked from the menu")
            Telemetry.shared.track("update_install_clicked", ["version": pendingVersion, "menu": true])
            install()
            return
        }
        if UpdateController.autoInstallBlocker() == nil {
            Log.info("update", "auto-installing \(pendingVersion): typing paused")
            Telemetry.shared.track("update_auto_install", ["version": pendingVersion])
            install()
            return
        }
        // A version that waits for the click may be passed by a newer one:
        // the banner then fetches and offers that instead.
        replaceIfNewerOut(once)
        // The menu bar item shows the update too (and installs it from there).
        ActivityCenter.shared.setUpdate(version: pendingVersion, install: install)
        UpdateBanner.shared.show(
            text: "Qeepl \(pendingVersion) is ready",
            buttonTitle: "Restart & Update",
            onButton: {
                Log.info("update", "user chose restart")
                Telemetry.shared.track("update_install_clicked", ["version": self.pendingVersion])
                install()
            },
            onClose: {
                Log.info("update", "banner dismissed; installs on next quit")
                once(.dismiss)
                ActivityCenter.shared.setUpdate(version: self.pendingVersion, install: nil)
            })
        // Keep the staged update ready; install after a short pause in typing.
        autoInstallTimer?.invalidate()
        autoInstallTimer = Timer(timeInterval: 1, repeats: true) { [weak self] _ in
            guard let self else { return }
            MainActor.assumeIsolated {
                self.replaceIfNewerOut(once)
                if let blocker = UpdateController.autoInstallBlocker() {
                    // Once per reason, rather than on every poll.
                    if blocker != self.lastBlocker {
                        Log.info("update", "auto-install waiting: \(blocker)")
                        self.lastBlocker = blocker
                    }
                    return
                }
                Log.info("update", "auto-installing \(self.pendingVersion): typing paused")
                Telemetry.shared.track("update_auto_install",
                                       ["version": self.pendingVersion, "deferred": true])
                UpdateBanner.shared.hide()
                install()
            }
        }
        if let timer = autoInstallTimer { RunLoop.main.add(timer, forMode: .common) }
    }

    private var lastFeedLook = Date.distantPast

    /// The downloaded version is installed only when the feed has nothing
    /// newer; otherwise it is skipped and the newest is fetched and installed
    /// right away (`installWhenReady`). No answer from the feed in 6 s: the
    /// downloaded one installs, as before.
    private func installNewest(_ once: @escaping (SPUUserUpdateChoice) -> Void) {
        let staged = pendingVersion
        UpdateFeed.latestVersion { [weak self] latest in
            guard let self else { once(.install); return }
            guard let latest, UpdateFeed.shouldReplace(staged: staged, latest: latest) else { once(.install); return }
            Log.info("update", "\(staged) was downloaded, \(latest) is out: installing \(latest) instead")
            Telemetry.shared.track("update_newer_instead", ["staged": staged, "latest": latest])
            UpdateBanner.shared.show(text: "Updating to \(latest)…", buttonTitle: nil, progress: 0, onButton: nil)
            self.installWhenReady = true
            once(.skip)
            UpdateController.shared.checkWhenFree()
        }
    }

    /// While the banner waits: a newer release replaces the downloaded one
    /// in the banner (looked up at most every 5 min; 30 before 0.4.166, the
    /// banner showed an old number for half an hour).
    private func replaceIfNewerOut(_ once: @escaping (SPUUserUpdateChoice) -> Void) {
        guard Date().timeIntervalSince(lastFeedLook) > 300 else { return }
        lastFeedLook = Date()
        let staged = pendingVersion
        UpdateFeed.latestVersion { latest in
            guard let latest, UpdateFeed.shouldReplace(staged: staged, latest: latest) else { return }
            Log.info("update", "\(staged) waits for a restart, \(latest) is out: downloading \(latest)")
            ActivityCenter.shared.setUpdate(version: staged, install: nil)
            UpdateBanner.shared.hide()
            once(.skip)
            // Through the driver (0.4.164): a background check downloaded it
            // silently and staged it again with nothing shown.
            UpdateController.shared.checkWhenFree()
        }
    }

    func showInstallingUpdate(withApplicationTerminated applicationTerminated: Bool,
                              retryTerminatingApplication: @escaping () -> Void) {
        Log.info("update", "installing; applicationTerminated=\(applicationTerminated)")
        Telemetry.shared.track("update_installing", ["version": pendingVersion])
        // THE single terminate point. Sparkle swaps the bundle and relaunches.
        if !applicationTerminated {
            DispatchQueue.main.async {
                _ = RelaunchGuard.arm()
                AppDelegate.quitConfirmed = true
                AppDelegate.quittingForUpdate = true
                Lifecycle.quitReason = "installing update \(self.pendingVersion)"
                NSApplication.shared.terminate(nil)
            }
        }
    }

    func showUpdateInstalledAndRelaunched(_ relaunched: Bool, acknowledgement: @escaping () -> Void) {
        Telemetry.shared.track("update_installed", ["relaunched": relaunched])
        UpdateBanner.shared.hide()
        acknowledgement()
    }

    func showUpdateInFocus() {}

    func dismissUpdateInstallation() {
        UpdateBanner.shared.hide()
    }
}
