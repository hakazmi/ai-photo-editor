import SwiftUI

/// Generating screen: the user's photo blurred under a lavender scan line, a pulsing glow,
/// an indeterminate iridescent bar and a note that the job keeps running in the background.
/// When the job fails, the progress content is replaced by the failure state: Try again (system), Try another photo
/// (no face / blocked) or Get credits (the server refused for credits: the packs / paywall open by themselves).
struct GeneratingView: View {
    let creation: Creation

    @Environment(AppRouter.self) private var router
    @Environment(JobStore.self) private var jobs
    @Environment(CreditStore.self) private var credits
    @Environment(BackendSession.self) private var backend
    @Environment(AIConsent.self) private var consent
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var before: UIImage?
    @State private var purchaseRoute: PurchaseRoute?
    @State private var toast: ToastMessage?

    static let cardSize = CGSize(width: 280, height: 370)

    var body: some View {
        VStack(spacing: 0) {
            HStack {
                GlassIconButton(systemImage: "xmark", accessibilityLabel: "Close") { router.closeFlow() }
                Spacer()
            }
            .padding(.horizontal, LumoSpacing.cardMargin)

            Spacer(minLength: 12)

            photoCard

            Group {
                if let reason = creation.failure {
                    failure(reason)
                } else if creation.status == .ready {
                    SavingStage(creation: creation)   // done on the server: saving it to the phone
                } else if creation.isWaitingForSlot {
                    WaitingStage(creation: creation)  // all running slots taken: waits here, uncharged
                } else {
                    progress
                }
            }
            .padding(.top, 34)
            .padding(.horizontal, LumoSpacing.textMargin)
            .transition(.opacity)

            Spacer(minLength: 12)

            if creation.failure == nil {
                infoCard
                    .padding(.horizontal, 16)
                    .padding(.bottom, 8)
                    .transition(.opacity)
            }
        }
        .animation(.easeInOut(duration: 0.3), value: creation.failure)
        .task(id: creation.beforePath) {
            before = await jobs.loadImage(creation.beforePath, maxPixel: 1080)
        }
        .task(id: creation.failure) {
            if creation.failure == .noCredits { purchaseRoute = credits.gateRoute }
        }
        .lumoToast($toast)
        .purchaseFlow($purchaseRoute) { purchased in
            if purchased, creation.failure == .noCredits, credits.canAfford { tryAgain() }
        }
    }

    /// A new job with the same look and photo (1 credit).
    private func tryAgain() {
        guard consent.isGiven else { return consent.whenGiven(tryAgain) }
        guard backend.canUseAI else { return backend.whenConnected(toast: $toast, tryAgain) }
        guard credits.canAfford else { purchaseRoute = credits.gateRoute; return }
        do {
            if let id = try jobs.regenerate(creation.id) {
                router.replaceTop(with: .job(id))
            } else {
                purchaseRoute = credits.gateRoute
            }
        } catch GenerationError.queueFull {
            toast = .tooManyInProgress
        } catch {
            purchaseRoute = credits.gateRoute
        }
    }

    // MARK: Photo card

    private var photoCard: some View {
        let isFailed = creation.failure != nil
        return ZStack {
            GlowPulse(isAnimating: !reduceMotion && !isFailed)
                .frame(width: Self.cardSize.width + 20, height: Self.cardSize.height + 20)

            Group {
                if let before {
                    Image(uiImage: before).resizable().scaledToFill()
                        .allowsHitTesting(false)   // a tall photo must not cover the close button
                } else {
                    LumoColor.glassFill
                }
            }
                .frame(width: Self.cardSize.width, height: Self.cardSize.height)
                .blur(radius: 14, opaque: true)
                .overlay(LumoColor.photoDim)
                .overlay {
                    if !reduceMotion && !isFailed { ScanLine() }
                }
                .clipShape(RoundedRectangle(cornerRadius: LumoRadius.hero, style: .continuous))
                .overlay {
                    if let reason = creation.failure { FailureIcon(reason: reason) }
                }
        }
        .accessibilityHidden(true)
    }

    // MARK: Progress

    private var progress: some View {
        VStack(spacing: 8) {
            Text("Creating your \(creation.displayName)")
                .lumoStyle(.title)
                .foregroundStyle(LumoColor.textPrimary)
                .multilineTextAlignment(.center)
                .accessibilityAddTraits(.isHeader)
                .accessibilityIdentifier("generating.title")
            Text(stageLine)
                .lumoStyle(.callout)
                .foregroundStyle(LumoColor.textSecondary)
            IndeterminateBar(isAnimating: !reduceMotion)
                .frame(width: 180)
                .padding(.top, 14)
                .accessibilityLabel("In progress")
        }
    }

    private var stageLine: String {
        switch creation.stage {
        case JobStore.offlineStage: "Waiting for connection…"
        case JobStore.pausedStage: "Can't connect right now. We'll try again when you're back online."
        default: "Usually 10–30 seconds"
        }
    }

    private var infoCard: some View {
        HStack(spacing: 12) {
            Image(systemName: "exclamationmark.circle")
                .font(.system(size: 16, weight: .semibold))
                .foregroundStyle(LumoColor.textSecondary)
            Text("You can leave the app. Your look will be in Creations. Open Lumo within \(AppConfig.retentionText) to get it.")
                .lumoStyle(.callout)
                .foregroundStyle(LumoColor.textSecondary)
                .frame(maxWidth: .infinity, alignment: .leading)
                .fixedSize(horizontal: false, vertical: true)
        }
        .padding(16)
        .glassBackground(cornerRadius: LumoRadius.card)
        .accessibilityElement(children: .combine)
    }

    // MARK: Failure

    private func failure(_ reason: FailureReason) -> some View {
        VStack(spacing: 8) {
            Text(reason.title)
                .lumoStyle(.title)
                .foregroundStyle(LumoColor.textPrimary)
                .multilineTextAlignment(.center)
                .accessibilityAddTraits(.isHeader)
                .accessibilityIdentifier("failure.title")
            Text(reason.message)
                .lumoStyle(.callout)
                .foregroundStyle(LumoColor.textSecondary)
                .multilineTextAlignment(.center)
                .accessibilityIdentifier("failure.message")
            VStack(spacing: 4) {
                switch reason {
                case .system, .busy, .expired:
                    PrimaryButton(title: "Try again", systemImage: "arrow.counterclockwise") { tryAgain() }
                        .accessibilityIdentifier("failure.retry")
                case .noCredits:
                    PrimaryButton(title: "Get credits", systemImage: "sparkles") { purchaseRoute = credits.gateRoute }
                        .accessibilityIdentifier("failure.getCredits")
                case .noFace, .unsafeContent:
                    PrimaryButton(title: "Try another photo", systemImage: "photo.on.rectangle") {
                        router.pickAnotherPhoto(for: creation.lookId, gender: creation.gender)
                    }
                }
                TextLinkButton(title: "Back to looks") { router.backToLooks() }
            }
            .padding(.top, 18)
        }
    }
}

// MARK: - Pieces

/// Soft red-tinted glass circle with an icon for the failure reason.
private struct FailureIcon: View {
    let reason: FailureReason

    var body: some View {
        Image(systemName: symbol)
            .font(.system(size: 26, weight: .semibold))
            .foregroundStyle(LumoColor.destructiveText)
            .frame(width: 76, height: 76)
            .background(Circle().fill(LumoColor.destructiveTint))
            .glassBackground(in: Circle())
    }

    private var symbol: String {
        switch reason {
        case .noFace: "person.crop.circle.badge.questionmark"
        case .unsafeContent: "hand.raised"
        case .system: "exclamationmark.triangle"
        case .noCredits: "sparkles"
        case .busy: "hourglass"
        case .expired: "clock.badge.xmark"
        }
    }
}

/// A bright lavender-to-white band sweeping top → bottom every 2.4s, with a soft lavender trail above it.
private struct ScanLine: View {
    private static let period: TimeInterval = 2.4

    var body: some View {
        TimelineView(.animation) { context in
            GeometryReader { proxy in
                let t = context.date.timeIntervalSinceReferenceDate.truncatingRemainder(dividingBy: Self.period) / Self.period
                let y = proxy.size.height * (t * 1.2 - 0.1)
                VStack(spacing: 0) {
                    LinearGradient(colors: [.clear, LumoColor.scanLavender.opacity(0.45)], startPoint: .top, endPoint: .bottom)
                        .frame(height: 90)
                    LinearGradient(colors: [LumoColor.scanLavender.opacity(0.6), LumoColor.textPrimary],
                                   startPoint: .top, endPoint: .bottom)
                        .frame(height: 8)
                        .shadow(color: LumoColor.scanLavender, radius: 8)
                }
                .offset(y: y - 90)
            }
        }
        .allowsHitTesting(false)
    }
}

/// Blurred lavender glow behind the card; pulses unless Reduce Motion is on (then static).
private struct GlowPulse: View {
    let isAnimating: Bool
    @State private var isExpanded = false

    var body: some View {
        RoundedRectangle(cornerRadius: 60, style: .continuous)
            .fill(LumoColor.scanLavender.opacity(0.5))
            .blur(radius: 44)
            .scaleEffect(isAnimating && isExpanded ? 1.08 : 0.96)
            .opacity(isAnimating ? (isExpanded ? 0.9 : 0.5) : 0.6)
            .onAppear {
                guard isAnimating else { return }
                withAnimation(.easeInOut(duration: 1.6).repeatForever(autoreverses: true)) { isExpanded = true }
            }
    }
}

/// Thin track with an iridescent segment sliding across (static full bar with Reduce Motion).
struct IndeterminateBar: View {
    let isAnimating: Bool

    var body: some View {
        GeometryReader { proxy in
            let width = proxy.size.width
            Capsule()
                .fill(LumoColor.glassFillStrong)
                .overlay(alignment: .leading) {
                    if isAnimating {
                        TimelineView(.animation) { context in
                            let t = context.date.timeIntervalSinceReferenceDate.truncatingRemainder(dividingBy: 1.4) / 1.4
                            Capsule()
                                .fill(LumoColor.iridescent)
                                .frame(width: width * 0.4)
                                .offset(x: (width * 1.4) * t - width * 0.4)
                        }
                    } else {
                        Capsule().fill(LumoColor.iridescent).opacity(0.6)
                    }
                }
                .clipShape(Capsule())
        }
        .frame(height: 3)
    }
}
