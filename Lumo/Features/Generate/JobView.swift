import SwiftUI

/// One creation's screen: Generating while queued/processing, then (when this screen watched the generation) its
/// saving stage until the result file is on the phone, then Result (cross-fade + slight scale); or the Failure state
/// in place of the progress content. Opened later on a finished creation, it goes straight to Result (which shows
/// its own "Saving your look…" fallback while the file is missing).
struct JobView: View {
    let jobId: UUID

    @Environment(JobStore.self) private var jobs
    /// This screen showed the generation (so it also shows the saving stage).
    @State private var watchedGeneration: Bool?

    private enum Phase: Equatable {
        case generating, failed, done
    }

    var body: some View {
        Group {
            if let creation = jobs.creation(jobId) {
                ZStack {
                    switch phase(of: creation) {
                    case .generating, .failed:
                        GeneratingView(creation: creation)
                            .transition(.opacity)
                    case .done:
                        ResultView(creation: creation)
                            .transition(.opacity.combined(with: .scale(scale: 0.96)))
                    }
                }
                .animation(.easeInOut(duration: 0.45), value: phase(of: creation))
                .onAppear { if watchedGeneration == nil { watchedGeneration = creation.isInProgress } }
            } else {
                PlaceholderScreen(title: "Creation not found", step: 3)
            }
        }
        .background(LumoColor.background.ignoresSafeArea())
        .toolbar(.hidden, for: .navigationBar)
    }

    private func phase(of creation: Creation) -> Phase {
        switch creation.status {
        case .queued, .processing: .generating
        case .failed: .failed
        case .ready: creation.afterPath == nil && (watchedGeneration ?? creation.isInProgress) ? .generating : .done
        }
    }
}

#if DEBUG
#Preview {
    JobView(jobId: UUID())
        .previewStores()
}
#endif
