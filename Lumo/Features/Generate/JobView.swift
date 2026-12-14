import SwiftUI

/// One creation's screen: Generating while queued/processing, then Result (cross-fade + slight scale),
/// or the Failure state in place of the progress content.
struct JobView: View {
    let jobId: UUID

    @Environment(JobStore.self) private var jobs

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
        case .ready: .done
        }
    }
}

#if DEBUG
#Preview {
    JobView(jobId: UUID())
        .previewStores()
}
#endif
