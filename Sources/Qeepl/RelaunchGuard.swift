import Foundation

/// Sparkle opens the app again through Launch Services after an install.
/// With another Qeepl running from the same bundle (a test copy with its own
/// QEEPL_SUPPORT_DIR), Launch Services brings that one forward instead of
/// starting a new one, and the Mac is left without its canvas: 03.12 the Air
/// after 0.4.337, while a copy recording the landing ran from /Applications.
/// A small process stays behind the quit: once this Qeepl is gone it waits for
/// a working copy (this executable, no QEEPL_SUPPORT_DIR) and starts one
/// itself if none came. The terminal keeper runs this executable too
/// (`pty-keeper`, 0.4.398) and is not a working copy.
enum RelaunchGuard {
    /// How long Sparkle gets to swap the bundle and open the app.
    static var wait: TimeInterval = 90

    /// $1 the executable, $2 the bundle, $3 this process, $4 seconds,
    /// $5 the command that starts it (`open -n -g`, a stand-in in tests).
    static let script = """
    exe="$1"; app="$2"; parent="$3"; limit="$4"; opener="$5"
    while kill -0 "$parent" 2>/dev/null; do sleep 0.5; done
    end=$(( $(date +%s) + limit ))
    while [ "$(date +%s)" -lt "$end" ]; do
      for pid in $(ps -axww -o pid=,command= | awk -v exe="$exe" '$2 == exe && $3 != "pty-keeper" { print $1 }'); do
        [ "$pid" = "$parent" ] && continue
        ps eww -p "$pid" 2>/dev/null | grep -q "QEEPL_SUPPORT_DIR=" || exit 0
      done
      sleep 2
    done
    eval "$opener"
    """

    /// Started right before the quit for the install; outlives it.
    static func arm(executable: String = Bundle.main.executablePath ?? "",
                    bundle: String = Bundle.main.bundlePath,
                    parent: Int32 = ProcessInfo.processInfo.processIdentifier,
                    opener: String? = nil) -> Process? {
        guard !executable.isEmpty else { return nil }
        let task = Process()
        task.executableURL = URL(fileURLWithPath: "/bin/sh")
        let open = opener ?? "/usr/bin/open -n -g \"$app\""
        task.arguments = ["-c", script, "relaunch-guard", executable, bundle, String(parent), String(Int(wait)), open]
        // Its own world: none of this copy's variables, so a copy it opens is
        // the working one.
        var env = ProcessInfo.processInfo.environment
        for key in env.keys where key.hasPrefix("QEEPL_") || key == "TELEMETRY_TESTER" { env[key] = nil }
        task.environment = env
        task.standardInput = FileHandle.nullDevice
        task.standardOutput = FileHandle.nullDevice
        task.standardError = FileHandle.nullDevice
        do {
            try task.run()
            return task
        } catch {
            Log.error("update", "relaunch guard did not start: \(error)")
            return nil
        }
    }
}
