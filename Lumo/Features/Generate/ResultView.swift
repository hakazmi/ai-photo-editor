import SwiftUI

/// Result: the generated image from the creation's local after.jpg (hold to compare with before.jpg), Save / Share,
/// Regenerate (1 credit) and Try another look. Opening it marks the creation seen (clears its badge).
struct ResultView: View {
    let creation: Creation

    @Environment(AppRouter.self) private var router
    @Environment(CreditStore.self) private var credits
    @Environment(BackendSession.self) private var backend
    @Environment(AIConsent.self) private var consent
    @Environment(JobStore.self) private var jobs
    @Environment(\.openURL) private var openURL

    @State private var result: UIImage?
    @State private var before: UIImage?
    @State private var toast: ToastMessage?
    @State private var isSaving = false
    @State private var savedTrigger = 0
    @State private var purchaseRoute: PurchaseRoute?
    /// "Saved in Lumo. Tap Save…": only on the first Result screen ever (marked shown when it appears).
    @State private var showsSavedHint = !ResultSavedHint.wasShown
    @GestureState private var isComparing = false

    var body: some View {
        VStack(spacing: 0) {
            topBar
                .padding(.horizontal, LumoSpacing.cardMargin)

            imageCard
                .padding(.horizontal, LumoSpacing.cardMargin)
                .padding(.top, 12)

            Spacer(minLength: 0)

            if showsSavedHint, !creation.savedToPhotos {
                ResultSavedHint { withAnimation(.snappy) { showsSavedHint = false } }
                    .padding(.horizontal, 16)
                    .padding(.top, 14)
                    .transition(.opacity)
                    .onAppear { ResultSavedHint.markShown() }
            }

            HStack(spacing: 12) {
                WhiteButton(title: creation.savedToPhotos ? "Saved" : "Save",
                            systemImage: creation.savedToPhotos ? "checkmark" : "arrow.down.to.line") {
                    save()
                }
                .disabled(result == nil || isSaving)
                .accessibilityIdentifier("result.save")
                shareButton
            }
            .padding(.horizontal, 16)
            .padding(.top, 18)

            HStack {
                TextLinkButton(title: "Regenerate · 1 credit", systemImage: "arrow.counterclockwise") { regenerate() }
                Spacer(minLength: 0)
                TextLinkButton(title: "Try another look", accent: true) { router.backToLooks() }
            }
            .padding(.horizontal, 8)
            .padding(.top, 6)
            .padding(.bottom, 4)
        }
        .lumoToast($toast)
        .sensoryFeedback(.success, trigger: savedTrigger)
        .purchaseFlow($purchaseRoute) { purchased in
            if purchased, credits.canAfford { regenerate() }
        }
        .onAppear { jobs.markSeen(creation.id) }
        .task(id: creation.afterPath) {
            result = await jobs.loadImage(creation.afterPath, maxPixel: 2048)
        }
        .task(id: creation.beforePath) {
            before = await jobs.loadImage(creation.beforePath, maxPixel: 2048)
        }
    }

    private var topBar: some View {
        ZStack {
            Text(creation.lookName)
                .lumoStyle(.headline)
                .foregroundStyle(LumoColor.textPrimary)
                .lineLimit(1)
                .padding(.horizontal, 60)
                .accessibilityAddTraits(.isHeader)
                .accessibilityIdentifier("result.title")
            HStack {
                GlassIconButton(systemImage: "xmark", accessibilityLabel: "Close") { router.closeToStart() }
                    .accessibilityIdentifier("result.close")
                Spacer()
                GlassIconButton(systemImage: "slider.horizontal.3", accessibilityLabel: "Edit with filters") {
                    editWithFilters()
                }
                .disabled(afterURL == nil)
                .accessibilityIdentifier("result.editFilters")
            }
        }
    }

    private var imageCard: some View {
        Color.clear
            .frame(maxWidth: .infinity, minHeight: 360, maxHeight: 540)
            .overlay {
                ZStack {
                    if let result {
                        Image(uiImage: result).resizable().scaledToFill()
                    } else {
                        LumoColor.glassFill
                    }
                    if let before {
                        Image(uiImage: before)
                            .resizable()
                            .scaledToFill()
                            .opacity(isComparing ? 1 : 0)
                    }
                }
                .animation(.easeOut(duration: 0.15), value: isComparing)
                // scaledToFill draws past the card; clipping hides it but doesn't stop hits, so a photo taller than
                // the card used to sit invisibly over the top bar and swallow X / Edit. The photo takes no touches.
                .allowsHitTesting(false)
            }
            .clipShape(RoundedRectangle(cornerRadius: LumoRadius.hero, style: .continuous))
            .contentShape(RoundedRectangle(cornerRadius: LumoRadius.hero, style: .continuous))
            .floatingShadow()
            .overlay(alignment: .bottomTrailing) { compareButton.padding(12) }
            .accessibilityElement(children: .contain)
            .accessibilityLabel("\(creation.lookName) result")
    }

    private var compareButton: some View {
        Label(isComparing ? "Before" : "Hold to compare", systemImage: "rectangle.split.2x1")
            .lumoStyle(.caption)
            .foregroundStyle(LumoColor.textPrimary)
            .padding(.horizontal, 14)
            .frame(height: 36)
            .glassBackground(cornerRadius: LumoRadius.pill)
            .contentShape(Capsule())
            .gesture(DragGesture(minimumDistance: 0).updating($isComparing) { _, comparing, _ in comparing = true })
            .sensoryFeedback(.selection, trigger: isComparing)
            .accessibilityLabel("Hold to compare with your photo")
    }

    @ViewBuilder
    private var shareButton: some View {
        if let result {
            let image = Image(uiImage: result)
            ShareLink(item: image, preview: SharePreview(creation.lookName, image: image)) {
                GlassButtonLabel(title: "Share", systemImage: "square.and.arrow.up")
            }
            .buttonStyle(PressableButtonStyle())
        } else {
            GlassButton(title: "Share", systemImage: "square.and.arrow.up") {}
                .disabled(true)
        }
    }

    // MARK: Actions

    /// after.jpg, when it was downloaded.
    private var afterURL: URL? {
        jobs.files.exists(creation.afterPath) ? jobs.files.url(creation.afterPath) : nil
    }

    private func save() {
        guard !isSaving else { return }
        isSaving = true
        Task {
            defer { isSaving = false }
            guard let outcome = await CreationPhotoSave.save(creation, jobs: jobs, openURL: openURL) else { return }
            if outcome.saved { savedTrigger += 1 }
            toast = outcome.toast
        }
    }

    /// Opens after.jpg (decoded lazily) in the filter editor.
    private func editWithFilters() {
        guard let url = afterURL, let photo = FilterPhoto(url: url) else { return }
        router.push(.editor(photo))
    }

    private func regenerate() {
        guard consent.isGiven else { return consent.whenGiven(regenerate) }
        guard backend.canUseAI else { return backend.whenConnected(toast: $toast, regenerate) }
        guard credits.canAfford else { purchaseRoute = credits.gateRoute; return }
        do {
            if let id = try jobs.regenerate(creation.id) {
                router.replaceTop(with: .job(id))
            } else {
                toast = .originalMissing
            }
        } catch {
            purchaseRoute = credits.gateRoute
        }
    }
}

/// One-time hint on the first Result screen: the result is already in Lumo; Save puts it in Photos too.
struct ResultSavedHint: View {
    let onDismiss: () -> Void

    static let shownKey = "result.savedHintShown"
    static var wasShown: Bool { UserDefaults.standard.bool(forKey: shownKey) }
    static func markShown() { UserDefaults.standard.set(true, forKey: shownKey) }

    var body: some View {
        HStack(spacing: 10) {
            Image(systemName: "checkmark.circle.fill")
                .font(.system(size: 15, weight: .semibold))
                .foregroundStyle(LumoColor.success)
            Text("Saved in Lumo. Tap Save to keep it in Photos too.")
                .lumoStyle(.subhead)
                .foregroundStyle(LumoColor.textSecondary)
                .frame(maxWidth: .infinity, alignment: .leading)
                .fixedSize(horizontal: false, vertical: true)
                .accessibilityIdentifier("result.savedHint")
            Button(action: onDismiss) {
                Image(systemName: "xmark")
                    .font(.system(size: 11, weight: .semibold))
                    .foregroundStyle(LumoColor.textSecondary)
                    .frame(width: LumoMetrics.minTapTarget, height: 32)
                    .contentShape(Rectangle())
            }
            .buttonStyle(PressableButtonStyle())
            .accessibilityLabel("Dismiss")
            .accessibilityIdentifier("result.savedHint.dismiss")
        }
        .padding(.leading, 14)
        .padding(.vertical, 6)
        .glassBackground(in: Capsule(style: .continuous))
    }
}
