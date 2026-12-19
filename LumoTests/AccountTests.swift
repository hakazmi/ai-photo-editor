import UIKit
import XCTest
@testable import Lumo

/// B3b/B4: Sign in with Apple (link / merge), revoked credential, sign out, and the cloud library with the switch on
/// (`library: true`; the code stays) and off (the default: Creations are local-only, sign-out keeps them).
@MainActor
final class AccountTests: XCTestCase {
    private let jpeg: Data = UIGraphicsImageRenderer(size: CGSize(width: 8, height: 8)).jpegData(withCompressionQuality: 0.8) {
        UIColor.orange.setFill()
        $0.fill(CGRect(x: 0, y: 0, width: 8, height: 8))
    }
    private var defaults: UserDefaults!

    override func setUp() {
        super.setUp()
        defaults = UserDefaults(suiteName: "AccountTests-\(UUID())")
    }

    private func makeJobs() -> JobStore {
        let credits = CreditStore(defaults: nil, purchased: 5)
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("AccountTests-\(UUID())/Creations")
        let jpeg = jpeg
        return JobStore(container: CreationStore.makeContainer(inMemory: true), files: CreationFiles(root: root),
                        credits: credits, service: MockGenerationService(), download: { _ in jpeg })
    }

    private func makeSession(identity: MockIdentity, backend: FakeBackend, jobs: JobStore,
                             checker: AppleCredentialChecker = MockAppleChecker(), library: Bool = true) -> BackendSession {
        let session = BackendSession(identity: identity, backend: backend, credits: jobs.credits, defaults: defaults,
                                     appleChecker: checker)
        session.cloudLibraryEnabled = library
        session.jobs = jobs
        return session
    }

    private func credential(_ userId: String = "apple-1", name: String? = "Alex Morgan") -> AppleCredential {
        AppleCredential(userId: userId, idToken: "id-token", rawNonce: "nonce", authorizationCode: "code-1",
                        fullName: name, email: "alex@privaterelay.appleid.com")
    }

    private func cloudItem(_ id: String, jobId: String? = nil, clientId: String? = nil) -> CloudCreation {
        CloudCreation(id: id, lookId: "night-flash", jobId: jobId, clientId: clientId, width: 10, height: 10,
                      createdAt: "2026-12-01T10:00:00Z", url: "https://s3.example/\(id).jpg")
    }

    // MARK: Nonce

    func testNonceIsRandomAndHashedWithSHA256() {
        let a = AppleNonce.make(), b = AppleNonce.make()
        XCTAssertEqual(a.count, 32)
        XCTAssertNotEqual(a, b)
        let allowed = Set("0123456789ABCDEFGHIJKLMNOPQRSTUVXYZabcdefghijklmnopqrstuvwxyz-._")
        XCTAssertTrue(a.allSatisfy(allowed.contains))
        XCTAssertEqual(AppleNonce.sha256("abc"), "ba7816bf8f01cfea414140de5dae2223b00361a396177a9cb410ff61f20015ad")
        XCTAssertEqual(AppleNonce.sha256(a).count, 64)
    }

    // MARK: Sign in

    func testGuestLinksAppleKeepsTheUserAndImportsLocalCreations() async throws {
        let identity = MockIdentity(user: IdentityUser(id: "guest-1", isAnonymous: true))
        let backend = FakeBackend()
        let jobs = makeJobs()
        let local = jobs.insertForDebug(lookId: "night-flash", gender: .women, status: .ready, before: jpeg, after: jpeg,
                                        jobId: "")
        let session = makeSession(identity: identity, backend: backend, jobs: jobs)

        try await session.signInWithApple(credential())

        let user = await identity.user
        XCTAssertEqual(user?.id, "guest-1", "linking keeps the user id")
        XCTAssertEqual(user?.fullName, "Alex Morgan", "Apple's name goes into the user metadata")
        XCTAssertEqual(session.account, .apple(name: "Alex Morgan", email: "alex@privaterelay.appleid.com"))
        let codes = await backend.appleCodes, linked = await backend.linkedCalls, merged = await backend.mergedTokens
        XCTAssertEqual(codes, ["code-1"], "authorization code → server (token revocation)")
        XCTAssertEqual(linked, 1)
        XCTAssertTrue(merged.isEmpty, "no merge when linking worked")
        let imports = await backend.importCalls
        XCTAssertEqual(imports, [local.uuidString.lowercased()], "client_id = the local creation id")
        XCTAssertEqual(jobs.creation(local)?.cloudId, "c-1")
        XCTAssertNotNil(jobs.cloud, "Creations switched to cloud mode")
        XCTAssertEqual(defaults.string(forKey: BackendSession.appleUserKey), "apple-1")
        XCTAssertEqual(jobs.creations.count, 1, "the imported creation isn't cached twice")
    }

    func testAppleIdThatAlreadyHasAnAccountSignsInAndMergesTheGuest() async throws {
        let owner = IdentityUser(id: "account-9", isAnonymous: false, email: "a@b.c", fullName: "Sam")
        let identity = MockIdentity(user: IdentityUser(id: "guest-2", isAnonymous: true), appleOwners: ["apple-1": owner])
        let backend = FakeBackend()
        await backend.addCloud(cloudItem("c-old"))   // history from the other phone
        let jobs = makeJobs()
        let local = jobs.insertForDebug(lookId: "night-flash", gender: .women, status: .ready, before: jpeg, after: jpeg,
                                        jobId: "")
        let session = makeSession(identity: identity, backend: backend, jobs: jobs)

        try await session.signInWithApple(credential(name: nil))

        let calls = await identity.calls, user = await identity.user
        XCTAssertEqual(calls, ["link", "signIn"])
        XCTAssertEqual(user?.id, "account-9", "signed in to the existing account")
        let merged = await backend.mergedTokens
        XCTAssertEqual(merged, ["token-guest-2"], "merge sends the guest's access token")
        let imports = await backend.importCalls
        XCTAssertEqual(imports, [local.uuidString.lowercased()], "this phone's creations go into the account")
        XCTAssertEqual(jobs.creations.count, 2, "cloud history + the imported local one")
        XCTAssertEqual(Set(jobs.creations.compactMap(\.cloudId)), ["c-old", "c-2"])
        XCTAssertEqual(session.account, .apple(name: "Sam", email: "a@b.c"))
    }

    func testReusedAppleTokenAsksAppleAgain() async throws {
        let owner = IdentityUser(id: "account-9", isAnonymous: false)
        let identity = MockIdentity(user: IdentityUser(id: "guest-3", isAnonymous: true), appleOwners: ["apple-1": owner],
                                    refusesReusedToken: true)
        let backend = FakeBackend()
        let session = makeSession(identity: identity, backend: backend, jobs: makeJobs())
        var asked = 0
        try await session.signInWithApple(credential()) {
            asked += 1
            return self.credential()
        }
        XCTAssertEqual(asked, 1)
        let calls = await identity.calls, merged = await backend.mergedTokens
        XCTAssertEqual(calls, ["link", "signIn", "signIn"])
        XCTAssertEqual(merged, ["token-guest-3"])
    }

    // MARK: Cloud history

    func testImportIsIdempotent() async throws {
        let backend = FakeBackend()
        let jobs = makeJobs()
        let local = jobs.insertForDebug(lookId: "night-flash", gender: .women, status: .ready, before: jpeg, after: jpeg)
        await jobs.importLocal(backend)
        await jobs.importLocal(backend)
        var imports = await backend.importCalls
        XCTAssertEqual(imports.count, 1, "an imported creation isn't sent again")
        // Even if the phone lost the cloud id, the server keeps one creation per client id.
        jobs.creation(local)?.cloudId = nil
        await jobs.importLocal(backend)
        imports = await backend.importCalls
        let cloud = await backend.cloud
        XCTAssertEqual(imports.count, 2)
        XCTAssertEqual(cloud.count, 1)
        XCTAssertEqual(jobs.creation(local)?.cloudId, "c-1")
    }

    func testSyncDoesNotDuplicateResultsMadeOnThisPhone() async throws {
        let backend = FakeBackend()
        let jobs = makeJobs()
        let local = jobs.insertForDebug(lookId: "night-flash", gender: .women, status: .ready, before: jpeg, after: jpeg,
                                        jobId: "job-1")
        await backend.addCloud(cloudItem("c-job", jobId: "job-1"))   // the server added it for the signed-in user
        await backend.addCloud(cloudItem("c-other"))                // made on another phone
        try await jobs.syncCloud(backend)
        try await jobs.syncCloud(backend)
        XCTAssertEqual(jobs.creations.count, 2)
        XCTAssertEqual(jobs.creation(local)?.cloudId, "c-job")
        let other = try XCTUnwrap(jobs.creations.first { $0.cloudId == "c-other" })
        XCTAssertNotNil(other.afterPath, "cloud results are cached on the phone")
        XCTAssertNil(other.resultURL, "presigned URLs aren't stored")
        XCTAssertTrue(other.seen)
    }

    func testSyncRemovesCreationsDeletedOnAnotherPhone() async throws {
        let backend = FakeBackend()
        let jobs = makeJobs()
        await backend.addCloud(cloudItem("c-1"))
        await backend.addCloud(cloudItem("c-2"))
        try await jobs.syncCloud(backend)
        XCTAssertEqual(jobs.creations.count, 2)
        await backend.removeCloud("c-1")
        try await jobs.syncCloud(backend)
        XCTAssertEqual(jobs.creations.compactMap(\.cloudId), ["c-2"])
    }

    func testSyncReadsEveryPage() async throws {
        let backend = FakeBackend()
        for index in 0..<(JobStore.cloudPageSize + 3) { await backend.addCloud(cloudItem("c-\(index)")) }
        let jobs = makeJobs()
        try await jobs.syncCloud(backend)
        let pages = await backend.listCalls
        XCTAssertEqual(pages, 2)
        XCTAssertEqual(jobs.creations.count, JobStore.cloudPageSize + 3)
    }

    func testDeleteCallsTheCloudAfterTheUndoWindow() async throws {
        let backend = FakeBackend()
        let jobs = makeJobs()
        jobs.cloud = backend
        jobs.undoWindow = .milliseconds(10)
        await backend.addCloud(cloudItem("c-1"))
        try await jobs.syncCloud(backend)
        let id = try XCTUnwrap(jobs.creations.first?.id)
        XCTAssertTrue(jobs.delete(id))
        try await Task.sleep(for: .milliseconds(300))
        let deleted = await backend.deletedCreations
        XCTAssertEqual(deleted, ["c-1"])
    }

    // MARK: Session rules

    func testRevokedAppleCredentialSignsOutToANewGuestAndKeepsCreations() async throws {
        let identity = MockIdentity(user: MockIdentity.sampleAppleUser)
        let backend = FakeBackend()
        let jobs = makeJobs()
        jobs.insertForDebug(lookId: "night-flash", gender: .women, status: .ready, before: jpeg, after: jpeg)
        defaults.set("apple-1", forKey: BackendSession.appleUserKey)
        let session = makeSession(identity: identity, backend: backend, jobs: jobs,
                                  checker: MockAppleChecker(revoked: true), library: false)

        await session.connect()

        XCTAssertEqual(session.account, .guest)
        XCTAssertEqual(jobs.creations.count, 1, "creations stay on this phone (they aren't in the cloud)")
        XCTAssertNil(jobs.cloud)
        XCTAssertNil(defaults.string(forKey: BackendSession.appleUserKey))
        let user = await identity.user
        XCTAssertEqual(user?.isAnonymous, true, "a new guest")
    }

    func testRevokedWithLibraryOnClearsTheCloudCache() async throws {
        let identity = MockIdentity(user: MockIdentity.sampleAppleUser)
        let backend = FakeBackend()
        await backend.addCloud(cloudItem("c-1"))
        let jobs = makeJobs()
        defaults.set("apple-1", forKey: BackendSession.appleUserKey)
        let session = makeSession(identity: identity, backend: backend, jobs: jobs, checker: MockAppleChecker(revoked: true))
        try await jobs.syncCloud(backend)
        await session.connect()
        XCTAssertEqual(session.account, .guest)
        XCTAssertTrue(jobs.creations.isEmpty, "cloud cache cleared")
    }

    func testValidAppleCredentialStaysSignedIn() async throws {
        let identity = MockIdentity(user: MockIdentity.sampleAppleUser)
        let backend = FakeBackend()
        await backend.addCloud(cloudItem("c-1"))
        let jobs = makeJobs()
        defaults.set("apple-1", forKey: BackendSession.appleUserKey)
        let session = makeSession(identity: identity, backend: backend, jobs: jobs)
        await session.connect()
        XCTAssertTrue(session.account.isSignedIn)
        XCTAssertEqual(jobs.creations.count, 1, "connect loads the cloud history")
    }

    func testSignOutKeepsCreationsOnThisPhone() async throws {
        let owner = IdentityUser(id: "account-1", isAnonymous: false, email: "a@b.c", fullName: "Sam")
        let identity = MockIdentity(user: owner, appleOwners: ["apple-1": owner])
        let backend = FakeBackend()
        let jobs = makeJobs()
        let kept = jobs.insertForDebug(lookId: "night-flash", gender: .women, status: .ready, before: jpeg, after: jpeg)
        jobs.insertForDebug(lookId: "night-flash", gender: .women, status: .processing, before: jpeg, after: nil)
        let session = makeSession(identity: identity, backend: backend, jobs: jobs, library: false)
        await session.connect()
        XCTAssertNil(jobs.cloud, "library off: no cloud mode even when signed in")
        let listed = await backend.listCalls
        XCTAssertEqual(listed, 0, "no cloud fetch")

        await session.signOut()
        XCTAssertEqual(session.account, .guest)
        XCTAssertEqual(jobs.creations.map(\.id), [kept], "finished creations stay; the account's running look is dropped")
        XCTAssertNotNil(jobs.creation(kept)?.afterPath)
    }

    func testLibraryOffSignInImportsNothing() async throws {
        let identity = MockIdentity(user: IdentityUser(id: "guest-1", isAnonymous: true))
        let backend = FakeBackend()
        let jobs = makeJobs()
        jobs.insertForDebug(lookId: "night-flash", gender: .women, status: .ready, before: jpeg, after: jpeg, jobId: "")
        let session = makeSession(identity: identity, backend: backend, jobs: jobs, library: false)
        try await session.signInWithApple(credential())
        let imports = await backend.importCalls, listed = await backend.listCalls, linked = await backend.linkedCalls
        XCTAssertTrue(session.account.isSignedIn)
        XCTAssertEqual(imports, [], "no import after sign-in")
        XCTAssertEqual(listed, 0, "no cloud fetch")
        XCTAssertEqual(linked, 1, "account/linked still called (the server skips the promote)")
        XCTAssertEqual(jobs.creations.count, 1)
    }

    func testSignOutWithLibraryOnClearsTheCloudCacheAndSigningInBringsItBack() async throws {
        let owner = IdentityUser(id: "account-1", isAnonymous: false, email: "a@b.c", fullName: "Sam")
        let identity = MockIdentity(user: owner, appleOwners: ["apple-1": owner])
        let backend = FakeBackend()
        await backend.addCloud(cloudItem("c-1"))
        let jobs = makeJobs()
        let session = makeSession(identity: identity, backend: backend, jobs: jobs)
        await session.connect()
        XCTAssertEqual(jobs.creations.count, 1)

        await session.signOut()
        XCTAssertEqual(session.account, .guest)
        XCTAssertTrue(jobs.creations.isEmpty, "this phone's copy is gone")
        let cloud = await backend.cloud
        XCTAssertEqual(cloud.count, 1, "the cloud keeps it")

        try await session.signInWithApple(credential())
        XCTAssertTrue(session.account.isSignedIn)
        XCTAssertEqual(jobs.creations.compactMap(\.cloudId), ["c-1"], "history back from the cloud")
    }

    func testMockWorldSignInAndOut() async throws {
        let jobs = makeJobs()
        let session = BackendSession(mockWith: jobs.credits)
        session.jobs = jobs
        XCTAssertEqual(session.account, .guest)
        try await session.signInWithApple(AppleSignInButton.mockCredential())
        XCTAssertEqual(session.account, .apple(name: "Alex Morgan", email: MockIdentity.sampleAppleUser.email))
        XCTAssertNil(jobs.cloud, "nothing leaves the phone in the mock world")
        await session.signOut()
        XCTAssertEqual(session.account, .guest)
    }

    // MARK: Prompts

    func testProtectCreditsPromptOnceAfterAGuestsFirstPurchase() async throws {
        let credits = CreditStore(defaults: nil)
        let suite = "AccountTests-\(UUID().uuidString)"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let store = RevenueCatPurchases(client: MockStoreClient(delay: .zero).applying(to: credits), credits: credits,
                                        defaults: defaults)
        await store.startWithoutIdentity()
        var guest = true
        store.isGuestAccount = { guest }
        let first = await store.purchase(.pack40)
        XCTAssertEqual(first, .completed)
        XCTAssertTrue(store.signInPromptPending, "a guest's first purchase asks")
        store.markSignInPromptShown()
        _ = await store.purchase(.plus)
        XCTAssertFalse(store.signInPromptPending, "only once")
        guest = false
        defaults.removeObject(forKey: RevenueCatPurchases.signInPromptShownKey)
        _ = await store.purchase(.pack40)
        XCTAssertFalse(store.signInPromptPending, "signed-in users aren't asked")
    }

}
