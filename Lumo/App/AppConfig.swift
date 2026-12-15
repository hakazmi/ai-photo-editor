import Foundation
import UIKit

/// App-wide constants (links, retention, support). Placeholder URLs until the website exists.
enum AppConfig {
    static let appName = "lumo"
    /// How long results stay online for re-download before the backend deletes them.
    static let resultRetentionDays = 1
    static let privacyURL = URL(string: "https://example.com/privacy")!
    static let termsURL = URL(string: "https://example.com/terms")!
    static let supportEmail = "support@example.com"
    static let manageSubscriptionsURL = URL(string: "https://apps.apple.com/account/subscriptions")!

    // MARK: Supabase (public values from Info.plist, written by scripts/gen-config.sh; see docs/environments.md)

    /// Debug: SUPABASE_ENV (default staging); Release: prod. Empty without the .env files.
    static let supabaseURL = infoString("SupabaseURL")
    /// The public anon key (safe to ship). Empty without the .env files.
    static let supabaseAnonKey = infoString("SupabaseAnonKey")
    /// The Lumo backend (Function URL of the lumo-<stage> stack). Debug: SUPABASE_ENV; Release: prod.
    static let apiBaseURL = infoString("LumoAPIURL")
    /// Both values present. The app keeps its mock services until the Supabase phase (and whenever this is false).
    static var hasSupabaseConfig: Bool { !supabaseURL.isEmpty && !supabaseAnonKey.isEmpty }
    /// Supabase + API URL present: the live backend can be used (otherwise the app runs on its mocks).
    static var hasBackendConfig: Bool { hasSupabaseConfig && URL(string: apiBaseURL)?.scheme == "https" }

    /// An Info.plist string; an unexpanded "$(…)" counts as empty.
    private static func infoString(_ key: String) -> String {
        let value = (Bundle.main.object(forInfoDictionaryKey: key) as? String ?? "")
            .trimmingCharacters(in: .whitespaces)
        return value.hasPrefix("$(") ? "" : value
    }

    /// "1 day", "2 days"; with `qualifier` "1 more day", "2 more days".
    static func days(_ count: Int, qualifier: String? = nil) -> String {
        let number = qualifier.map { "\(count) \($0)" } ?? "\(count)"
        return count == 1 ? "\(number) day" : "\(number) days"
    }

    /// "Results are kept online for 1 day…" with the configured retention.
    static var retentionText: String { days(resultRetentionDays) }

    /// "1.0" (CFBundleShortVersionString), "1.0 (7)" with `build`.
    static func version(build: Bool = false) -> String {
        let info = Bundle.main.infoDictionary
        let short = info?["CFBundleShortVersionString"] as? String ?? "1.0"
        guard build, let number = info?["CFBundleVersion"] as? String else { return short }
        return "\(short) (\(number))"
    }

    /// mailto: link for Help & support, with the app version and device in the body.
    @MainActor
    static var supportMailURL: URL? {
        var components = URLComponents()
        components.scheme = "mailto"
        components.path = supportEmail
        let device = UIDevice.current
        let body = "\n\n—\n\(appName) \(version(build: true))\n\(deviceModel) · \(device.systemName) \(device.systemVersion)"
        components.queryItems = [URLQueryItem(name: "subject", value: "\(appName) support"), URLQueryItem(name: "body", value: body)]
        return components.url
    }

    /// Hardware identifier ("iPhone17,1"; the simulated model on the simulator).
    static var deviceModel: String {
        if let simulated = ProcessInfo.processInfo.environment["SIMULATOR_MODEL_IDENTIFIER"] { return simulated }
        var info = utsname()
        uname(&info)
        return withUnsafeBytes(of: &info.machine) { raw in
            String(decoding: raw.prefix { $0 != 0 }, as: UTF8.self)
        }
    }
}
