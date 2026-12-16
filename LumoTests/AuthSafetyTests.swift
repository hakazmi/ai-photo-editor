import Auth
import XCTest
@testable import Lumo

/// Guest credit safety: a 401/403 from our API, a network error, a timeout or a 5xx never replaces the session. Only
/// Supabase's "refresh token permanently invalid" does, silently only for a guest with no purchased credits; a guest
/// with credits (or an Apple account) is asked first. Every replacement is reported to the backend.
@MainActor
final class AuthSafetyTests: XCTestCase {
    private let base = URL(string: "https://api.example")!
    private var defaults: UserDefaults!

    override func setUp() {
        super.setUp()
        defaults = UserDefaults(suiteName: "AuthSafety-\(UUID())")
        StubURLProtocol.requests = []
        StubURLProtocol.queue = []
        StubURLProtocol.reply = .init()
    }

    private func guest() -> IdentityUser { IdentityUser(id: "guest-1", isAnonymous: true) }

    /// A live-like session: the real `APIClient` (stubbed HTTP) wired to the session like `BackendSession.live`.
    private func makeSession(identity: MockIdentity, purchased: Int, fake: FakeBackend? = nil) -> (BackendSession, BackendService) {
        let credits = CreditStore(defaults: nil, purchased: purchased)
        let hook = AuthRecoveryHook()
        let client = APIClient(baseURL: base, session: StubURLProtocol.session,
                               onUnauthorized: { await hook.unauthorized() },
                               onSessionInvalid: { await hook.sessionInvalid() }) { force in
            force ? try await identity.refreshedAccessToken() : try await identity.accessToken()
        }
        let backend: BackendService = fake ?? LiveBackend(client: client)
        let session = BackendSession(identity: identity, backend: backend, credits: credits, defaults: defaults,
                                     appleChecker: MockAppleChecker())
        hook.session = session
        return (session, LiveBackend(client: client))
    }

    private func call(_ api: BackendService) async -> BackendError? {
        do { _ = try await api.me(); return nil } catch { return error as? BackendError }
    }

    private func replyError(_ status: Int, _ code: String) {
        StubURLProtocol.reply = .init(status: status, body: Data(#"{"error":{"code":"\#(code)","message":"m"}}"#.utf8))
    }

    // MARK: Never replaced

    func testOurAPI401KeepsTheSessionAndSaysCantVerify() async {
        let identity = MockIdentity(user: guest())
        let (session, api) = makeSession(identity: identity, purchased: 0)
        replyError(401, "unauthorized")
        let error = await call(api)
        XCTAssertEqual(error, .unauthorized)
        XCTAssertEqual(session.authNotice, .cantVerify)
        let calls = await identity.calls, user = await identity.user, refreshes = await identity.refreshes
        XCTAssertEqual(refreshes, 1, "refreshed once")
        XCTAssertEqual(StubURLProtocol.requests.count, 2, "retried once, no loop")
        XCTAssertFalse(calls.contains("signOut") || calls.contains("anonymous"), "never a new guest")
        XCTAssertEqual(user?.id, "guest-1")
    }

    func testCantVerifyTryAgainKeepsTheSession() async {
        let identity = MockIdentity(user: guest())
        let (session, _) = makeSession(identity: identity, purchased: 0, fake: FakeBackend())
        session.handleUnauthorizedResponse()
        await session.retryAfterCantVerify()
        XCTAssertNil(session.authNotice)
        let user = await identity.user
        XCTAssertEqual(user?.id, "guest-1")
    }

    func testOurAPI403NeverTouchesTheSession() async {
        let identity = MockIdentity(user: guest())
        let (session, api) = makeSession(identity: identity, purchased: 0)
        replyError(403, "consent_required")
        let error = await call(api)
        XCTAssertEqual(error, .consentRequired)
        XCTAssertNil(session.authNotice)
        let refreshes = await identity.refreshes
        XCTAssertEqual(refreshes, 0)
    }

    func testServerErrorsAndTimeoutsNeverReplace() async {
        let identity = MockIdentity(user: guest())
        let (session, api) = makeSession(identity: identity, purchased: 0)
        replyError(503, "unavailable")
        let server = await call(api)
        XCTAssertEqual(server, .server(status: 503, code: "unavailable"))
        StubURLProtocol.reply = .init(error: URLError(.timedOut))
        let timeout = await call(api)
        XCTAssertEqual(timeout, .network)
        // A refresh that times out after a 401 is a network error too.
        await identity.setRefreshError(URLError(.timedOut))
        replyError(401, "unauthorized")
        let refresh = await call(api)
        XCTAssertEqual(refresh, .network)
        XCTAssertNil(session.authNotice)
        let calls = await identity.calls
        XCTAssertFalse(calls.contains("anonymous"))
    }

    func testOfflineConnectKeepsTheSession() async {
        let identity = MockIdentity(user: guest())
        let (session, _) = makeSession(identity: identity, purchased: 0, fake: FakeBackend())
        await identity.setTokenError(URLError(.notConnectedToInternet))
        await session.connect()
        XCTAssertEqual(session.state, .offline)
        let calls = await identity.calls, user = await identity.user
        XCTAssertFalse(calls.contains("anonymous"))
        XCTAssertEqual(user?.id, "guest-1")
    }

    // MARK: Supabase: permanently invalid

    func testInvalidSessionGuestWithoutCreditsIsReplacedAndReported() async {
        let identity = MockIdentity(user: guest())
        let fake = FakeBackend()
        let (session, _) = makeSession(identity: identity, purchased: 0, fake: fake)
        await identity.setTokenError(IdentityError.sessionInvalid)
        await session.connect()
        let calls = await identity.calls, user = await identity.user, reports = await fake.replacementReports
        XCTAssertEqual(calls, ["signOut", "anonymous"])
        XCTAssertNotEqual(user?.id, "guest-1", "a new guest")
        XCTAssertNil(session.authNotice, "nothing to lose: no prompt")
        XCTAssertEqual(reports, ["invalid_session"])
    }

    func testInvalidSessionGuestWithCreditsAsksFirstAndReplacesOnlyOnDismiss() async {
        let identity = MockIdentity(user: guest())
        let fake = FakeBackend()
        let (session, _) = makeSession(identity: identity, purchased: 40, fake: fake)
        await identity.setTokenError(IdentityError.sessionInvalid)
        await session.connect()
        XCTAssertEqual(session.authNotice, .sessionExpired)
        var calls = await identity.calls
        var reports = await fake.replacementReports
        XCTAssertTrue(calls.isEmpty, "not replaced while the prompt is up")
        XCTAssertTrue(reports.isEmpty)

        await session.dismissSessionExpired()
        calls = await identity.calls
        reports = await fake.replacementReports
        XCTAssertEqual(calls, ["signOut", "anonymous"])
        XCTAssertNil(session.authNotice)
        XCTAssertEqual(reports, ["dismissed_prompt"])
    }

    func testInvalidSessionAppleUserSignsInAgainWithoutANewGuest() async throws {
        let owner = IdentityUser(id: "account-1", isAnonymous: false, email: "a@b.c", fullName: "Sam")
        let identity = MockIdentity(user: owner, appleOwners: ["apple-1": owner])
        let fake = FakeBackend()
        let (session, _) = makeSession(identity: identity, purchased: 0, fake: fake)
        await identity.setTokenError(IdentityError.sessionInvalid)
        await session.connect()
        XCTAssertEqual(session.authNotice, .sessionExpired, "an Apple account is asked too")

        let credential = AppleCredential(userId: "apple-1", idToken: "t", rawNonce: "n", authorizationCode: "c")
        try await session.signInWithApple(credential)
        let calls = await identity.calls, user = await identity.user, reports = await fake.replacementReports
        XCTAssertEqual(calls, ["signIn"], "signed in to the account; no link, no new guest")
        XCTAssertEqual(user?.id, "account-1")
        XCTAssertTrue(session.account.isSignedIn)
        XCTAssertNil(session.authNotice)
        XCTAssertEqual(reports, ["apple_after_expiry"])
    }

    func testInvalidSessionFromTheAPIClientHookAsksTheGuestWithCredits() async {
        let identity = MockIdentity(user: guest())
        let (session, api) = makeSession(identity: identity, purchased: 5)
        await identity.setRefreshError(IdentityError.sessionInvalid)
        replyError(401, "unauthorized")
        let error = await call(api)
        XCTAssertEqual(error, .sessionInvalid)
        XCTAssertEqual(session.authNotice, .sessionExpired)
        let calls = await identity.calls
        XCTAssertFalse(calls.contains("anonymous"))
    }

    // MARK: Which Supabase errors count as permanent

    func testOnlySupabasePermanentErrorsClassifyAsInvalid() {
        func api(_ code: ErrorCode, _ status: Int, _ message: String = "m") -> AuthError {
            .api(message: message, errorCode: code, underlyingData: Data(),
                 underlyingResponse: HTTPURLResponse(url: base, statusCode: status, httpVersion: nil, headerFields: nil)!)
        }
        func invalid(_ error: Error, hadSession: Bool = true) -> Bool {
            (SupabaseIdentity.classify(error, hadSession: hadSession) as? IdentityError) == .sessionInvalid
        }
        XCTAssertTrue(invalid(api(.refreshTokenNotFound, 400)))
        XCTAssertTrue(invalid(api(.refreshTokenAlreadyUsed, 400)))
        XCTAssertTrue(invalid(api(.unknown, 400, "Invalid Refresh Token: Refresh Token Not Found")))
        XCTAssertTrue(invalid(AuthError.sessionMissing), "the SDK cleared a session it was told is invalid")
        XCTAssertFalse(invalid(AuthError.sessionMissing, hadSession: false), "never signed in: not invalid")
        XCTAssertFalse(invalid(api(.unexpectedFailure, 500)), "5xx")
        XCTAssertFalse(invalid(api(.unknown, 503, "invalid_grant")), "5xx even with that text")
        XCTAssertFalse(invalid(URLError(.timedOut)))
        XCTAssertFalse(invalid(URLError(.notConnectedToInternet)))
    }
}
