import AppKit

/// Links clicked in a terminal or in the simple view. Any program can print
/// a link (OSC 8, Markdown), so one that runs code (an app, an installer, a
/// script, any file with the executable bit) is shown in Finder instead of
/// being opened; documents and folders open as before (26.12 review, S7).
enum OpenLink {
    static var openFile: (URL) -> Void = { NSWorkspace.shared.open($0) }
    static var revealFile: (URL) -> Void = { NSWorkspace.shared.activateFileViewerSelecting([$0]) }

    /// What runs, installs or opens something else when opened. One list
    /// for links, note paths and files from the other Mac (`RemoteFiles`, 26.12).
    static let runs: Set<String> = [
        "app", "pkg", "mpkg", "command", "tool", "terminal", "sh", "bash", "zsh", "csh", "tcsh", "ksh", "fish",
        "jar", "jnlp", "prefpane", "saver", "qlgenerator", "plugin", "bundle", "kext", "osax", "xpc", "appex", "service",
        "mobileconfig", "webloc", "inetloc", "fileloc", "url", "afploc", "ftploc", "nfsloc", "vncloc",
        "dmg", "workflow", "wflow", "shortcut", "action", "scpt", "scptd", "applescript", "dylib", "so", "definition",
        "ps1", "bat", "exe",
    ]
    /// Apps that run what they open: a script whose default app is one of
    /// these (a .py with Python Launcher) runs, the same name with an editor
    /// shows.
    static let runners: Set<String> = [
        "com.apple.Terminal", "com.googlecode.iterm2", "org.python.PythonLauncher", "com.apple.installer",
        "com.apple.JarLauncher", "com.apple.systempreferences",
    ]

    /// An app, an installer, a script or an executable file.
    static func runsCode(_ url: URL, opener: (URL) -> String? = defaultOpener) -> Bool {
        let real = url.resolvingSymlinksInPath()
        for u in [url, real] where runs.contains(u.pathExtension.lowercased()) { return true }
        let values = try? real.resourceValues(forKeys: [.isApplicationKey, .isRegularFileKey])
        if values?.isApplication == true { return true }
        // Folders carry the x bit too: only a file's counts.
        guard values?.isRegularFile == true else { return false }
        if FileManager.default.isExecutableFile(atPath: real.path) { return true }
        return opener(real).map(runners.contains) ?? false
    }

    static func defaultOpener(_ url: URL) -> String? {
        NSWorkspace.shared.urlForApplication(toOpen: url).flatMap { Bundle(url: $0)?.bundleIdentifier }
    }

    /// Opens a file link, or shows it in Finder when it runs code.
    static func file(_ url: URL) {
        if runsCode(url) {
            Log.info("terminal", "link to a program shown in Finder, not opened: \(url.lastPathComponent)")
            revealFile(url)
        } else {
            openFile(url)
        }
    }

    /// A link a program printed: web pages open, files go through `file`,
    /// any other scheme is ignored.
    static func printed(_ link: String) {
        guard let url = URL(string: link), let scheme = url.scheme?.lowercased() else { return }
        if scheme == "http" || scheme == "https" { NSWorkspace.shared.open(url) }
        else if scheme == "file" { file(url) }
    }

    /// Markdown links keep only web and mail addresses (an e-mail in the
    /// words is one); any other becomes plain words. So do links found in a
    /// note's words and the cards' Open Link (26.12): a guest's `smb://` or
    /// `vnc://` is words.
    static func markdown(_ link: URL?) -> URL? {
        guard let link, let scheme = link.scheme?.lowercased(), ["http", "https", "mailto"].contains(scheme) else { return nil }
        return link
    }
}
