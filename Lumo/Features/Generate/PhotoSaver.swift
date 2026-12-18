import ImageIO
import Photos
import SwiftUI
import UniformTypeIdentifiers

/// Saves images to Photos with add-only access (`NSPhotoLibraryAddUsageDescription`).
enum PhotoSaver {
    enum Outcome: Equatable {
        case saved, denied, failed
    }

    static func save(_ image: UIImage) async -> Outcome {
        await perform { PHAssetChangeRequest.creationRequestForAsset(from: image) }
    }

    /// Saves an encoded image file as-is (keeps its JPEG quality, colour profile and stripped metadata).
    static func save(fileURL: URL) async -> Outcome {
        await perform {
            PHAssetCreationRequest.forAsset().addResource(with: .photo, fileURL: fileURL, options: nil)
        }
    }

    /// Formats Photos stores as they are; anything else is converted to HEIC once.
    static let photosTypes: [UTType] = [.jpeg, .png, .heic, .heif]
    static let heicQuality: CGFloat = 0.95

    /// The file Photos should get: the original when its format is one Photos keeps as-is (JPEG, PNG, HEIC), else a
    /// HEIC copy at quality 0.95 in the temporary folder. nil when the file isn't a readable image.
    static func photosFile(for url: URL) -> URL? {
        guard let source = CGImageSourceCreateWithURL(url as CFURL, nil), CGImageSourceGetCount(source) > 0,
              let type = CGImageSourceGetType(source).flatMap({ UTType($0 as String) }) else { return nil }
        if photosTypes.contains(where: { type.conforms(to: $0) }) { return url }
        let out = FileManager.default.temporaryDirectory.appendingPathComponent("lumo-save-\(UUID().uuidString).heic")
        guard let destination = CGImageDestinationCreateWithURL(out as CFURL, UTType.heic.identifier as CFString, 1, nil)
        else { return nil }
        CGImageDestinationAddImageFromSource(destination, source, 0,
                                             [kCGImageDestinationLossyCompressionQuality: heicQuality] as CFDictionary)
        return CGImageDestinationFinalize(destination) ? out : nil
    }

    private static func perform(_ change: @escaping @Sendable () -> Void) async -> Outcome {
        let status = await PHPhotoLibrary.requestAuthorization(for: .addOnly)
        guard status == .authorized || status == .limited else { return .denied }
        do {
            try await PHPhotoLibrary.shared().performChanges(change)
            return .saved
        } catch {
            return .failed
        }
    }
}

/// Saving a creation's local after.jpg to Photos — the same rules on Result and on a Ready card in Creations:
/// on success the creation is marked saved (and seen); the outcome's toast is ready to show.
@MainActor
enum CreationPhotoSave {
    /// nil when the result isn't on this phone (nothing to save). Photos gets the result file's original bytes
    /// (PhotoSaver.photosFile: JPEG/PNG/HEIC as they are; another format → HEIC 0.95).
    static func save(_ creation: Creation, jobs: JobStore, openURL: OpenURLAction) async -> (saved: Bool, toast: ToastMessage)? {
        guard jobs.files.exists(creation.afterPath), let stored = jobs.files.url(creation.afterPath) else { return nil }
        guard let url = PhotoSaver.photosFile(for: stored) else {
            return (false, ToastMessage(text: "Couldn't save. Try again.", systemImage: "exclamationmark.triangle"))
        }
        switch await PhotoSaver.save(fileURL: url) {
        case .saved:
            withAnimation(.easeInOut(duration: 0.3)) { jobs.markSaved(creation.id) }
            return (true, ToastMessage(text: "Saved to Photos", systemImage: "checkmark.circle.fill"))
        case .denied:
            return (false, ToastMessage(text: "Allow Photos access to save", systemImage: "photo.badge.exclamationmark",
                                        actionTitle: "Settings") {
                if let settings = URL(string: UIApplication.openSettingsURLString) { openURL(settings) }
            })
        case .failed:
            return (false, ToastMessage(text: "Couldn't save. Try again.", systemImage: "exclamationmark.triangle"))
        }
    }
}
