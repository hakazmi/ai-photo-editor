import SwiftUI

/// "Use this photo?": the chosen photo, an on-device face check, and Create.
/// Create prepares the upload (upright, ≤ 2048px, JPEG 0.92, no metadata), starts the job
/// (1 credit) and replaces this screen with Generating.
struct ConfirmPhotoView: View {
    let lookId: String
    let gender: LookGender
    let photo: PickedPhoto

    @Environment(AppRouter.self) private var router
    @Environment(CreditStore.self) private var credits
    @Environment(BackendSession.self) private var backend
    @Environment(AIConsent.self) private var consent
    @Environment(JobStore.self) private var jobs

    @State private var faceCheck: FaceCheckResult = .checking
    @State private var isCreating = false
    @State private var purchaseRoute: PurchaseRoute?
    @State private var toast: ToastMessage?

    private var look: Look? { CatalogStore.shared.look(id: lookId) }

    var body: some View {
        VStack(spacing: 0) {
            HStack {
                GlassIconButton(systemImage: "chevron.left", accessibilityLabel: "Back") { router.pop() }
                Spacer()
                CreditPill(count: credits.balance)
                    .accessibilityIdentifier("confirm.credits")
            }
            .padding(.horizontal, LumoSpacing.cardMargin)
            .padding(.bottom, 10)

            Color.clear
                .overlay {
                    Image(uiImage: photo.image)
                        .resizable()
                        .scaledToFill()
                        .allowsHitTesting(false)   // a tall photo must not cover the top bar (clipping doesn't stop hits)
                }
                .clipShape(RoundedRectangle(cornerRadius: LumoRadius.photo, style: .continuous))
                .contentShape(RoundedRectangle(cornerRadius: LumoRadius.photo, style: .continuous))
                .floatingShadow()
                .padding(.horizontal, LumoSpacing.cardMargin)
                .accessibilityElement()
                .accessibilityLabel("Your photo")
                .accessibilityAddTraits(.isImage)

            VStack(spacing: 14) {
                Text("Use this photo?")
                    .lumoStyle(.title)
                    .foregroundStyle(LumoColor.textPrimary)
                    .accessibilityAddTraits(.isHeader)
                    .accessibilityIdentifier("confirm.title")

                if let warning {
                    FaceWarning(text: warning)
                        .transition(.opacity.combined(with: .scale(scale: 0.97)))
                }

                VStack(spacing: 4) {
                    PrimaryButton(title: createTitle, systemImage: "sparkles") { create() }
                        .disabled(isCreating)
                        .accessibilityIdentifier("confirm.create")
                    TextLinkButton(title: "Choose another") { router.pickAnotherPhoto(for: lookId, gender: gender) }
                }
            }
            .padding(.horizontal, 16)
            .padding(.top, 18)
            .padding(.bottom, 8)
            .animation(.easeInOut(duration: 0.25), value: faceCheck)
        }
        .background(LumoColor.background.ignoresSafeArea())
        .toolbar(.hidden, for: .navigationBar)
        .lumoToast($toast)
        .purchaseFlow($purchaseRoute) { purchased in
            if purchased, credits.canAfford { create() }   // straight on with the same look and photo
        }
        .task(id: photo.id) {
            faceCheck = DebugLaunch.forceNoFace ? .noFace : await FaceCheck.run(on: photo.image)
        }
    }

    private var createTitle: String {
        faceCheck == .noFace ? "Generate anyway · 1 credit" : "Generate · 1 credit"
    }

    private var warning: String? {
        switch faceCheck {
        case .noFace: "We couldn't find a face. Clear, front-facing selfies work best."
        case .multipleFaces: "Works best with one person."
        case .checking, .oneFace, .unknown: nil
        }
    }

    private func create() {
        guard consent.isGiven else { return consent.whenGiven(create) }
        guard backend.canUseAI else { return backend.whenConnected(toast: $toast, create) }
        guard credits.canAfford else { purchaseRoute = credits.gateRoute; return }
        isCreating = true
        let image = photo.image
        Task {
            let prepared = await Task.detached(priority: .userInitiated) { PhotoPreparation.prepare(image) }.value
            defer { isCreating = false }
            guard let prepared else {
                toast = ToastMessage(text: "Couldn't prepare this photo. Try another one.", systemImage: "exclamationmark.triangle")
                return
            }
            do {
                let id = try jobs.start(lookId: lookId, gender: gender, imageData: prepared.data)
                router.replaceTop(with: .job(id))
            } catch GenerationError.queueFull {
                toast = .tooManyInProgress
            } catch {
                purchaseRoute = credits.gateRoute
            }
        }
    }
}

/// Inline glass warning under the photo.
private struct FaceWarning: View {
    let text: String

    var body: some View {
        HStack(alignment: .top, spacing: 10) {
            Image(systemName: "exclamationmark.triangle.fill")
                .font(.system(size: 14, weight: .semibold))
                .foregroundStyle(LumoColor.destructiveText)
            Text(text)
                .lumoStyle(.callout)
                .foregroundStyle(LumoColor.textPrimary)
                .frame(maxWidth: .infinity, alignment: .leading)
                .fixedSize(horizontal: false, vertical: true)
        }
        .padding(.horizontal, 16)
        .padding(.vertical, 12)
        .glassBackground(cornerRadius: LumoRadius.card)
        .accessibilityElement(children: .combine)
        .accessibilityIdentifier("confirm.warning")
    }
}

#if DEBUG
#Preview {
    ConfirmPhotoView(lookId: "night-flash", gender: .women, photo: PickedPhoto(image: PlaceholderArtwork.image(seed: 1, variant: .before)))
        .previewStores()
}
#endif
