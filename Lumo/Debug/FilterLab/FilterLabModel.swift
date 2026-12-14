#if DEBUG
import CoreGraphics
import Foundation
import ImageIO
import Observation
import UIKit

/// State of the DEBUG Filter Lab (`-screen filterLab`). Each filter remembers its last intensity for
/// the current photo (first visit: its default); picking another photo starts fresh.
@MainActor
@Observable
final class FilterLabModel {
    private(set) var photo: FilterPhoto?
    private(set) var photoLabel = "–"
    private(set) var category: String
    private(set) var filterId: String?
    private(set) var preview: CGImage?
    /// Upright original at preview size, cached so "Hold" can show it without rendering.
    private(set) var original: CGImage?
    private(set) var thumbnails: [String: CGImage] = [:]
    private(set) var timings = RenderEngine.Timings()
    private(set) var exportText = "–"
    private(set) var isExporting = false
    private var intensities: [String: Double] = [:]

    let catalog = FilterCatalog.shared
    @ObservationIgnored private let engine = RenderEngine.shared
    @ObservationIgnored private let renderer = PreviewRenderer()

    init() {
        let requested = DebugLaunch.value(for: "filter").flatMap(FilterCatalog.shared.filter(id:))
        let initial = requested ?? FilterCatalog.shared.filters.first
        filterId = initial?.id
        category = initial?.categories.first ?? FilterCatalog.shared.categories.first ?? ""
        renderer.onImage = { [weak self] image, state in
            guard let self, state.filterId == self.filterId else { return }
            self.preview = image
            self.timings = self.engine.lastTimings
        }
    }

    var selectedFilter: FilterDefinition? { filterId.flatMap(catalog.filter(id:)) }

    var filtersInCategory: [FilterDefinition] { catalog.filters(in: category) }

    /// Current filter's intensity (0…1); 0 when no filter is selected.
    var intensity: Double {
        guard let filter = selectedFilter else { return 0 }
        return intensities[filter.id] ?? filter.defaultIntensity
    }

    var state: EditState { EditState(filterId: filterId, intensity: intensity) }

    // MARK: Actions

    func selectCategory(_ name: String) {
        category = name
    }

    func select(_ filter: FilterDefinition?) {
        filterId = filter?.id
        render()
    }

    func setIntensity(_ value: Double) {
        guard let filter = selectedFilter else { return }
        intensities[filter.id] = min(max(value, 0), 1)
        render()
    }

    func resetIntensity() {
        guard let filter = selectedFilter else { return }
        setIntensity(filter.defaultIntensity)
    }

    func loadInitialPhoto() async {
        guard photo == nil else { return }
        let gender = AICreateModel.lookGender(for: DebugLaunch.initialGender)
        guard let look = CatalogStore.shared.look(id: DebugLaunch.lookOrDefault),
              let url = Bundle.main.url(forResource: LookImageLoader.imageName(look, gender, .before), withExtension: "jpg")
        else { return }

        if DebugLaunch.flag("labLarge"), let data = await Task.detached(operation: { Self.upscaledJPEG(url: url) }).value,
           let large = FilterPhoto(data: data) {
            await use(large, label: "\(look.title) BEFORE, upscaled")
        } else if let sample = FilterPhoto(url: url) {
            await use(sample, label: "\(look.title) BEFORE")
        }
        if DebugLaunch.flag("autoExport") { await exportTest() }
    }

    func usePicked(data: Data) async {
        guard let picked = FilterPhoto(data: data) else { return }
        await use(picked, label: "Picked photo")
    }

    func exportTest() async {
        guard let photo, !isExporting else { return }
        isExporting = true
        defer { isExporting = false }
        do {
            let result = try await engine.export(original: photo, state: state)
            let megapixels = result.pixelSize.width * result.pixelSize.height / 1_000_000
            exportText = String(format: "%.0f ms · %d×%d (%.1f MP) · %.1f MB%@", result.milliseconds,
                                Int(result.pixelSize.width), Int(result.pixelSize.height), megapixels,
                                Double(result.bytes) / 1_048_576, result.isDisplayP3 ? " · P3" : "")
            try? FileManager.default.removeItem(at: result.url)
        } catch {
            exportText = "failed: \(error)"
        }
        timings = engine.lastTimings
    }

    // MARK: Work

    private func use(_ newPhoto: FilterPhoto, label: String) async {
        renderer.cancel()
        photo = newPhoto
        photoLabel = "\(label) · \(Int(newPhoto.pixelSize.width))×\(Int(newPhoto.pixelSize.height))"
        intensities = [:]
        thumbnails = [:]
        preview = nil
        original = await Task.detached { newPhoto.image(maxSide: RenderEngine.previewSide) }.value
        render()
        // Current category first, so the visible strip fills in before the rest.
        let ordered = filtersInCategory + catalog.filters.filter { !$0.categories.contains(category) }
        await engine.thumbnails(for: newPhoto, filters: ordered) { id, image in
            Task { @MainActor [weak self] in self?.thumbnails[id] = image }
        }
        timings = engine.lastTimings
    }

    private func render() {
        guard let photo else { return }
        renderer.request(state, photo: photo)
    }

    /// The sample scaled up to 4032×5376 (21.7 MP) as a JPEG, standing in for a camera photo.
    nonisolated private static func upscaledJPEG(url: URL) -> Data? {
        guard let source = CGImageSourceCreateWithURL(url as CFURL, nil),
              let image = CGImageSourceCreateImageAtIndex(source, 0, nil) else { return nil }
        let size = CGSize(width: 4032, height: 5376)
        let format = UIGraphicsImageRendererFormat()
        format.scale = 1
        let upscaled = UIGraphicsImageRenderer(size: size, format: format).image { _ in
            UIImage(cgImage: image).draw(in: CGRect(origin: .zero, size: size))
        }
        return upscaled.jpegData(compressionQuality: 0.9)
    }
}
#endif
