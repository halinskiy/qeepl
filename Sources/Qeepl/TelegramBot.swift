import AppKit

/// The Telegram bot is not part of the published source: this stub keeps
/// the app building without it. `available` is false, so Settings leave the
/// bot out and nothing here ever runs.
@MainActor
final class TelegramBot {
    static let shared = TelegramBot()
    nonisolated static let available = false
    /// Away = an hour without touching either Mac (PersonRelay reads it too).
    static let awayAfter: TimeInterval = 3600
    weak var controller: CanvasViewController?

    enum Settings {
        static var owner: Int64? { nil }
        static var enabled: Bool {
            get { false }
            set {}
        }
    }

    enum Keychain {
        static func get() -> String? { nil }
    }

    static var mayRun: Bool { false }
    private(set) var running = false
    private(set) var pairingCode: String?
    var onPaired: (() -> Void)?

    func start() {}
    func restartingForUpdate() {}
    func statusGone(_ reason: String, wait: Bool = false) {}
    func attention(_ w: CanvasWindowView, state: AgentState, message: String?) {}
    func seen(_ id: String) {}
    static func personAway(now: Date = Date()) -> Bool { false }
    func beginPairing(token: String, username: String) -> URL? { nil }
    func setEnabled(_ on: Bool) {}
    func accessChanged() {}
    func turnOff() {}
    func control(_ request: [String: Any]) -> [String: Any] { ["ok": false, "error": "this build has no Telegram bot"] }
}

struct TelegramAPI {
    let token: String

    enum Failure: LocalizedError {
        case api(String)
        var errorDescription: String? { if case .api(let s) = self { return s }; return nil }
    }

    @discardableResult
    func call(_ method: String, _ params: [String: Any], timeout: TimeInterval = 30) async throws -> Any {
        throw Failure.api("this build has no Telegram bot")
    }
}

extension CanvasWindowView {
    func personSaw() {
        RemoteClient.shared.tellSeen(id)
    }

    func seenOnOtherMac() {
        if needsAttention { needsAttention = false }
    }
}

/// The bot's words other parts of Qeepl read: no prompt comes from a phone here.
enum TelegramText {
    static let phoneRules = ""
    static func isFromPhone(_ prompt: String) -> Bool { false }
}
