import SwiftUI

/// Which purchase screen is showing.
enum PurchaseRoute: String, Identifiable {
    /// Full-screen paywall (plans).
    case paywall
    /// The paywall with the Starter pack offer already open (DEBUG `-screen starter`).
    case starter
    /// Credit packs sheet.
    case packs

    var id: String { rawValue }
}

extension CreditStore {
    /// The credit gate: out of credits without a plan → the paywall; with a plan → credit packs.
    var gateRoute: PurchaseRoute { hasPlan ? .packs : .paywall }
}

extension View {
    /// Presents the paywall (full screen) or the credit packs sheet for `route`. `onPurchased` runs after a
    /// successful purchase closed the screen (continue what needed the credits).
    func purchaseFlow(_ route: Binding<PurchaseRoute?>, onClose: @escaping (_ purchased: Bool) -> Void = { _ in }) -> some View {
        modifier(PurchaseFlowModifier(route: route, onClose: onClose))
    }
}

private struct PurchaseFlowModifier: ViewModifier {
    @Binding var route: PurchaseRoute?
    let onClose: (Bool) -> Void
    /// "Or get daily credits with Pro": the paywall opens once the packs sheet is gone.
    @State private var opensPaywallNext = false
    /// "Keep your credits safe" (a guest just bought credits); opens once the purchase screen is gone.
    @State private var showsKeepCredits = false
    @Environment(PurchaseStore.self) private var purchases

    func body(content: Content) -> some View {
        content
            .fullScreenCover(isPresented: binding(for: [.paywall, .starter]), onDismiss: offerSignIn) {
                PaywallView(onClose: { purchased in finish(purchased) }, showsStarterImmediately: route == .starter)
            }
            .sheet(isPresented: binding(for: [.packs]), onDismiss: {
                guard opensPaywallNext else { return offerSignIn() }
                opensPaywallNext = false
                route = .paywall
            }) {
                CreditPacksSheet(onFinish: { purchased in finish(purchased) }, onShowPlans: {
                    opensPaywallNext = true
                    route = nil
                })
            }
            .sheet(isPresented: $showsKeepCredits) {
                KeepCreditsSheet { _ in showsKeepCredits = false }
            }
    }

    private func offerSignIn() {
        guard purchases.signInPromptPending else { return }
        purchases.signInPromptPending = false
        showsKeepCredits = true
    }

    private func finish(_ purchased: Bool) {
        route = nil
        onClose(purchased)
    }

    private func binding(for routes: Set<PurchaseRoute>) -> Binding<Bool> {
        Binding(get: { route.map(routes.contains) ?? false }, set: { if !$0, route.map(routes.contains) == true { route = nil } })
    }
}
