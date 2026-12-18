import SwiftUI

/// AI actions need the backend. While it can't be reached they show "Can't connect" with Try again (a toast); the
/// free Filters / Adjust editor never asks.
extension BackendSession {
    /// Runs `action` when AI is available. Otherwise tries to connect once (a launch still signing in waits for it),
    /// then runs it, or sets `toast` to "Can't connect · Try again" (which repeats the same check).
    func whenConnected(toast: Binding<ToastMessage?>, _ action: @escaping @MainActor () -> Void) {
        guard !canUseAI else { return action() }
        Task {
            await connect()
            if canUseAI {
                action()
            } else {
                toast.wrappedValue = .cantConnect { [weak self] in self?.whenConnected(toast: toast, action) }
            }
        }
    }
}

extension ToastMessage {
    /// `JobStore.maxWaiting` looks already wait for a free slot: the new one isn't added.
    static let tooManyInProgress = ToastMessage(text: FailureReason.busy.message, systemImage: "hourglass")

    /// The server can't make this look for that gender (its prompt is missing).
    static func genderUnavailable(_ gender: LookGender) -> ToastMessage {
        ToastMessage(text: "This look isn't available for \(gender == .men ? "men" : "women") yet.", systemImage: "person.2.slash")
    }

    /// Our API refused the session even after a refresh; the session is kept.
    static func cantVerify(retry: @escaping () -> Void) -> ToastMessage {
        ToastMessage(text: "Can't verify your account. Try again.", systemImage: "person.crop.circle.badge.exclamationmark",
                     actionTitle: "Try again", action: retry)
    }

    static func cantConnect(retry: @escaping () -> Void) -> ToastMessage {
        ToastMessage(text: "Can't connect", systemImage: "wifi.exclamationmark", actionTitle: "Try again", action: retry)
    }
}
