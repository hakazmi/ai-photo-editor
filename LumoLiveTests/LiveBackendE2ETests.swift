import SwiftData
import XCTest
@testable import Lumo

/// End-to-end against the STAGING backend (fake image provider: no real AI calls). Run only with the LumoLive scheme:
///
///     xcodebuild test -project Lumo.xcodeproj -scheme LumoLive -destination 'platform=iOS Simulator,name=iPhone 17' \
///       -derivedDataPath build/DerivedData
///
/// Guest sign-in → /v1/me shows 100 → one generation saved as a Creation → credits down by the look's cost →
/// the Starter pack (dev endpoint) hides the offer → Delete account (a new guest starts; it is deleted too).
/// The session lives in memory only (no Keychain). Never prints tokens.
@MainActor
final class LiveBackendE2ETests: XCTestCase {
    private let lookId = "night-flash"

    func testGuestGenerateAndDeleteAccount() async throws {
        let credits = CreditStore(defaults: nil)
        guard let session = BackendSession.live(credits: credits, ephemeral: true), let backend = session.backend else {
            throw XCTSkip("This build has no backend config (SUPABASE_URL / SUPABASE_ANON_KEY / LUMO_API_URL).")
        }
        let apiHost = URL(string: AppConfig.apiBaseURL)?.host ?? "?"
        print("LIVE_E2E api host: \(apiHost)")

        // 1. Guest sign-in → 100 credits.
        await session.connect()
        XCTAssertEqual(session.state, .connected, "anonymous sign-in + /v1/me")
        XCTAssertEqual(credits.isGuest, true)
        XCTAssertEqual(credits.balance, 100, "a fresh guest has 100 credits")
        let firstUser = try await backend.me().userId

        // The AI consent the app records before the first photo (the server refuses jobs without it).
        let consented = try await backend.setConsent(version: AIConsent.currentVersion)
        XCTAssertEqual(consented.aiConsentVersion, AIConsent.currentVersion)

        // 2. Generate one look (upload → job → poll → download) into a local Creation.
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("LiveE2E-\(UUID().uuidString)/Creations")
        let files = CreationFiles(root: root)
        defer { try? FileManager.default.removeItem(at: root.deletingLastPathComponent()) }
        let jobs = JobStore(container: CreationStore.makeContainer(inMemory: true), files: files, credits: credits,
                            service: LiveGenerationService(backend: backend))
        var finished = false
        jobs.onJobFinished = { finished = true }

        let sample = try XCTUnwrap(PhotoPreparation.sampleImage(lookId: lookId, gender: .women, side: .before))
        let prepared = try XCTUnwrap(PhotoPreparation.prepare(sample))
        let started = Date()
        let id = try jobs.start(lookId: lookId, gender: .women, imageData: prepared.data)
        XCTAssertEqual(credits.balance, 99, "the spend shows right away")

        while Date().timeIntervalSince(started) < 180 {
            if let creation = jobs.creation(id), !creation.isInProgress, finished,
               creation.status == .failed || creation.afterPath != nil { break }
            try await Task.sleep(for: .milliseconds(250))
        }
        let creation = try XCTUnwrap(jobs.creation(id))
        XCTAssertEqual(creation.status, .ready, "job finished (failure: \(creation.failureReason ?? "none"))")
        XCTAssertFalse(creation.jobId.isEmpty)
        XCTAssertTrue(files.exists(creation.afterPath), "result downloaded to after.jpg")
        let after = try XCTUnwrap(files.url(creation.afterPath)).path
        XCTAssertNotNil(UIImage(contentsOfFile: after), "after.jpg is an image")
        print("LIVE_E2E job done in \(String(format: "%.1f", Date().timeIntervalSince(started)))s")

        // 3. Credits reconciled with the server: down by the look's cost (1).
        await session.refreshCredits()
        XCTAssertEqual(credits.balance, 99, "server balance after one job")

        // 4. Starter pack through the dev endpoint: +5 purchased, offer gone (starter_pack_eligible false).
        let purchases = PurchaseStore(service: BackendPurchaseService(backend: backend), credits: credits, defaults: nil)
        purchases.reconcile = { await session.refreshCredits() }
        XCTAssertNotNil(purchases.starter)
        try await purchases.buy(ProductID.starter)
        XCTAssertEqual(credits.purchased, 104)
        XCTAssertNil(purchases.starter, "Starter pack hidden after buying")

        // 5. Delete account → local creations gone → a new guest with 100 credits.
        try await session.deleteAccount(jobs: jobs)
        XCTAssertTrue(jobs.creations.isEmpty)
        XCTAssertFalse(FileManager.default.fileExists(atPath: after))
        XCTAssertEqual(session.state, .connected)
        let secondUser = try await backend.me().userId
        XCTAssertNotEqual(secondUser, firstUser, "a new anonymous session")
        XCTAssertEqual(credits.balance, 100)

        // Leave nothing behind on staging.
        try await backend.deleteAccount()
        print("LIVE_E2E done: 2 guests created, 2 deleted")
    }
}
