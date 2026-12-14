import UIKit

/// Screens that must confirm before going back (the editor with unsaved edits) switch the edge swipe off here.
@MainActor
enum SwipeBack {
    static var isBlocked = false
}

/// Keeps the edge swipe-back gesture working on pushed screens that hide the navigation bar
/// (Look Detail and the generate flow draw their own glass back/close buttons).
extension UINavigationController: @retroactive UIGestureRecognizerDelegate {
    override open func viewDidLoad() {
        super.viewDidLoad()
        interactivePopGestureRecognizer?.delegate = self
    }

    public func gestureRecognizerShouldBegin(_ gestureRecognizer: UIGestureRecognizer) -> Bool {
        viewControllers.count > 1 && !SwipeBack.isBlocked
    }
}
