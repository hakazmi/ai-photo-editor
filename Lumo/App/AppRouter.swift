import Observation
import SwiftUI
import UIKit

/// A photo the user picked or took, carried to the Confirm Photo screen.
final class PickedPhoto: Hashable, Identifiable {
    let id = UUID()
    /// Upright, downscaled (≤ 2048px) copy.
    let image: UIImage

    init(image: UIImage) {
        self.image = image
    }

    static func == (lhs: PickedPhoto, rhs: PickedPhoto) -> Bool { lhs.id == rhs.id }
    func hash(into hasher: inout Hasher) { hasher.combine(id) }
}

/// Screens pushed on the Home, Filters and Creations stacks. The tab bar hides whenever one is pushed.
enum AppRoute: Hashable {
    /// Look Detail, opened in one gender (the card's; Look Detail can switch it).
    case look(String, gender: LookGender)
    case confirm(lookId: String, gender: LookGender, photo: PickedPhoto)
    /// Generating → Result / Failure for one job (one screen, so the states cross-fade).
    case job(UUID)
    /// The filter editor for a photo (Filters tab, or "Edit with filters" on a result).
    case editor(FilterPhoto)
}

/// Tab selection and navigation paths, shared so flow screens can close, replace themselves
/// or jump back to Home without knowing which stack they're in.
@MainActor
@Observable
final class AppRouter {
    var selection: LumoTab
    var homePath: [AppRoute]
    var creationsPath: [AppRoute] = []
    var filtersPath: [AppRoute] = []
    /// Look Detail opens the photo picker for this look as soon as it appears ("Try another photo").
    var pendingPickerLook: String?

    init(selection: LumoTab = .aiCreate, homePath: [AppRoute] = [], filtersPath: [AppRoute] = []) {
        self.selection = selection
        self.homePath = homePath
        self.filtersPath = filtersPath
    }

    /// The current tab's stack.
    private var currentPath: [AppRoute] {
        get {
            switch selection {
            case .aiCreate: homePath
            case .filters: filtersPath
            case .creations: creationsPath
            }
        }
        set {
            switch selection {
            case .aiCreate: homePath = newValue
            case .filters: filtersPath = newValue
            case .creations: creationsPath = newValue
            }
        }
    }

    /// True when the current tab shows a pushed screen (the tab bar hides).
    var isShowingPushedScreen: Bool { !currentPath.isEmpty }

    /// Pushes onto the current tab's stack.
    func push(_ route: AppRoute) {
        currentPath.append(route)
    }

    /// Pops the top screen of the current stack.
    func pop() {
        currentPath = Array(currentPath.dropLast())
    }

    /// Closes the flow and goes back to the root of the current tab (jobs keep running).
    func closeFlow() {
        currentPath = []
    }

    /// Result's X: back to where the generation started — the look's detail screen when it is in the stack
    /// (Home), otherwise the tab's root (a result opened from Creations). The creation stays in Creations.
    func closeToStart() {
        let path = currentPath
        if let look = path.lastIndex(where: { if case .look = $0 { true } else { false } }) {
            currentPath = Array(path.prefix(through: look))
        } else {
            currentPath = []
        }
    }

    /// Replaces the top screen of the current stack (Confirm → Generating, Result → new job).
    func replaceTop(with route: AppRoute) {
        currentPath = Array(currentPath.dropLast()) + [route]
    }

    /// Back to Home's root ("Try another look", "Back to looks").
    func backToLooks() {
        creationsPath = []
        homePath = []
        selection = .aiCreate
    }

    /// Back to the look's detail screen with the photo picker open ("Try another photo", "Choose another").
    func pickAnotherPhoto(for lookId: String, gender: LookGender) {
        creationsPath = []
        selection = .aiCreate
        homePath = [.look(lookId, gender: gender)]
        pendingPickerLook = lookId
    }
}
