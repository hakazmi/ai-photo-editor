import Foundation
import UIKit

/// App-wide constants (links, retention, support). Legal pages live on the Lumo website (`website/` in this repo).
enum AppConfig {
    static let appName = "lumo"
    /// How long the server keeps a result so it reaches the phone (results/ lifecycle), then deletes it.
    static let resultRetentionDays = 3
    /// Signed-in users' cloud library (cloud fetch, import after sign-in, cloud delete). Off: Creations are local-only
    /// for everyone. The code stays (`JobStore+Cloud.swift`); the backend has the same switch.
    static let cloudLibraryEnabled = false
    /// The Lumo website (Vercel project lumo-site).
    static let websiteURL = URL(string: "https://lumo.syarix.com")!
    /// Privacy Policy (paywall, consent screen, onboarding, Profile → Privacy).
    static let privacyURL = websiteURL.appending(path: "privacy")
    /// Terms of Use (paywall, onboarding, Profile); the page links to Apple's standard EULA.
    static let termsURL = websiteURL.appending(path: "terms")
    /// Help & support page (Profile → Help & support).
    static let supportURL = websiteURL.appending(path: "support")
    static let supportEmail = "syarixapps@gmail.com"
    static let manageSubscriptionsURL = URL(string: "https://apps.apple.com/account/subscriptions")!

    // MARK: Supabase (public values from Info.plist, written by scripts/gen-config.sh; see docs/environments.md)

    /// Debug: SUPABASE_ENV (default staging); Release: prod. Empty without the .env files.
    static let supabaseURL = infoString("SupabaseURL")
    /// The public anon key (safe to ship). Empty without the .env files.
    static let supabaseAnonKey = infoString("SupabaseAnonKey")
    /// The Lumo backend (Function URL of the lumo-<stage> stack). Debug: SUPABASE_ENV; Release: prod.
    static let apiBaseURL = infoString("LumoAPIURL")
    /// RevenueCat public SDK keys (safe to ship). The Test Store key is empty in Release builds.
    static let revenueCatTestStoreKey = infoString("RevenueCatTestStoreKey")
    static let revenueCatAppleKey = infoString("RevenueCatAppleKey")
    /// Simulator Debug builds: the Test Store; device and Release builds: the App Store.
    static var revenueCatKey: (key: String, testStore: Bool) {
        #if DEBUG && targetEnvironment(simulator)
        return (revenueCatTestStoreKey, true)
        #else
        return (revenueCatAppleKey, false)
        #endif
    }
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

    /// mailto: link for Help & support ("Email us"): subject "Lumo support", the app version, device and iOS version
    /// in the body.
    @MainActor
    static var supportMailURL: URL? {
        var components = URLComponents()
        components.scheme = "mailto"
        components.path = supportEmail
        let device = UIDevice.current
        let body = "\n\n—\nLumo \(version(build: true))\n\(deviceModel) · \(device.systemName) \(device.systemVersion)"
        components.queryItems = [URLQueryItem(name: "subject", value: "Lumo support"), URLQueryItem(name: "body", value: body)]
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
