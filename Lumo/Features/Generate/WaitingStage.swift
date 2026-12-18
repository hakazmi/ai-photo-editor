import SwiftUI

/// Generating's waiting state: every running slot on the server is taken (429 `too_many_active_jobs`), so the look
/// waits on this phone, uncharged, and starts by itself when one finishes (`JobStore+Queue.swift`). Cancel removes it.
struct WaitingStage: View {
    let creation: Creation

    @Environment(JobStore.self) private var jobs
    @Environment(AppRouter.self) private var router

    var body: some View {
        VStack(spacing: 8) {
            Text("Waiting for a free slot")
                .lumoStyle(.title)
                .foregroundStyle(LumoColor.textPrimary)
                .multilineTextAlignment(.center)
                .accessibilityAddTraits(.isHeader)
                .accessibilityIdentifier("waiting.title")
            Text("You have \(JobStore.assumedSlots) looks in progress. This one starts by itself when one finishes. "
                 + "Nothing is charged until then.")
                .lumoStyle(.callout)
                .foregroundStyle(LumoColor.textSecondary)
                .multilineTextAlignment(.center)
                .fixedSize(horizontal: false, vertical: true)
            VStack(spacing: 4) {
                DestructiveButton(title: "Cancel this look", systemImage: "xmark") {
                    jobs.cancelWaiting(creation.id)
                    router.closeFlow()
                }
                .accessibilityIdentifier("waiting.cancel")
                TextLinkButton(title: "Go to Creations") {
                    router.closeFlow()
                    router.selection = .creations
                }
                .accessibilityIdentifier("waiting.creations")
            }
            .padding(.top, 18)
        }
    }
}
