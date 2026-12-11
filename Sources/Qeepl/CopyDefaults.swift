import Foundation
import ObjectiveC

/// A test copy (`QEEPL_SUPPORT_DIR`) keeps its settings in its own folder,
/// `Defaults.plist` next to its session, and never reads or writes the
/// working Qeepl's: both share one bundle id, and a copy of the landing
/// recording wrote `whatsNew.lastVersion` and `onboarding.pending` into the
/// working settings of the Air (03.12). The standard defaults themselves
/// are swapped, so AppKit's own writes (window frames, panels) stay in the
/// copy too.
enum CopyDefaults {
    static let fileName = "Defaults"

    private(set) static var store: UserDefaults?
    private static var originalStandard: IMP?

    /// The suite of a support folder: an absolute path makes the defaults
    /// system keep it as `<path>.plist` there.
    static func suitePath(forSupportDir dir: String) -> String {
        URL(fileURLWithPath: dir, isDirectory: true).standardizedFileURL
            .appendingPathComponent(fileName).path
    }

    /// First thing at launch, before anything reads a setting.
    static func isolateIfTestCopy(environment: [String: String] = ProcessInfo.processInfo.environment) {
        guard let dir = environment["QEEPL_SUPPORT_DIR"], !dir.isEmpty else { return }
        isolate(supportDir: dir)
    }

    @discardableResult
    static func isolate(supportDir dir: String) -> UserDefaults? {
        try? FileManager.default.createDirectory(atPath: dir, withIntermediateDirectories: true)
        guard let suite = UserDefaults(suiteName: suitePath(forSupportDir: dir)),
              let method = class_getClassMethod(UserDefaults.self, #selector(getter: UserDefaults.standard)) else {
            return nil
        }
        let own: @convention(block) (AnyObject) -> UserDefaults = { _ in suite }
        let previous = method_setImplementation(method, imp_implementationWithBlock(own))
        if originalStandard == nil { originalStandard = previous }
        store = suite
        return suite
    }

    /// The working settings again (tests only).
    static func restore() {
        guard let originalStandard,
              let method = class_getClassMethod(UserDefaults.self, #selector(getter: UserDefaults.standard)) else { return }
        method_setImplementation(method, originalStandard)
        self.originalStandard = nil
        store = nil
    }
}
