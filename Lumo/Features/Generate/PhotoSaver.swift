import Photos
import SwiftUI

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
    /// nil when after.jpg isn't on this phone (nothing to save).
    static func save(_ creation: Creation, jobs: JobStore, openURL: OpenURLAction) async -> (saved: Bool, toast: ToastMessage)? {
        guard jobs.files.exists(creation.afterPath), let url = jobs.files.url(creation.afterPath) else { return nil }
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
