import Foundation
import os
import RevenueCat
import StoreKit
import UIKit

/// The store behind `RevenueCatPurchases`: RevenueCat in the live app, a mock in the mock world (UI tests, previews,
/// screenshots). Neither grants credits in the live app: credits come from the server only.
@MainActor
protocol StoreClient: AnyObject {
    var isTestStore: Bool { get }
    /// Configures (first call) or switches (`logIn`) to this app user id. False when the store can't run.
    func identify(_ appUserId: String) async -> Bool
    func items() async throws -> [StoreItem]
    /// True when bought, false when the user cancelled. Throws on any other failure.
    func purchase(_ package: StorePackage) async throws -> Bool
    /// True when the account has anything to restore.
    func restore() async throws -> Bool
    func manageSubscriptions() async
}

/// RevenueCat (purchases-ios). Configured once with the lowercased Supabase user id; never its own anonymous id.
@MainActor
final class RevenueCatStoreClient: StoreClient {
    private(set) var isTestStore = false
    private var isConfigured = false
    private var packages: [StorePackage: Package] = [:]
    private let log = Logger(subsystem: "com.syarix.lumo", category: "Purchases")
    static let offeringId = "default"

    func identify(_ appUserId: String) async -> Bool {
        if isConfigured {
            _ = try? await Purchases.shared.logIn(appUserId)
            return true
        }
        let (key, testStore) = AppConfig.revenueCatKey
        guard !key.isEmpty else {
            log.notice("RevenueCat: no SDK key in this build, purchases off")
            return false
        }
        #if DEBUG
        Purchases.logLevel = .debug
        #else
        Purchases.logLevel = .warn
        #endif
        Purchases.configure(with: Configuration.Builder(withAPIKey: key).with(appUserID: appUserId).build())
        isConfigured = true
        isTestStore = testStore
        log.notice("\(testStore ? "RevenueCat: test store" : "RevenueCat: app store", privacy: .public)")
        return true
    }

    func items() async throws -> [StoreItem] {
        guard isConfigured else { return [] }
        let offerings = try await Purchases.shared.offerings()
        guard let offering = offerings.offering(identifier: Self.offeringId) ?? offerings.current else { return [] }
        var found: [StorePackage: Package] = [:]
        for package in offering.availablePackages {
            if let id = StorePackage(rawValue: package.identifier) { found[id] = package }
        }
        packages = found
        let eligibility = await Purchases.shared.checkTrialOrIntroDiscountEligibility(packages: Array(found.values))
        return StorePackage.allCases.compactMap { id in
            guard let package = found[id] else { return nil }
            let product = package.storeProduct
            return StoreItem(package: id, price: product.localizedPriceString,
                             intro: product.introductoryDiscount.map(Self.intro),
                             introEligible: eligibility[package]?.status == .eligible)
        }
    }

    func purchase(_ package: StorePackage) async throws -> Bool {
        guard let rcPackage = packages[package] else { throw StoreError.unavailable }
        do {
            return !(try await Purchases.shared.purchase(package: rcPackage)).userCancelled
        } catch let error as ErrorCode where error == .purchaseCancelledError {
            return false
        }
    }

    func restore() async throws -> Bool {
        let info = try await Purchases.shared.restorePurchases()
        return !info.entitlements.active.isEmpty || !info.nonSubscriptions.isEmpty
    }

    func manageSubscriptions() async {
        if isConfigured {
            try? await Purchases.shared.showManageSubscriptions()
        } else if let scene = UIApplication.shared.connectedScenes.first as? UIWindowScene {
            try? await AppStore.showManageSubscriptions(in: scene)
        }
    }

    private static func intro(_ discount: StoreProductDiscount) -> IntroOffer {
        let unit: PeriodUnit = switch discount.subscriptionPeriod.unit {
        case .day: .day
        case .week: .week
        case .month: .month
        case .year: .year
        @unknown default: .week
        }
        return IntroOffer(price: discount.localizedPriceString, isFree: discount.paymentMode == .freeTrial,
                          periodValue: discount.subscriptionPeriod.value, periodUnit: unit,
                          cycles: discount.paymentMode == .payAsYouGo ? discount.numberOfPeriods : 1)
    }
}

enum StoreError: LocalizedError {
    case unavailable
    var errorDescription: String? { "This item isn't available right now." }
}

/// Mock world only (UI tests, previews, screenshots, `-useMockBackend`): fixed sample prices, and a "server" that
/// is the local ledger (`apply` changes the mock `CreditStore`). Never used with the live backend.
@MainActor
final class MockStoreClient: StoreClient {
    enum Behaviour: Sendable { case succeed, fail, cancel }

    static let sampleItems: [StoreItem] = [
        StoreItem(package: .gold, price: "$11.99",
                  intro: IntroOffer(price: "$7.99", isFree: false, periodValue: 1, periodUnit: .week), introEligible: true),
        StoreItem(package: .plus, price: "$7.99",
                  intro: IntroOffer(price: "$4.99", isFree: false, periodValue: 1, periodUnit: .week), introEligible: true),
        StoreItem(package: .starter, price: "$1.99"),
        StoreItem(package: .pack40, price: "$9.99"),
    ]

    let isTestStore = false
    var behaviour: Behaviour
    var delay: Duration
    var itemsList: [StoreItem]
    /// The mock "server": applies a purchase to the local ledger.
    var apply: (StorePackage) -> Void = { _ in }
    private(set) var bought: [StorePackage] = []

    init(behaviour: Behaviour = .succeed, delay: Duration = .milliseconds(700), items: [StoreItem] = MockStoreClient.sampleItems) {
        self.behaviour = behaviour
        self.delay = delay
        itemsList = items
    }

    func identify(_ appUserId: String) async -> Bool { true }
    func items() async throws -> [StoreItem] { itemsList }

    func purchase(_ package: StorePackage) async throws -> Bool {
        try? await Task.sleep(for: delay)
        switch behaviour {
        case .cancel: return false
        case .fail: throw StoreError.unavailable
        case .succeed:
            bought.append(package)
            apply(package)
            return true
        }
    }

    func restore() async throws -> Bool {
        try? await Task.sleep(for: delay)
        if behaviour == .fail { throw StoreError.unavailable }
        return bought.contains { $0.plan != nil }
    }

    func manageSubscriptions() async {}
}
