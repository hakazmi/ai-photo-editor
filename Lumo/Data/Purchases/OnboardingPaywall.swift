import Foundation
import Security

/// The paywall opens by itself exactly ONCE: at the end of the first onboarding. The "shown" flag is kept in
/// UserDefaults and in the Keychain (which survives deleting the app), so a reinstall doesn't show it again either.
/// After that the paywall only opens from the credit gate, the Home credit pill or Profile.
enum OnboardingPaywall {
    static let defaultsKey = "paywall.onboardingShown"
    private static let service = "com.syarix.lumo.flags"
    private static let account = "onboardingPaywallShown"

    /// True when the onboarding that just finished should end on the paywall.
    @MainActor
    static func shouldShow(defaults: UserDefaults = .standard) -> Bool {
        #if DEBUG
        // `-resetOnboarding` = a fresh install (both flags gone); `-simulateReinstall` = the app deleted and installed
        // again (UserDefaults gone, Keychain kept).
        if DebugLaunch.flag("resetOnboarding") { reset(defaults: defaults) }
        if DebugLaunch.flag("simulateReinstall") { defaults.removeObject(forKey: defaultsKey) }
        #endif
        if defaults.bool(forKey: defaultsKey) { return false }
        if keychainFlag { defaults.set(true, forKey: defaultsKey); return false }
        return true
    }

    static func markShown(defaults: UserDefaults = .standard) {
        defaults.set(true, forKey: defaultsKey)
        guard !keychainFlag else { return }
        let item: [String: Any] = [kSecClass as String: kSecClassGenericPassword,
                                   kSecAttrService as String: service,
                                   kSecAttrAccount as String: account,
                                   kSecAttrAccessible as String: kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly,
                                   kSecValueData as String: Data([1])]
        SecItemAdd(item as CFDictionary, nil)
    }

    static func reset(defaults: UserDefaults = .standard) {
        defaults.removeObject(forKey: defaultsKey)
        SecItemDelete(query as CFDictionary)
    }

    private static var query: [String: Any] {
        [kSecClass as String: kSecClassGenericPassword, kSecAttrService as String: service,
         kSecAttrAccount as String: account]
    }

    private static var keychainFlag: Bool {
        var q = query
        q[kSecReturnData as String] = false
        q[kSecMatchLimit as String] = kSecMatchLimitOne
        return SecItemCopyMatching(q as CFDictionary, nil) == errSecSuccess
    }
}
