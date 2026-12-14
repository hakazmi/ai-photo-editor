import SwiftUI

/// Builds the screen for a pushed `AppRoute` (shared by the Home and Creations stacks).
struct AppDestination: View {
    let route: AppRoute
    /// Gender for Look Detail's sample pair (Home's Women/Men selection).
    let gender: LookGender

    var body: some View {
        switch route {
        case .look(let id):
            LookDetailView(lookId: id, gender: gender)
        case .confirm(let lookId, let gender, let photo):
            ConfirmPhotoView(lookId: lookId, gender: gender, photo: photo)
        case .job(let id):
            JobView(jobId: id)
        case .editor(let photo):
            EditorView(photo: photo)
        }
    }
}
