import Foundation

/// Which Claude Code runs, from the path of its executable.
public enum ClaudePath {
    /// Claude's own installer put one file per version into `versions`
    /// (`…/claude/versions/2.1.332`). Since 2.1.348 that name is a link into
    /// an app bundle, and the process runs from
    /// `…/claude/versions/bundles/2.1.353@aa46899d581d.84d440c6/claude.app/Contents/MacOS/claude`.
    /// Nil for a Claude installed another way.
    public static func version(_ executable: String) -> [Int]? {
        let parts = executable.split(separator: "/").map(String.init)
        guard let folder = parts.lastIndex(of: "versions") else { return nil }
        for part in parts[(folder + 1)...].prefix(2) {
            let numbers = part.prefix { $0 != "@" }.split(separator: ".", omittingEmptySubsequences: false).map { Int($0) }
            if numbers.count == 3, numbers.allSatisfy({ $0 != nil }) { return numbers.compactMap { $0 } }
        }
        return nil
    }
}
