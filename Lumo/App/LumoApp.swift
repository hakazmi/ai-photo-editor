import SwiftData
import SwiftUI

@main
struct LumoApp: App {
    /// The app's one SwiftData container (Creations; on disk, no CloudKit).
    private let container = CreationStore.makeContainer()

    var body: some Scene {
        WindowGroup {
            RootView(container: container)
                .modelContainer(container)
                .preferredColorScheme(.dark)
        }
    }
}
