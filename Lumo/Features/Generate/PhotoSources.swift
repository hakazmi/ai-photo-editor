import PhotosUI
import SwiftUI
import UIKit

/// Front-camera capture (UIImagePickerController). Only shown when a camera is available.
/// `onCapture` gets the photo upright and ≤ `PickedPhotoLoader.maxSide` (downscaled off the main thread), or nil when
/// the camera returned no image (the caller shows "Couldn't load this photo").
struct CameraPicker: UIViewControllerRepresentable {
    let onCapture: @MainActor (UIImage?) -> Void
    @Environment(\.dismiss) private var dismiss

    /// False on the simulator (recent simulators report a camera, but there is no front camera to use).
    static var isAvailable: Bool {
        #if targetEnvironment(simulator)
        false
        #else
        UIImagePickerController.isSourceTypeAvailable(.camera)
        #endif
    }

    func makeUIViewController(context: Context) -> UIImagePickerController {
        let picker = UIImagePickerController()
        picker.sourceType = .camera
        picker.cameraDevice = UIImagePickerController.isCameraDeviceAvailable(.front) ? .front : .rear
        picker.delegate = context.coordinator
        return picker
    }

    func updateUIViewController(_ uiViewController: UIImagePickerController, context: Context) {}

    func makeCoordinator() -> Coordinator { Coordinator(self) }

    final class Coordinator: NSObject, UIImagePickerControllerDelegate, UINavigationControllerDelegate {
        private let parent: CameraPicker

        init(_ parent: CameraPicker) {
            self.parent = parent
        }

        func imagePickerController(_ picker: UIImagePickerController, didFinishPickingMediaWithInfo info: [UIImagePickerController.InfoKey: Any]) {
            let image = info[.originalImage] as? UIImage
            let onCapture = parent.onCapture
            parent.dismiss()
            Task {
                // Upright and ≤ maxSide like picked photos, drawn off the main thread.
                let prepared = await Task.detached(priority: .userInitiated) {
                    image.map { PhotoPreparation.redraw($0, maxSide: PickedPhotoLoader.maxSide) }
                }.value
                onCapture(prepared)
            }
        }

        func imagePickerControllerDidCancel(_ picker: UIImagePickerController) {
            parent.dismiss()
        }
    }
}

enum PickedPhotoLoader {
    /// Long side of a picked / captured photo for AI looks: the upload size, because the worker re-encodes anything
    /// larger down to 2048 px (`backend/src/lumo/images.py` MAX_EDGE). Raise both together.
    static let maxSide: CGFloat = PhotoPreparation.maxUploadSide

    /// Look Detail: an upright ImageIO thumbnail of the imported file (never the full 48 MP image in memory).
    @Sendable static func decodeForUpload(_ url: URL) -> (UIImage, CGSize)? {
        guard let image = PhotoPreparation.loadImage(url: url, maxPixel: maxSide) else { return nil }
        return (image, CGSize(width: image.size.width * image.scale, height: image.size.height * image.scale))
    }

    /// Filters: the original bytes (the editor decodes lazily at the sizes it needs and saves in full quality).
    @Sendable static func decodeForEditor(_ url: URL) -> (FilterPhoto, CGSize)? {
        guard let data = try? Data(contentsOf: url), let photo = FilterPhoto(data: data) else { return nil }
        return (photo, photo.pixelSize)
    }
}
