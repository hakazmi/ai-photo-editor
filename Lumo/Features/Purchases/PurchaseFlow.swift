import SwiftUI

/// Which purchase screen is showing (one paywall for everyone: it shows plans, an upgrade or packs by account).
enum PurchaseRoute: String, Identifiable {
    case paywall

    var id: String { rawValue }
}

extension CreditStore {
    /// The credit gate: not enough credits → the paywall (plans for no plan, Gold for Plus, packs for Gold).
    var gateRoute: PurchaseRoute { .paywall }
}

extension View {
    /// Presents the paywall for `route`. `onClose(purchased)` runs once it closed; `purchased` = the account shows the
    /// purchase (continue what needed the credits). After a guest's first purchase, "Protect your credits" shows once.
    func purchaseFlow(_ route: Binding<PurchaseRoute?>, onClose: @escaping (_ purchased: Bool) -> Void = { _ in }) -> some View {
        modifier(PurchaseFlowModifier(route: route, onClose: onClose))
    }
}

private struct PurchaseFlowModifier: ViewModifier {
    @Binding var route: PurchaseRoute?
    let onClose: (Bool) -> Void
    @State private var purchased = false
    @State private var showsSignInPrompt = false
    @Environment(RevenueCatPurchases.self) private var store

    func body(content: Content) -> some View {
        content
            .fullScreenCover(item: $route, onDismiss: dismissed) { _ in
                PaywallView { didPurchase in
                    purchased = didPurchase
                    route = nil
                }
            }
            .sheet(isPresented: $showsSignInPrompt, onDismiss: finish) {
                KeepCreditsSheet { _ in showsSignInPrompt = false }
            }
    }

    private func dismissed() {
        if store.signInPromptPending {
            store.markSignInPromptShown()
            showsSignInPrompt = true   // onClose runs when the prompt closes
        } else {
            finish()
        }
    }

    private func finish() {
        let didPurchase = purchased
        purchased = false
        onClose(didPurchase)
    }
}
