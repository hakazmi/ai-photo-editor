import AuthenticationServices
import SwiftUI

/// Apple's own "Sign in with Apple" button (white on our dark UI, capsule, 48pt), wired to `BackendSession`:
/// asks for name + email with a fresh nonce (SHA-256 in the request, raw nonce to Supabase), then links the guest.
/// `-mockAppleSignIn` (DEBUG, UI tests): a tap signs in with a sample Apple account instead of Apple's sheet
/// (which can't be automated); the button looks the same.
struct AppleSignInButton: View {
    /// Accessibility identifier (e.g. `profile.apple`).
    let identifier: String
    /// Runs on the main actor after the attempt (show `.signInFailed` for `.failed`; a cancel shows nothing).
    var onFinish: (Outcome) -> Void = { _ in }

    enum Outcome: Equatable { case signedIn, cancelled, failed }

    @Environment(BackendSession.self) private var session
    @State private var nonce = AppleNonce.make()

    var body: some View {
        SignInWithAppleButton(.signIn) { request in
            nonce = AppleNonce.make()
            request.requestedScopes = [.fullName, .email]
            request.nonce = AppleNonce.sha256(nonce)
        } onCompletion: { result in
            handle(result)
        }
        .signInWithAppleButtonStyle(.white)
        .frame(height: 48)
        .clipShape(Capsule(style: .continuous))
        .opacity(session.isSigningIn ? 0.4 : 1)
        .overlay { if session.isSigningIn { ProgressView().tint(LumoColor.inkOnIridescent) } }
        .disabled(session.isSigningIn)
        .accessibilityHidden(Self.usesMock)   // mock: only the tap area below is exposed (one element per id)
        .accessibilityIdentifier(Self.usesMock ? "" : identifier)
        .overlay { if Self.usesMock { mockTapArea } }
    }

    static var usesMock: Bool { DebugLaunch.flag("mockAppleSignIn") }

    /// Sample credential for the mock world (first sign-in: Apple gives the name and email).
    static func mockCredential(nonce: String = AppleNonce.make()) -> AppleCredential {
        let user = MockIdentity.sampleAppleUser
        return AppleCredential(userId: "mock-apple-id", idToken: "mock-id-token", rawNonce: nonce,
                               authorizationCode: "mock-code", fullName: user.fullName, email: user.email)
    }

    private var mockTapArea: some View {
        Button { signIn(Self.mockCredential()) } label: { Color.clear.contentShape(Capsule()) }
            .accessibilityLabel("Sign in with Apple")
            .accessibilityIdentifier(identifier)
    }

    private func handle(_ result: Result<ASAuthorization, Error>) {
        switch result {
        case .success(let authorization):
            guard let apple = authorization.credential as? ASAuthorizationAppleIDCredential,
                  let credential = apple.appleCredential(rawNonce: nonce) else { return onFinish(.failed) }
            signIn(credential)
        case .failure(let error):
            let cancelled = (error as? ASAuthorizationError)?.code == .canceled
            onFinish(cancelled ? .cancelled : .failed)
        }
    }

    private func signIn(_ credential: AppleCredential) {
        Task {
            do {
                try await session.signInWithApple(credential, askAppleAgain: { try await AppleAuthorizer().request() })
                onFinish(.signedIn)
            } catch {
                onFinish(.failed)
            }
        }
    }
}

extension ToastMessage {
    static let signInFailed = ToastMessage(text: "Couldn't sign in. Try again.", systemImage: "exclamationmark.circle")
    static let signedIn = ToastMessage(text: "Signed in with Apple", systemImage: "checkmark.circle.fill")
    /// Regenerate / Try again on a creation whose original photo isn't on this phone (e.g. recovered after a reinstall).
    static let originalMissing = ToastMessage(text: "The original photo isn't on this phone. Start a new look instead.",
                                              systemImage: "photo")
}

/// Shows Apple's sheet without a button (the "ask Apple again" step of the merge path).
@MainActor
final class AppleAuthorizer: NSObject, ASAuthorizationControllerDelegate, ASAuthorizationControllerPresentationContextProviding {
    private var continuation: CheckedContinuation<AppleCredential, Error>?
    private var nonce = ""
    /// Keeps itself alive until Apple answers.
    private var retainSelf: AppleAuthorizer?

    func request() async throws -> AppleCredential {
        if AppleSignInButton.usesMock { return AppleSignInButton.mockCredential() }
        nonce = AppleNonce.make()
        let request = ASAuthorizationAppleIDProvider().createRequest()
        request.requestedScopes = [.fullName, .email]
        request.nonce = AppleNonce.sha256(nonce)
        let controller = ASAuthorizationController(authorizationRequests: [request])
        controller.delegate = self
        controller.presentationContextProvider = self
        retainSelf = self
        return try await withCheckedThrowingContinuation { continuation in
            self.continuation = continuation
            controller.performRequests()
        }
    }

    nonisolated func authorizationController(controller: ASAuthorizationController,
                                             didCompleteWithAuthorization authorization: ASAuthorization) {
        MainActor.assumeIsolated {
            let credential = (authorization.credential as? ASAuthorizationAppleIDCredential)?.appleCredential(rawNonce: nonce)
            finish(credential.map { .success($0) } ?? .failure(IdentityError.failed))
        }
    }

    nonisolated func authorizationController(controller: ASAuthorizationController, didCompleteWithError error: Error) {
        MainActor.assumeIsolated { finish(.failure(error)) }
    }

    nonisolated func presentationAnchor(for controller: ASAuthorizationController) -> ASPresentationAnchor {
        MainActor.assumeIsolated {
            let scenes = UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }
            return scenes.flatMap(\.windows).first(where: \.isKeyWindow) ?? ASPresentationAnchor()
        }
    }

    private func finish(_ result: Result<AppleCredential, Error>) {
        continuation?.resume(with: result)
        continuation = nil
        retainSelf = nil
    }
}

#if DEBUG
#Preview {
    AppleSignInButton(identifier: "preview.apple")
        .padding()
        .background(LumoColor.background)
        .environment(BackendSession(mockWith: CreditStore(defaults: nil)))
}
#endif
