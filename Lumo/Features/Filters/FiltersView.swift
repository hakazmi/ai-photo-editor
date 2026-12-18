import PhotosUI
import SwiftUI

/// Filters tab: pick or take a photo, then edit it on-device in the editor (pushed full screen).
/// `-mockPhoto` makes "Choose a photo" use a SampleLooks BEFORE image instead of the picker.
struct FiltersView: View {
    @Binding var path: [AppRoute]

    @State private var isShowingPicker = false
    @State private var isShowingCamera = false
    @State private var pickerItem: PhotosPickerItem?
    /// Loads the picked photo (progress, Cancel, 60 s timeout; shared with Look Detail).
    @State private var photoImport = PhotoImport()
    @State private var toast: ToastMessage?

    var body: some View {
        NavigationStack(path: $path) {
            content
                .background(LumoColor.background.ignoresSafeArea())
                .toolbar(.hidden, for: .navigationBar)
                .navigationDestination(for: AppRoute.self) { route in
                    AppDestination(route: route)
                }
        }
        .tint(LumoColor.textPrimary)
        // `.compatible`: ProRAW and unusual formats arrive as a JPEG/HEIC rendering, edits applied.
        .photosPicker(isPresented: $isShowingPicker, selection: $pickerItem, matching: .images,
                      preferredItemEncoding: .compatible, photoLibrary: .shared())
        .onChange(of: pickerItem) { _, item in
            guard let item else { return }
            pickerItem = nil
            photoImport.start(item, decode: PickedPhotoLoader.decodeForEditor,
                              onLoaded: { path.append(.editor($0)) },
                              onFailed: { toast = PhotoImport.failedToast })
        }
        .fullScreenCover(isPresented: $isShowingCamera) {
            CameraPicker { image in
                guard let image else { toast = PhotoImport.failedToast; return }
                Task {
                    let photo = await Task.detached(priority: .userInitiated) {
                        image.jpegData(compressionQuality: 0.95).flatMap { FilterPhoto(data: $0) }
                    }.value
                    if let photo { path.append(.editor(photo)) } else { toast = PhotoImport.failedToast }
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
        .onDisappear { photoImport.cancel() }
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
            PrimaryButton(title: "Choose a photo", systemImage: "photo.on.rectangle", isLoading: photoImport.isLoading,
                          loadingTitle: photoImport.loadingTitle) {
                choosePhoto()
            }
            .accessibilityIdentifier("filters.choosePhoto")
            PhotoImportSlowNote(photoImport: photoImport)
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


    /// A SampleLooks BEFORE image (`-look` / `-gender` pick which), for `-mockPhoto` and `-screen editor`.
    static func samplePhoto() -> FilterPhoto? {
        // DEBUG `-photoPath <absolute path>`: any photo file on this Mac (simulator only; nothing is bundled).
        if let path = DebugLaunch.value(for: "photoPath"), !path.isEmpty { return FilterPhoto(url: URL(fileURLWithPath: path)) }
        let gender = DebugLaunch.initialGender.lookGender ?? .women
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
