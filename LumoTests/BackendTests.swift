import XCTest
@testable import Lumo

/// Answers every request of its URLSession with a canned status + body (or a network error); records the requests.
final class StubURLProtocol: URLProtocol {
    struct Reply { var status = 200; var body = Data(); var error: URLError? }
    nonisolated(unsafe) static var reply = Reply()
    /// Replies used first, in order (then `reply`).
    nonisolated(unsafe) static var queue: [Reply] = []
    nonisolated(unsafe) static var requests: [URLRequest] = []

    static var session: URLSession {
        let config = URLSessionConfiguration.ephemeral
        config.protocolClasses = [StubURLProtocol.self]
        return URLSession(configuration: config)
    }

    override class func canInit(with request: URLRequest) -> Bool { true }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }

    override func startLoading() {
        Self.requests.append(request)
        let reply = Self.queue.isEmpty ? Self.reply : Self.queue.removeFirst()
        if let error = reply.error { return client!.urlProtocol(self, didFailWithError: error) }
        let response = HTTPURLResponse(url: request.url!, statusCode: reply.status, httpVersion: nil, headerFields: nil)!
        client!.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
        client!.urlProtocol(self, didLoad: reply.body)
        client!.urlProtocolDidFinishLoading(self)
    }

    override func stopLoading() {}
}

/// A thread-safe counter for @Sendable closures in tests.
final class Counter: @unchecked Sendable {
    private let lock = NSLock()
    private var count = 0
    var value: Int { lock.withLock { count } }
    func increment() { lock.withLock { count += 1 } }
}

final class APIClientTests: XCTestCase {
    private let base = URL(string: "https://api.example")!

    override func setUp() {
        StubURLProtocol.requests = []
        StubURLProtocol.queue = []
    }

    private func client(token: @escaping APIClient.TokenProvider = { _ in "tkn" },
                        onUnauthorized: (@Sendable () async -> Void)? = nil) -> LiveBackend {
        LiveBackend(client: APIClient(baseURL: base, session: StubURLProtocol.session, onUnauthorized: onUnauthorized,
                                      token: token))
    }

    private func reply(_ status: Int, code: String) {
        StubURLProtocol.reply = .init(status: status, body: Data(#"{"error":{"code":"\#(code)","message":"m"}}"#.utf8))
    }

    private func error(_ call: () async throws -> Void) async -> BackendError? {
        do { try await call(); return nil } catch { return error as? BackendError }
    }

    func testErrorShapeMapsToTypedErrors() async {
        let cases: [(Int, String, BackendError)] = [
            (402, "insufficient_credits", .insufficientCredits),
            (422, "blocked", .blocked),
            (403, "guest_no_cloud", .guestNoCloud),
            (404, "not_found", .notFound),
            (429, "too_many_active_jobs", .rateLimited(code: "too_many_active_jobs")),
            (403, "consent_required", .consentRequired),
            (500, "internal", .server(status: 500, code: "internal")),
        ]
        for (status, code, expected) in cases {
            reply(status, code: code)
            let got = await error { _ = try await client().me() }
            XCTAssertEqual(got, expected, "\(status) \(code)")
        }
    }

    func testOfflineAndMissingSessionAreNetworkErrors() async {
        StubURLProtocol.reply = .init(error: URLError(.notConnectedToInternet))
        let offline = await error { _ = try await client().me() }
        XCTAssertEqual(offline, .network)
        XCTAssertTrue(offline?.isTransient == true)

        struct NoSession: Error {}
        StubURLProtocol.reply = .init()
        let unsigned = await error { _ = try await client(token: { _ in throw NoSession() }).me() }
        XCTAssertEqual(unsigned, .network)
        XCTAssertTrue(StubURLProtocol.requests.count == 1, "no request without a token")
    }

    func testTransientClassification() {
        XCTAssertTrue(BackendError.server(status: 503, code: "x").isTransient)
        XCTAssertTrue(BackendError.unauthorized.isTransient, "the session is being recovered")
        XCTAssertFalse(BackendError.rateLimited(code: "too_many_active_jobs").isTransient, "429: tell the user at once")
        XCTAssertFalse(BackendError.consentRequired.isTransient)
        XCTAssertFalse(BackendError.server(status: 400, code: "bad_input").isTransient)
        XCTAssertFalse(BackendError.insufficientCredits.isTransient)
        XCTAssertFalse(BackendError.blocked.isTransient)
    }

    func testRequestsCarryBearerTokenAndSnakeCaseBody() async throws {
        StubURLProtocol.reply = .init(status: 201, body: Data(#"{"job_id":"j1","status":"queued","created":true}"#.utf8))
        let created = try await client().createJob(lookId: "night-flash", gender: .men, inputKey: "in/k.jpg", idempotencyKey: "key-1")
        XCTAssertEqual(created.jobId, "j1")
        let request = try XCTUnwrap(StubURLProtocol.requests.last)
        XCTAssertEqual(request.url?.absoluteString, "https://api.example/v1/jobs")
        XCTAssertEqual(request.value(forHTTPHeaderField: "Authorization"), "Bearer tkn")
        let body = try XCTUnwrap(request.httpBodyStream.map(Self.read) ?? request.httpBody)
        let json = try XCTUnwrap(JSONSerialization.jsonObject(with: body) as? [String: String])
        XCTAssertEqual(json, ["look_id": "night-flash", "input_key": "in/k.jpg", "idempotency_key": "key-1", "gender": "men"])
    }

    /// 401: the session is refreshed once and the request retried with the new token.
    func test401RefreshesOnceAndRetries() async throws {
        let me = Data(#"{"user_id":"u","is_guest":true,"tier":"none","daily_credits":0,"purchased_credits":3,"total_credits":3,"starter_pack_eligible":true}"#.utf8)
        StubURLProtocol.queue = [.init(status: 401, body: Data(#"{"error":{"code":"unauthorized","message":"m"}}"#.utf8)),
                                 .init(status: 200, body: me)]
        let refreshes = Counter()
        let result = try await client(token: { force in
            if force { refreshes.increment(); return "fresh" }
            return "stale"
        }).me()
        XCTAssertEqual(result.totalCredits, 3)
        XCTAssertEqual(refreshes.value, 1)
        XCTAssertEqual(StubURLProtocol.requests.map { $0.value(forHTTPHeaderField: "Authorization") },
                       ["Bearer stale", "Bearer fresh"])
    }

    /// A second 401 tells the session once ("Can't verify"), throws `.unauthorized`, and never loops.
    func test401TwiceRecoversOnceWithoutLooping() async {
        reply(401, code: "unauthorized")
        let recoveries = Counter()
        let got = await error { _ = try await self.client(onUnauthorized: { recoveries.increment() }).me() }
        XCTAssertEqual(got, .unauthorized)
        XCTAssertEqual(StubURLProtocol.requests.count, 2, "one retry, no loop")
        XCTAssertEqual(recoveries.value, 1)
    }

    /// A refresh that fails for a temporary reason (offline, timeout, 5xx) is a network error: nothing is replaced.
    func test401WithATemporaryRefreshFailureIsANetworkError() async {
        reply(401, code: "unauthorized")
        let unauthorized = Counter(), invalid = Counter()
        let got = await error {
            _ = try await LiveBackend(client: APIClient(
                baseURL: self.base, session: StubURLProtocol.session,
                onUnauthorized: { unauthorized.increment() }, onSessionInvalid: { invalid.increment() },
                token: { force in if force { throw URLError(.timedOut) }; return "stale" })).me()
        }
        XCTAssertEqual(got, .network)
        XCTAssertEqual(StubURLProtocol.requests.count, 1)
        XCTAssertEqual(unauthorized.value + invalid.value, 0)
    }

    /// Only Supabase's "refresh token invalid" reaches `onSessionInvalid`.
    func test401WithAPermanentlyInvalidSessionCallsTheSessionHook() async {
        reply(401, code: "unauthorized")
        let unauthorized = Counter(), invalid = Counter()
        let got = await error {
            _ = try await LiveBackend(client: APIClient(
                baseURL: self.base, session: StubURLProtocol.session,
                onUnauthorized: { unauthorized.increment() }, onSessionInvalid: { invalid.increment() },
                token: { force in if force { throw IdentityError.sessionInvalid }; return "stale" })).me()
        }
        XCTAssertEqual(got, .sessionInvalid)
        XCTAssertEqual(invalid.value, 1)
        XCTAssertEqual(unauthorized.value, 0)
    }

    func testMeDecodesThePlan() async throws {
        StubURLProtocol.reply = .init(body: Data(#"""
        {"user_id":"u","is_guest":true,"tier":"gold","tier_expires_at":"2026-12-22T10:00:00.123456+00:00",
         "daily_credits":10,"purchased_credits":95,"total_credits":105,"starter_pack_eligible":false}
        """#.utf8))
        let me = try await client().me()
        XCTAssertEqual(me.totalCredits, 105)
        XCTAssertEqual(me.plan?.tier, .gold)
        XCTAssertNotNil(MeResponse.parseDate("2026-12-22T10:00:00.123456+00:00"))
        XCTAssertNotNil(MeResponse.parseDate("2026-12-22T10:00:00+00:00"))
    }

    func testJobStateMapping() {
        func state(_ status: String, _ code: String? = nil, _ url: String? = nil) -> JobStatus {
            LiveGenerationService.map(JobState(jobId: "j", status: status, errorCode: code, resultUrl: url))
        }
        XCTAssertEqual(state("queued"), .queued)
        XCTAssertEqual(state("processing"), .running)
        XCTAssertEqual(state("done", nil, "https://r.example/a.jpg"), .done(resultURL: URL(string: "https://r.example/a.jpg")!))
        XCTAssertEqual(state("done"), .failed(reason: .system), "done without a URL")
        XCTAssertEqual(state("failed", "blocked"), .failed(reason: .unsafeContent))
        XCTAssertEqual(state("failed", "provider_failed"), .failed(reason: .system))
        XCTAssertEqual(FailureReason.unsafeContent.message, "We couldn't make this look from this photo. Your credits were returned.")
        XCTAssertEqual("\(FailureReason.system.title). \(FailureReason.system.message)", "Something went wrong. Your credits were returned.")
    }

    private static func read(_ stream: InputStream) -> Data {
        stream.open()
        defer { stream.close() }
        var data = Data(), buffer = [UInt8](repeating: 0, count: 4096)
        while stream.hasBytesAvailable {
            let n = stream.read(&buffer, maxLength: buffer.count)
            guard n > 0 else { break }
            data.append(buffer, count: n)
        }
        return data
    }
}

/// In-memory stand-in for the server's account (dev endpoints included).
actor FakeBackend: BackendService {
    var me = MeResponse(userId: "u1", isGuest: true, tier: "none", tierExpiresAt: nil, dailyCredits: 0,
                        purchasedCredits: 100, totalCredits: 100, starterPackEligible: true)
    private(set) var deleted = 0
    /// /v1/dev/* calls (buying must never make any).
    private(set) var devCalls = 0

    func set(_ change: (inout MeResponse) -> Void) { change(&me) }
    func me() async throws -> MeResponse { me }
    var catalogLooks: [CatalogLookInfo] = []
    func setCatalogLooks(_ looks: [CatalogLookInfo]) { catalogLooks = looks }
    func looks() async throws -> [CatalogLookInfo] { catalogLooks }
    private(set) var uploadsCreated = 0
    func createUpload(contentLength: Int?) async throws -> UploadTicket {
        uploadsCreated += 1
        return UploadTicket(uploadUrl: "https://s3.example/u", method: "PUT", headers: [:], key: "inputs/u/\(uploadsCreated).jpg")
    }
    func upload(_ data: Data, to ticket: UploadTicket) async throws {}
    private(set) var jobInputKeys: [String] = []
    func createJob(lookId: String, gender: LookGender, inputKey: String, idempotencyKey: String) async throws -> JobCreated {
        jobInputKeys.append(inputKey)
        return JobCreated(jobId: "j", status: "queued", created: true)
    }
    func job(_ id: String) async throws -> JobState { JobState(jobId: id, status: "queued") }
    func deleteAccount() async throws { deleted += 1 }

    // Retention + consent
    var undelivered: [JobState] = []
    private(set) var resultDeletes: [String] = []
    private(set) var consentVersion: Int?
    private(set) var consentCalls: [String] = []
    func setUndelivered(_ jobs: [JobState]) { undelivered = jobs }
    func undeliveredJobs() async throws -> [JobState] { undelivered }
    func deleteResults(includeActive: Bool) async throws { resultDeletes.append(includeActive ? "all+active" : "all") }
    func deleteJobResult(_ jobId: String) async throws { resultDeletes.append(jobId) }
    func setConsent(version: Int) async throws -> MeResponse {
        consentCalls.append("set:\(version)")
        consentVersion = version
        me.aiConsentVersion = version
        return me
    }
    private(set) var replacementReports: [String] = []
    func reportSessionReplaced(reason: String) async throws { replacementReports.append(reason) }
    private(set) var downloadReports: [String] = []
    func reportDownloadFailed(status: Int?, error: String) async throws { downloadReports.append("\(status.map(String.init) ?? "-") \(error)") }
    func withdrawConsent() async throws -> MeResponse {
        consentCalls.append("withdraw")
        consentVersion = nil
        me.aiConsentVersion = nil
        return me
    }

    // Account + cloud history
    private(set) var appleCodes: [String] = []
    private(set) var linkedCalls = 0
    private(set) var mergedTokens: [String] = []
    private(set) var importCalls: [String] = []
    private(set) var deletedCreations: [String] = []
    private(set) var listCalls = 0
    /// The cloud history, newest first.
    var cloud: [CloudCreation] = []

    func addCloud(_ creation: CloudCreation) { cloud.insert(creation, at: 0) }
    func removeCloud(_ id: String) { cloud.removeAll { $0.id == id } }

    func sendAppleCode(_ authorizationCode: String) async throws { appleCodes.append(authorizationCode) }
    func accountLinked() async throws { linkedCalls += 1 }
    func mergeGuest(token: String) async throws { mergedTokens.append(token) }
    func listCreations(cursor: String?, limit: Int) async throws -> CloudCreationsPage {
        listCalls += 1
        let start = cursor.flatMap(Int.init) ?? 0
        let end = min(cloud.count, start + limit)
        let page = start < end ? Array(cloud[start..<end]) : []
        return CloudCreationsPage(creations: page, nextCursor: end < cloud.count ? String(end) : nil)
    }
    func deleteCreation(_ id: String) async throws {
        deletedCreations.append(id)
        removeCloud(id)
    }
    /// Idempotent by client id, like the server.
    func importCreation(uploadKey: String, lookId: String, createdAt: Date, clientId: String) async throws -> CloudCreation {
        importCalls.append(clientId)
        if let existing = cloud.first(where: { $0.clientId == clientId }) { return existing }
        let creation = CloudCreation(id: "c-\(cloud.count + 1)", lookId: lookId, jobId: nil, clientId: clientId, width: 10,
                                     height: 10, createdAt: ISO8601DateFormatter().string(from: createdAt),
                                     url: "https://s3.example/\(clientId).jpg")
        addCloud(creation)
        return creation
    }

    func devSetCredits(purchased: Int?, daily: Int?, starterPackUsed: Bool?) async throws -> MeResponse {
        devCalls += 1
        if let purchased { me.purchasedCredits = purchased }
        if let daily { me.dailyCredits = daily }
        if let starterPackUsed { me.starterPackEligible = !starterPackUsed }
        me.totalCredits = me.dailyCredits + me.purchasedCredits
        return me
    }

    func devSetTier(_ tier: String, days: Int) async throws -> MeResponse {
        devCalls += 1
        me.tier = tier
        me.tierExpiresAt = ISO8601DateFormatter().string(from: Date().addingTimeInterval(Double(days) * 86_400))
        me.dailyCredits = tier == "gold" ? 10 : 5
        me.totalCredits = me.dailyCredits + me.purchasedCredits
        return me
    }
}

@MainActor
final class ServerCreditsTests: XCTestCase {
    func testApplyTakesTheServerBalanceAndStopsLocalRefill() {
        var now = Date(timeIntervalSince1970: 1_800_000_000)
        let credits = CreditStore(defaults: nil, purchased: 3, now: { now })
        credits.apply(MeResponse(userId: "u", isGuest: true, tier: "plus", tierExpiresAt: nil, dailyCredits: 2,
                                 purchasedCredits: 40, totalCredits: 42, starterPackEligible: false))
        XCTAssertEqual(credits.balance, 42)
        XCTAssertEqual(credits.daily, 2)
        XCTAssertEqual(credits.plan?.tier, .plus)
        XCTAssertTrue(credits.starterBought, "not eligible → the Starter pack is hidden")
        XCTAssertEqual(credits.isGuest, true)
        now += 86_400
        credits.refillIfNeeded()
        XCTAssertEqual(credits.daily, 2, "the server refills, not the phone")
    }

    func testOptimisticSpendIsReconciledWithTheServer() throws {
        let credits = CreditStore(defaults: nil)
        let me = MeResponse(userId: "u", isGuest: true, tier: "none", tierExpiresAt: nil, dailyCredits: 0,
                            purchasedCredits: 100, totalCredits: 100, starterPackEligible: true)
        credits.apply(me)
        try credits.spend(1)
        XCTAssertEqual(credits.balance, 99, "the spend shows right away")
        var after = me
        after.purchasedCredits = 99
        credits.apply(after)
        XCTAssertEqual(credits.balance, 99)
        credits.refund(CreditSpend(daily: 0, purchased: 1))   // local refund of a job the server did charge
        credits.apply(after)
        XCTAssertEqual(credits.balance, 99, "the server wins")
    }

    func testPurchasesNeverCallTheDevEndpointsAndCreditsComeFromTheServer() async throws {
        let backend = FakeBackend()
        let credits = CreditStore(defaults: nil)
        credits.apply(try await backend.me())
        let client = MockStoreClient(delay: .zero)   // the store: no local grant (`apply` not wired)
        let store = RevenueCatPurchases(client: client, credits: credits, defaults: nil)
        store.pollInterval = .milliseconds(10)
        store.pollTimeout = .milliseconds(200)
        var serverGrant = false
        store.reloadAccount = {
            var me = try! await backend.me()
            if serverGrant { me.purchasedCredits += 40 }
            credits.apply(me)
        }
        await store.startWithoutIdentity()

        let before = credits.purchased
        let pending = await store.purchase(.pack40)
        XCTAssertEqual(pending, .pending, "the server doesn't show it yet")
        XCTAssertEqual(credits.purchased, before, "nothing granted on the phone")
        XCTAssertEqual(store.status, .info("Purchase complete. Your credits will appear in a moment."))

        serverGrant = true
        await store.foregroundRefresh()
        XCTAssertEqual(credits.purchased, before + 40, "the next foreground picks up the webhook's grant")
        let devCalls = await backend.devCalls
        XCTAssertEqual(devCalls, 0, "buying never uses /v1/dev/*")
    }

    func testMockDeleteAccountClearsLocalCreations() async throws {
        let credits = CreditStore(defaults: nil, purchased: 5)
        let files = CreationFiles(root: FileManager.default.temporaryDirectory.appendingPathComponent("DeleteAccount-\(UUID())/Creations"))
        let jobs = JobStore(container: CreationStore.makeContainer(inMemory: true), files: files, credits: credits,
                            service: MockGenerationService())
        let data = Data([0xFF, 0xD8, 0xFF])
        jobs.insertForDebug(lookId: "night-flash", gender: .women, status: .ready, before: data, after: data)
        jobs.insertForDebug(lookId: "night-flash", gender: .women, status: .queued, before: data, after: nil, jobId: "")
        let session = BackendSession(mockWith: credits)
        try await session.deleteAccount(jobs: jobs)
        XCTAssertTrue(jobs.creations.isEmpty, "creations and pending jobs gone")
        XCTAssertTrue(jobs.pollTasks.isEmpty)
    }
}
