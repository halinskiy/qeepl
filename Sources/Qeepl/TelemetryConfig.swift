import Foundation

/// Where diagnostic telemetry goes and the key that lets it in.
///
/// Neither value lives in source: `build-app.sh` stamps them into the built
/// app's Info.plist from the local secrets file. A checkout without that file
/// still builds and runs; the key comes back nil and the app simply does not
/// report, which is the right behaviour for somebody else's build.
enum TelemetryConfig {
    static var endpoint: String {
        Bundle.main.object(forInfoDictionaryKey: "TelemetryEndpoint") as? String ?? ""
    }

    static var ingestKey: String? {
        let key = Bundle.main.object(forInfoDictionaryKey: "TelemetryKey") as? String ?? ""
        return key.isEmpty ? nil : key
    }

    static var tester: String {
        ProcessInfo.processInfo.environment["TELEMETRY_TESTER"] ?? "kostya"
    }
}
