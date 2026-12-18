import SwiftUI

/// Generating's last stage: the job is done and the result is being saved to the phone. "Saving your look…" while a
/// download round runs; after a failed round "Couldn't save yet — we'll keep trying" with Try again and a way back to
/// Creations (launch / foreground recovery keeps trying). Result opens once the file is saved and decodes.
struct SavingStage: View {
    let creation: Creation

    @Environment(JobStore.self) private var jobs
    @Environment(AppRouter.self) private var router
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    private var failure: DownloadFailure? {
        jobs.downloading.contains(creation.id) ? nil : jobs.downloadFailures[creation.id]
    }

    var body: some View {
        VStack(spacing: 8) {
            if let failure {
                Text("Couldn't save yet — we'll keep trying")
                    .lumoStyle(.title)
                    .foregroundStyle(LumoColor.textPrimary)
                    .multilineTextAlignment(.center)
                    .accessibilityAddTraits(.isHeader)
                    .accessibilityIdentifier("saving.failedTitle")
                Text(failure.offline ? "You're offline. It saves when you're back online." :
                        "Your look is ready on our side. Try again, or find it in Creations.")
                    .lumoStyle(.callout)
                    .foregroundStyle(LumoColor.textSecondary)
                    .multilineTextAlignment(.center)
                VStack(spacing: 4) {
                    PrimaryButton(title: "Try again", systemImage: "arrow.counterclockwise") { jobs.retryDownload(creation.id) }
                        .accessibilityIdentifier("saving.retry")
                    TextLinkButton(title: "Go to Creations") {
                        router.closeFlow()
                        router.selection = .creations
                    }
                    .accessibilityIdentifier("saving.creations")
                }
                .padding(.top, 18)
            } else {
                Text("Saving your look…")
                    .lumoStyle(.title)
                    .foregroundStyle(LumoColor.textPrimary)
                    .multilineTextAlignment(.center)
                    .accessibilityAddTraits(.isHeader)
                    .accessibilityIdentifier("saving.title")
                Text("Almost there")
                    .lumoStyle(.callout)
                    .foregroundStyle(LumoColor.textSecondary)
                IndeterminateBar(isAnimating: !reduceMotion)
                    .frame(width: 180)
                    .padding(.top, 14)
                    .accessibilityLabel("Saving")
            }
        }
        .task(id: creation.id) {
            // Normally polling already started the round; this covers a reopened screen.
            if jobs.downloadFailures[creation.id] == nil { jobs.ensureDownload(creation.id) }
        }
    }
}
