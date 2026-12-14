import PhotosUI
import SwiftUI

/// Filters tab: pick or take a photo, then edit it on-device in the editor (pushed full screen).
/// `-mockPhoto` makes "Choose a photo" use a SampleLooks BEFORE image instead of the picker.
struct FiltersView: View {
    @Binding var path: [AppRoute]

    @State private var isShowingPicker = false
    @State private var isShowingCamera = false
    @State private var pickerItem: PhotosPickerItem?
    @State private var isLoading = false
    @State private var toast: ToastMessage?

    var body: some View {
        NavigationStack(path: $path) {
            content
                .background(LumoColor.background.ignoresSafeArea())
                .toolbar(.hidden, for: .navigationBar)
                .navigationDestination(for: AppRoute.self) { route in
                    AppDestination(route: route, gender: .women)
                }
        }
        .tint(LumoColor.textPrimary)
        .photosPicker(isPresented: $isShowingPicker, selection: $pickerItem, matching: .images, photoLibrary: .shared())
        .onChange(of: pickerItem) { _, item in
            guard let item else { return }
            pickerItem = nil
            Task { await open(item) }
        }
        .fullScreenCover(isPresented: $isShowingCamera) {
            CameraPicker { image in
                if let data = image.jpegData(compressionQuality: 0.95), let photo = FilterPhoto(data: data) {
                    path.append(.editor(photo))
                }
            }
            .ignoresSafeArea()
        }
        .lumoToast($toast)
    }

    private var content: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text("Filters")
                .lumoStyle(.display)
                .foregroundStyle(LumoColor.textPrimary)
                .accessibilityAddTraits(.isHeader)
            Text("Free. Edits stay on your phone.")
                .lumoStyle(.body)
                .foregroundStyle(LumoColor.textSecondary)
            Spacer(minLength: 24)
            card
            Spacer(minLength: 24)
        }
        .padding(.horizontal, LumoSpacing.textMargin)
        .padding(.top, 12)
        .padding(.bottom, LumoMetrics.tabBarHeight + 40)
    }

    private var card: some View {
        VStack(spacing: 14) {
            Image(systemName: "camera.filters")
                .font(.system(size: 34, weight: .semibold))
                .foregroundStyle(LumoColor.inkOnIridescent)
                .frame(width: 76, height: 76)
                .background(Circle().fill(LumoColor.iridescent))
                .iridescentGlow(0.3, radius: 22, y: 8)
                .padding(.bottom, 4)
                .accessibilityHidden(true)
            Text("\(FilterCatalog.shared.filters.count) film, instant and colour looks")
                .lumoStyle(.headline)
                .foregroundStyle(LumoColor.textPrimary)
                .multilineTextAlignment(.center)
            Text("Adjust the strength, compare with the original, save in full quality.")
                .lumoStyle(.callout)
                .foregroundStyle(LumoColor.textSecondary)
                .multilineTextAlignment(.center)
                .padding(.bottom, 10)
            PrimaryButton(title: isLoading ? "Opening…" : "Choose a photo", systemImage: "photo.on.rectangle") {
                choosePhoto()
            }
            .disabled(isLoading)
            .accessibilityIdentifier("filters.choosePhoto")
            if CameraPicker.isAvailable {
                GlassButton(title: "Take a photo", systemImage: "camera") { isShowingCamera = true }
                    .accessibilityIdentifier("filters.takePhoto")
            }
        }
        .padding(22)
        .padding(.vertical, 10)
        .frame(maxWidth: .infinity)
        .glassBackground(cornerRadius: LumoRadius.hero)
    }

    // MARK: Actions

    private func choosePhoto() {
        if DebugLaunch.mockPhoto, let sample = Self.samplePhoto() {
            path.append(.editor(sample))
        } else {
            isShowingPicker = true
        }
    }

    /// Opens the picked item's original bytes (decoded lazily by the engine, never at full size up front).
    private func open(_ item: PhotosPickerItem) async {
        isLoading = true
        defer { isLoading = false }
        guard let data = try? await item.loadTransferable(type: Data.self), let photo = FilterPhoto(data: data) else {
            toast = ToastMessage(text: "Couldn't open that photo", systemImage: "exclamationmark.triangle")
            return
        }
        path.append(.editor(photo))
    }

    /// A SampleLooks BEFORE image (`-look` / `-gender` pick which), for `-mockPhoto` and `-screen editor`.
    static func samplePhoto() -> FilterPhoto? {
        // DEBUG `-photoPath <absolute path>`: any photo file on this Mac (simulator only; nothing is bundled).
        if let path = DebugLaunch.value(for: "photoPath"), !path.isEmpty { return FilterPhoto(url: URL(fileURLWithPath: path)) }
        let gender = AICreateModel.lookGender(for: DebugLaunch.initialGender)
        guard let look = CatalogStore.shared.look(id: DebugLaunch.look ?? "golden-hour") ?? CatalogStore.shared.looks.first,
              let url = Bundle.main.url(forResource: LookImageLoader.imageName(look, gender, .before), withExtension: "jpg")
        else { return nil }
        return FilterPhoto(url: url)
    }
}

#if DEBUG
#Preview {
    FiltersView(path: .constant([]))
        .previewStores()
}
#endif
