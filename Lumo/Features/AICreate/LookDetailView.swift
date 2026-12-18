import PhotosUI
import SwiftUI

/// Look Detail: the look's before/after (hero style, resting on AFTER), its info, and the two ways
/// to pick a photo. Out of credits → the credit gate (paywall or packs), then on to the photo after a purchase.
struct LookDetailView: View {
    let lookId: String
    /// Which sample pair to show (and the gender the job is created for).
    var gender: LookGender = .women

    @Environment(AppRouter.self) private var router
    @Environment(CreditStore.self) private var credits
    @Environment(BackendSession.self) private var backend
    @Environment(AIConsent.self) private var consent

    @State private var pickerItem: PhotosPickerItem?
    @State private var isShowingPicker = false
    @State private var isShowingCamera = false
    @State private var purchaseRoute: PurchaseRoute?
    /// What to continue with after a purchase from the credit gate.
    @State private var afterPurchase: (() -> Void)?
    @State private var isLoadingPhoto = false
    @State private var toast: ToastMessage?

    /// Room needed under the card for the info and the buttons.
    private static let infoHeight: CGFloat = 270

    var body: some View {
        Group {
            if let look = CatalogStore.shared.look(id: lookId) {
                content(look)
            } else {
                PlaceholderScreen(title: "Look not found", step: 3)
            }
        }
        .background(LumoColor.background.ignoresSafeArea())
        .toolbar(.hidden, for: .navigationBar)
        .photosPicker(isPresented: $isShowingPicker, selection: $pickerItem, matching: .images, photoLibrary: .shared())
        .onChange(of: pickerItem) { _, item in
            guard let item else { return }
            pickerItem = nil
            isLoadingPhoto = true
            Task {
                let image = await PickedPhotoLoader.load(item)
                isLoadingPhoto = false
                if let image { openConfirm(with: image) }
            }
        }
        .fullScreenCover(isPresented: $isShowingCamera) {
            CameraPicker { openConfirm(with: $0) }
                .ignoresSafeArea()
        }
        .lumoToast($toast)
        .purchaseFlow($purchaseRoute) { purchased in
            let next = afterPurchase
            afterPurchase = nil
            if purchased, credits.canAfford { next?() }
        }
        .onAppear {
            guard router.pendingPickerLook == lookId else { return }
            router.pendingPickerLook = nil
            choosePhoto()
        }
    }

    private func content(_ look: Look) -> some View {
        GeometryReader { proxy in
            VStack(alignment: .leading, spacing: 0) {
                card(look, height: min(500, max(300, proxy.size.height - Self.infoHeight)))
                    .padding(.horizontal, LumoSpacing.cardMargin)

                info(look)
                    .padding(.horizontal, LumoSpacing.textMargin)
                    .padding(.top, 18)

                Spacer(minLength: 12)

                actions
                    .padding(.horizontal, 16)
                    .padding(.bottom, 8)
            }
        }
    }

    private func card(_ look: Look, height: CGFloat) -> some View {
        let size = CGSize(width: 380, height: height)
        return LookImageReader(look: look, gender: gender, side: .before, size: size) { before in
            LookImageReader(look: look, gender: gender, side: .after, size: size) { after in
                HeroSweep(before: before, after: after, tagInset: 14, tagEdge: .bottom)
                    .accessibilityElement(children: .ignore)
                    .accessibilityLabel("\(look.title(for: gender)) example, before and after")
                    .accessibilityAddTraits(.isImage)
            }
        }
        .frame(height: height)
        .clipShape(RoundedRectangle(cornerRadius: LumoRadius.detail, style: .continuous))
        .overlay(alignment: .topLeading) {
            GlassIconButton(systemImage: "chevron.left", accessibilityLabel: "Back") { router.pop() }
                .padding(12)
        }
        .floatingShadow()
    }

    private func info(_ look: Look) -> some View {
        VStack(alignment: .leading, spacing: 0) {
            HStack(spacing: 8) {
                InfoChip(title: look.type.singularTitle)
                InfoChip(title: "1 credit")
            }
            .accessibilityElement(children: .combine)

            Text(look.title(for: gender))
                .lumoStyle(.display)
                .foregroundStyle(LumoColor.textPrimary)
                .lineLimit(1)
                .minimumScaleFactor(0.7)
                .padding(.top, 14)
                .accessibilityAddTraits(.isHeader)
                .accessibilityIdentifier("lookDetail.title")

            Text(look.categories.joined(separator: " · "))
                .lumoStyle(.bodyLarge)
                .foregroundStyle(LumoColor.textSecondary)
                .padding(.top, 6)

            HStack(spacing: 10) {
                Image(systemName: "person")
                    .font(.system(size: 14, weight: .regular))
                ForEach(Array(["One person", "Face clearly visible", "Good light"].enumerated()), id: \.offset) { index, tip in
                    if index > 0 {
                        Text("·").foregroundStyle(LumoColor.textTertiary)
                    }
                    Text(tip)
                }
            }
            .lumoStyle(.callout)
            .foregroundStyle(LumoColor.textSecondary)
            .lineLimit(1)
            .minimumScaleFactor(0.8)
            .padding(.top, 16)
            .accessibilityElement(children: .ignore)
            .accessibilityLabel("Tips: one person, face clearly visible, good light")
        }
    }

    private var actions: some View {
        HStack(spacing: 12) {
            if CameraPicker.isAvailable {
                GlassIconButton(systemImage: "camera", accessibilityLabel: "Take a selfie", size: LumoMetrics.cameraButton) {
                    takeSelfie()
                }
            }
            PrimaryButton(title: "Choose a photo") {
                choosePhoto()
            }
            .disabled(isLoadingPhoto)
            .accessibilityIdentifier("lookDetail.choosePhoto")
        }
    }

    // MARK: Actions

    /// The server can make this look for the chosen gender (`GET /v1/looks`); Home already hides the others.
    private var genderAvailable: Bool {
        CatalogStore.shared.look(id: lookId)?.isAvailable(for: gender) ?? true
    }

    private func choosePhoto() {
        guard genderAvailable else { toast = .genderUnavailable(gender); return }
        guard consent.isGiven else { return consent.whenGiven(choosePhoto) }   // before any photo is sent
        guard backend.canUseAI else { return backend.whenConnected(toast: $toast, choosePhoto) }
        guard credits.canAfford else { return gate(then: choosePhoto) }
        // DEBUG `-mockPhoto` uses the look's BEFORE sample, or `-photoPath <absolute path>` (any photo file on this Mac).
        if DebugLaunch.mockPhoto, let sample = DebugLaunch.photoPathImage
            ?? PhotoPreparation.sampleImage(lookId: lookId, gender: gender, side: .before) {
            openConfirm(with: sample)
        } else {
            isShowingPicker = true
        }
    }

    private func takeSelfie() {
        guard genderAvailable else { toast = .genderUnavailable(gender); return }
        guard consent.isGiven else { return consent.whenGiven(takeSelfie) }
        guard backend.canUseAI else { return backend.whenConnected(toast: $toast, takeSelfie) }
        guard credits.canAfford else { return gate(then: takeSelfie) }
        isShowingCamera = true
    }

    private func gate(then next: @escaping () -> Void) {
        afterPurchase = next
        purchaseRoute = credits.gateRoute
    }

    private func openConfirm(with image: UIImage) {
        router.push(.confirm(lookId: lookId, gender: gender, photo: PickedPhoto(image: image)))
    }
}

#if DEBUG
#Preview {
    NavigationStack { LookDetailView(lookId: "night-flash") }
        .previewStores()
}
#endif
