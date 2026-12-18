import Foundation
import UIKit

/// DEBUG-only launch arguments for opening a screen or state directly (simulator screenshots).
///
///     xcrun simctl launch booted com.syarix.lumo -screen designSystem -section buttons
///
/// Arguments are `-key value` pairs or bare flags (`-mockPhoto`), read from the process arguments.
/// In Release builds every value is nil and nothing changes.
enum DebugLaunch {
    /// Screens reachable with `-screen <name>`.
    enum Screen: String {
        case aiCreate, home, homeScrolled, homeEnd, effects, lookDetail, filters, creations, profile, designSystem
        case confirmPhoto, generating, result, failure
        /// DEBUG Filter Lab (filter engine test bench).
        case filterLab
        /// Filter editor with a sample photo (`-filter`, `-favourites`, `-search`, `-holdCompare`, `-discardSheet`…).
        case editor
        /// A finished AI result with the editor opened from it ("Edit with filters").
        case resultEditor
        /// Step 8: first-launch onboarding, the paywall, the Starter pack offer (over the paywall), Credit packs.
        case onboarding, paywall, starter, packs
    }

    static var screen: Screen? {
        value(for: "screen").flatMap(Screen.init(rawValue:))
    }

    /// The mock backend (local ledger, mock jobs and purchases): `-useMockBackend`, any `-screen` launch unless
    /// `-liveBackend` is given, and the app hosting unit tests. UI tests and screenshots never reach the server.
    static var usesMockBackend: Bool {
        isHostingTests || flag("useMockBackend") || (screen != nil && !flag("liveBackend"))
    }

    /// `-photoPath <absolute path>` decoded (simulator: a file on this Mac), for `-mockPhoto` in the generate flow.
    static var photoPathImage: UIImage? {
        guard let path = value(for: "photoPath"), !path.isEmpty else { return nil }
        return UIImage(contentsOfFile: path)
    }

    /// The app was launched to host XCTest bundles (the live end-to-end test signs in by itself).
    static var isHostingTests: Bool {
        ProcessInfo.processInfo.environment["XCTestConfigurationFilePath"] != nil
    }

    /// Design System Preview section to scroll to: `-section <id>` (see `DesignSystemPreview.Section`).
    static var section: String? {
        value(for: "section")
    }

    /// `-reduceMotion [YES]`: grid cards behave as with Reduce Motion (static AFTER, long-press = BEFORE).
    static var reduceMotion: Bool { flag("reduceMotion") }

    /// `-mockPhoto [YES]`: "Choose a photo" skips the picker and uses the look's BEFORE sample.
    static var mockPhoto: Bool { flag("mockPhoto") }

    /// `-forceNoFace [YES]`: the face check on Confirm Photo always finds no face.
    static var forceNoFace: Bool { flag("forceNoFace") }

    /// `-mockFail noFace|unsafeContent|system`: every mock job fails with that reason.
    static var mockFail: FailureReason? {
        value(for: "mockFail").flatMap(FailureReason.init(rawValue:))
    }

    /// `-credits daily=3,purchased=4` (or `-credits <n>` = n purchased): the starting ledger.
    static var credits: (daily: Int?, purchased: Int)? {
        guard let raw = value(for: "credits"), !raw.isEmpty else { return nil }
        if let n = Int(raw) { return (nil, max(0, n)) }
        var daily: Int?, purchased = 0
        for pair in raw.split(separator: ",") {
            let parts = pair.split(separator: "=").map { $0.trimmingCharacters(in: .whitespaces) }
            guard parts.count == 2, let n = Int(parts[1]) else { continue }
            if parts[0] == "daily" { daily = max(0, n) } else if parts[0] == "purchased" { purchased = max(0, n) }
        }
        return (daily, purchased)
    }

    /// `-plan none|plus|gold`: the active plan (renews in 6 days).
    static var plan: PlanTier? {
        value(for: "plan").flatMap(PlanTier.init(rawValue:))
    }

    /// DEBUG launches set the ledger (plan, credits, starter, offer) instead of using the stored one: any `-screen`
    /// launch, or `-plan` / `-credits` / `-starterBought` / `-resetOnboarding`. Default: no plan, 12 purchased.
    static var setsLedger: Bool {
        screen != nil || ["plan", "credits", "starterBought", "resetOnboarding"].contains { value(for: $0) != nil }
    }

    /// `-purchaseFails` / `-purchaseCancels`: every mock purchase fails / is cancelled.
    static var purchaseBehaviour: MockPurchaseService.Behaviour {
        if flag("purchaseFails") { return .fail }
        if flag("purchaseCancels") { return .cancel }
        return .succeed
    }

    /// `-peekHold <seconds>`: keep a grid card's BEFORE peek visible this long after release (UI tests).
    static var peekHold: Double? {
        value(for: "peekHold").flatMap(Double.init)
    }

    /// Look id for `-screen lookDetail -look <id>` (default `night-flash`).
    static var look: String? {
        value(for: "look")
    }

    /// Look id for the flow screens (`-look <id>`, default `night-flash`).
    static var lookOrDefault: String { look ?? "night-flash" }

    /// Home navigation path to start with (flow screens that need a job are set up by `DebugSeed`).
    static var initialHomePath: [AppRoute] {
        screen == .lookDetail ? [.look(lookOrDefault, gender: initialGender.lookGender ?? .women)] : []
    }

    /// Home gender filter for `-screen` launches: `-gender all|women|men` (default women; plain launches use the saved
    /// choice instead).
    static var initialGender: GenderOption {
        value(for: "gender").flatMap(GenderOption.init(rawValue:)) ?? .women
    }

    /// Templates / Effects selection to start with.
    static var initialLookType: LookType {
        screen == .effects ? .effect : .template
    }

    /// Tab to start on, derived from `-screen`.
    static var initialTab: LumoTab {
        switch screen {
        case .filters, .editor: .filters
        case .creations: .creations
        default: .aiCreate
        }
    }

    /// Value after `-key`; "" for a bare flag; nil when absent (always nil in Release).
    static func value(for key: String) -> String? {
        #if DEBUG
        let arguments = ProcessInfo.processInfo.arguments
        guard let index = arguments.firstIndex(of: "-\(key)") else { return nil }
        let next = arguments.index(after: index)
        guard next < arguments.endIndex, !arguments[next].hasPrefix("-") || Double(arguments[next]) != nil else { return "" }
        return arguments[next]
        #else
        return nil
        #endif
    }

    /// True for `-key`, `-key YES/true/1`; false when absent or `-key NO`.
    static func flag(_ key: String) -> Bool {
        guard let value = value(for: key) else { return false }
        return value.isEmpty || ["yes", "true", "1"].contains(value.lowercased())
    }
}
