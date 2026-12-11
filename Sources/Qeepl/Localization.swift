import Foundation

/// The interface is in English only (30.11: a Russian interface turned out
/// to be of no use and went away with its Settings row). Interface texts
/// still go through `L`, plain or as a format with values: `L("%@ is asleep", name)`.
func L(_ english: String) -> String { english }

func L(_ english: String, _ args: CVarArg...) -> String { String(format: english, arguments: args) }

/// The Telegram bot speaks the Mac's own language, as it did before the
/// interface had any: Russian when macOS is in Russian, English otherwise.
/// Its texts are written in both: `B("Кому \(name)?", "To whom \(name)?")`.
enum BotLanguage {
    static var russian: Bool { russianForTesting ?? system }
    /// Tests of the bot's texts pick a language for themselves.
    static var russianForTesting: Bool?
    private static let system: Bool =
        NSClassFromString("XCTestCase") == nil && (Locale.preferredLanguages.first?.lowercased().hasPrefix("ru") ?? false)
}

func B(_ russian: String, _ english: String) -> String { BotLanguage.russian ? russian : english }
