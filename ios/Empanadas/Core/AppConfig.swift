import Foundation

enum AppConfig {
    static let urlScheme = "empanadas-io"

    static var version: String {
        Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? "0.0.0"
    }

    static var build: String {
        Bundle.main.object(forInfoDictionaryKey: "CFBundleVersion") as? String ?? "0"
    }

    static var userAgentSuffix: String {
        "EmpanadasiOS/\(version) native-app"
    }

    /// Matches APP_AUTH_TTL on the site.
    static let browserSignInTTL: TimeInterval = 10 * 60

    static let signInTTL: TimeInterval = 15 * 60
}
