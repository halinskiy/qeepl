import AppKit

/// Requests over the control socket that hand this Mac to someone else (a
/// bot that reads and types into terminals, other Macs that mirror them)
/// wait for the person's yes on screen (26.12, S4): any process of the user
/// could send them. Qeepl's own menus and settings do not come this way.
extension CanvasViewController {
    struct Confirmation: Equatable {
        var title: String
        var text: String
        var button: String
    }

    /// How long a request waits for the click before it is refused.
    static let confirmTimeout: TimeInterval = 60
    /// One question on screen at a time; the next request is refused meanwhile.
    private static var confirming = false

    /// The question a request needs first, or nil: only the commands that
    /// let something in, only when they would (turning things off, a
    /// status, an incomplete request or a Free Mac answer at once).
    static func confirmation(for request: [String: Any], pro: Bool) -> Confirmation? {
        guard pro else { return nil }
        switch request["cmd"] as? String {
        case "remote-allow":
            guard (request["on"] as? Bool) ?? true else { return nil }
            return Confirmation(
                title: L("Let other Macs connect to this one?"),
                text: L("A program on this Mac asked to turn on Remote. Macs on your network can then ask to mirror your terminals and type into them; each new Mac still asks here first."),
                button: L("Turn On"))
        case "remote-connect":
            guard let host = request["host"] as? String, !host.isEmpty else { return nil }
            return Confirmation(
                title: L("Connect to “%@”?", host),
                text: L("A program on this Mac asked to connect this canvas to that Mac: its terminals show up here, and your notes go to it."),
                button: L("Connect"))
        case "telegram-setup":
            guard request["off"] as? Bool != true,
                  let token = request["token"] as? String, !token.isEmpty,
                  let owner = (request["owner"] as? NSNumber)?.stringValue ?? request["owner"] as? String else { return nil }
            return Confirmation(
                title: L("Connect a Telegram bot to Qeepl?"),
                text: L("A program on this Mac asked to set up the bot for Telegram user %@. That account can then read your terminals and answer agents from the phone.", owner),
                button: L("Connect Bot"))
        default:
            return nil
        }
    }

    /// The control socket's entry: answered at once, or after the person
    /// chose on a sheet over the canvas. The sheet does not bring Qeepl to
    /// the front; the request waits up to `confirmTimeout` for the click.
    func handleControl(_ request: [String: Any], reply: @escaping ([String: Any]) -> Void) {
        let cmd = (request["cmd"] as? String) ?? ""
        // Already on: nothing new is let in.
        guard let ask = Self.confirmation(for: request, pro: Licensing.pro),
              !(cmd == "remote-allow" && RemoteBridge.shared.enabled) else { return reply(handleControl(request)) }
        guard !Self.confirming else {
            return reply(["ok": false, "error": "another request waits for a yes on screen; try again after it"])
        }
        guard let window = view.window, window.isVisible, window.attachedSheet == nil else {
            return reply(["ok": false, "error": "\(cmd) needs a yes on screen, and the canvas window can not ask now"])
        }
        Self.confirming = true
        Log.info("ipc", "\(cmd) waits for a yes on screen")
        let alert = NSAlert()
        alert.messageText = ask.title
        alert.informativeText = ask.text
        alert.addButton(withTitle: ask.button)
        alert.addButton(withTitle: L("Cancel"))
        // Return cancels: someone typing in a terminal when the sheet comes
        // up must not say yes with the next Return.
        alert.buttons[0].keyEquivalent = ""
        alert.buttons[1].keyEquivalent = "\r"
        final class Flag { var timedOut = false }
        let flag = Flag()
        alert.beginSheetModal(for: window) { [weak self] response in
            Self.confirming = false
            guard response == .alertFirstButtonReturn, let self else {
                Log.info("ipc", "\(cmd) \(flag.timedOut ? "not confirmed in time" : "declined on screen")")
                return reply(["ok": false, "error": flag.timedOut
                                ? "not confirmed on screen within \(Int(Self.confirmTimeout)) s"
                                : "declined on screen"])
            }
            Log.info("ipc", "\(cmd) confirmed on screen")
            reply(self.handleControl(request))
        }
        DispatchQueue.main.asyncAfter(deadline: .now() + Self.confirmTimeout) { [weak window, weak alert] in
            guard let window, let alert, window.attachedSheet === alert.window else { return }
            flag.timedOut = true
            window.endSheet(alert.window, returnCode: .cancel)
        }
    }
}
