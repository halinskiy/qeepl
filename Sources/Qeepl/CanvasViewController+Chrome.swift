import AppKit

/// View > Show Tools and View > Show Minimap, each on its own:
/// Qeepl is meant to be simple, the tools were added for a "maybe later"
/// that never came, and Edge Glow already points to the windows that wait.
/// Both shown by default for everyone.
enum CanvasChrome {
    static let toolsKey = "canvas.showTools"
    static let minimapKey = "canvas.showMinimap"
    /// 0.4.213 had one switch for both; a "hidden" there carries over to each.
    static let legacyKey = "canvas.showToolsAndMinimap"

    static var showsTools: Bool {
        get { flag(toolsKey) }
        set { UserDefaults.standard.set(newValue, forKey: toolsKey) }
    }
    static var showsMinimap: Bool {
        get { flag(minimapKey) }
        set { UserDefaults.standard.set(newValue, forKey: minimapKey) }
    }

    static let notificationsKey = "canvas.notifications"
    /// The list of agents' notifications in the top left corner. Off unless
    /// turned on in Settings > Canvas (17.12: it opened by itself whenever
    /// the pointer met the corner, and was never used on purpose).
    static var showsNotifications: Bool {
        get { UserDefaults.standard.object(forKey: notificationsKey) as? Bool ?? false }
        set { UserDefaults.standard.set(newValue, forKey: notificationsKey) }
    }

    private static func flag(_ key: String) -> Bool {
        let d = UserDefaults.standard
        return d.object(forKey: key) as? Bool ?? d.object(forKey: legacyKey) as? Bool ?? true
    }
}

extension CanvasViewController {
    @objc func toggleToolsAction(_ sender: Any?) {
        CanvasChrome.showsTools.toggle()
        Log.info("view", "tools \(CanvasChrome.showsTools ? "shown" : "hidden")")
        applyCanvasChrome()
    }

    @objc func toggleMinimapAction(_ sender: Any?) {
        CanvasChrome.showsMinimap.toggle()
        Log.info("view", "minimap \(CanvasChrome.showsMinimap ? "shown" : "hidden")")
        applyCanvasChrome()
    }

    func applyCanvasChrome() {
        toolbar.isHidden = !CanvasChrome.showsTools
        minimap.isHidden = !CanvasChrome.showsMinimap
        if !CanvasChrome.showsNotifications { notificationHistory.hide() }
        notificationHistory.isHidden = !CanvasChrome.showsNotifications
        // With the tools out of sight, another tool must not stay on unseen.
        if !CanvasChrome.showsTools, tool != .cursor { setTool(.cursor) }
    }
}
