import UIKit
import XCTest
@testable import Lumo

/// Step 8: the credit ledger (daily + purchased buckets, midnight refill), retention copy, and Delete my data / Clear all reaching the backend.
@MainActor
final class PurchasesTests: XCTestCase {
    private var defaults: UserDefaults!
    private var suiteName = ""
    private var now = Date(timeIntervalSince1970: 1_800_000_000)   // 2027-01-15, mid-morning UTC
    private var calendar: Calendar = {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(identifier: "Europe/London")!
        return calendar
    }()

    override func setUp() async throws {
        suiteName = "PurchasesTests-\(UUID().uuidString)"
        defaults = UserDefaults(suiteName: suiteName)
    }

    override func tearDown() async throws {
        defaults.removePersistentDomain(forName: suiteName)
    }

    private func makeCredits() -> CreditStore {
        CreditStore(defaults: defaults, now: { [unowned self] in now }, calendar: calendar)
    }

    private func gold() -> ActivePlan { ActivePlan(tier: .gold, renewsAt: now.addingTimeInterval(6 * 86_400)) }

    // MARK: Ledger

    func testMidnightRefillWithoutRollover() throws {
        let credits = makeCredits()
        credits.setPlan(gold())
        XCTAssertEqual(credits.daily, 10, "a new plan starts today with its allowance")
        try credits.spend(3)
        XCTAssertEqual(credits.daily, 7)

        let midnight = calendar.startOfDay(for: now).addingTimeInterval(86_400)
        now = midnight.addingTimeInterval(-60)
        credits.refillIfNeeded()
        XCTAssertEqual(credits.daily, 7, "no refill before midnight")
        now = midnight.addingTimeInterval(60)
        credits.refillIfNeeded()
        XCTAssertEqual(credits.daily, 10, "refilled to the allowance, yesterday's 7 don't roll over")

        credits.setPlan(nil)
        credits.addPurchased(4)
        now = now.addingTimeInterval(86_400)
        credits.refillIfNeeded()
        XCTAssertEqual(credits.daily, 0, "no plan, no daily credits")
        XCTAssertEqual(credits.purchased, 4, "purchased credits never expire")
    }

    func testSpendsDailyFirstAndRefundsToTheSameBucket() throws {
        let credits = makeCredits()
        credits.setPlan(ActivePlan(tier: .plus, renewsAt: now.addingTimeInterval(86_400 * 6)))
        credits.addPurchased(4)
        for _ in 0..<4 { try credits.spend() }
        let fromDaily = try credits.spend()
        XCTAssertEqual(fromDaily, CreditSpend(daily: 1, purchased: 0))
        let fromPurchased = try credits.spend()
        XCTAssertEqual(fromPurchased, CreditSpend(daily: 0, purchased: 1))
        XCTAssertEqual(credits.daily, 0)
        XCTAssertEqual(credits.purchased, 3)

        credits.refund(fromDaily)
        XCTAssertEqual(credits.daily, 1)
        XCTAssertEqual(credits.purchased, 3)
        credits.refund(fromPurchased)
        XCTAssertEqual(credits.purchased, 4)
    }

    func testFailedJobRefundsToTheBucketItCameFrom() async throws {
        let credits = makeCredits()
        credits.setPlan(gold())
        credits.addPurchased(2)
        while credits.daily > 1 { try credits.spend() }
        let container = CreationStore.makeContainer(inMemory: true)
        let files = CreationFiles(root: FileManager.default.temporaryDirectory.appendingPathComponent("Purchases-\(UUID())/Creations"))
        let jobs = JobStore(container: container, files: files, credits: credits,
                            service: MockGenerationService(queuedDuration: 0, runningDuration: 0, failure: .system),
                            pollInterval: { _ in 0.01 })
        let jpeg = UIGraphicsImageRenderer(size: CGSize(width: 8, height: 8)).jpegData(withCompressionQuality: 0.8) {
            UIColor.orange.setFill(); $0.fill(CGRect(x: 0, y: 0, width: 8, height: 8))
        }
        let id = try jobs.start(lookId: "night-flash", gender: .women, imageData: jpeg)
        XCTAssertEqual(jobs.creation(id)?.creditsFromDaily, 1)
        XCTAssertEqual(credits.daily, 0)
        for _ in 0..<200 where jobs.creation(id)?.status != .failed { try await Task.sleep(for: .milliseconds(10)) }
        XCTAssertEqual(jobs.creation(id)?.status, .failed)
        XCTAssertEqual(credits.daily, 1, "refunded to daily")
        XCTAssertEqual(credits.purchased, 2, "purchased untouched")
    }

    func testLedgerPersistsAcrossRelaunch() throws {
        let credits = makeCredits()
        credits.setPlan(gold())
        credits.addPurchased(4)
        try credits.spend(2)
        credits.markStarterBought()
        let relaunched = makeCredits()
        XCTAssertEqual(relaunched.daily, 8)
        XCTAssertEqual(relaunched.purchased, 4)
        XCTAssertEqual(relaunched.plan, credits.plan)
        XCTAssertTrue(relaunched.starterBought)
    }

    // MARK: Copy

    func testRetentionDaysArePluralised() {
        XCTAssertEqual(AppConfig.days(1), "1 day")
        XCTAssertEqual(AppConfig.days(2), "2 days")
        XCTAssertEqual(AppConfig.days(1, qualifier: "more"), "1 more day")
        XCTAssertEqual(AppConfig.days(3, qualifier: "more"), "3 more days")
        XCTAssertEqual(AppConfig.retentionText, AppConfig.resultRetentionDays == 1 ? "1 day" : "\(AppConfig.resultRetentionDays) days")

        let today = calendar.startOfDay(for: now).addingTimeInterval(3600)
        XCTAssertEqual(CreationStatusLine.day(today, now: now, calendar: calendar), "Today")
        XCTAssertEqual(CreationStatusLine.day(today.addingTimeInterval(-86_400), now: now, calendar: calendar), "Yesterday")
    }

    // MARK: Deleting

    func testDeleteMyDataKeepsCreditsAndPurchases() async throws {
        let credits = makeCredits()
        credits.setPlan(gold())
        credits.addPurchased(20)
        let favourites = FavouriteFilters(defaults: defaults, catalog: nil)
        favourites.replace(with: ["mono", "coast"], catalog: nil)

        let service = MockGenerationService()
        let files = CreationFiles(root: FileManager.default.temporaryDirectory.appendingPathComponent("Delete-\(UUID())/Creations"))
        let jobs = JobStore(container: CreationStore.makeContainer(inMemory: true), files: files, credits: credits, service: service)
        let data = Data([0xFF, 0xD8, 0xFF])
        let ready = jobs.insertForDebug(lookId: "night-flash", gender: .women, status: .ready, before: data, after: data)
        jobs.insertForDebug(lookId: "night-flash", gender: .women, status: .processing, before: data, after: nil)

        AccountData.deleteMyData(jobs: jobs, favourites: favourites, defaults: defaults)
        XCTAssertTrue(jobs.creations.isEmpty)
        XCTAssertFalse(FileManager.default.fileExists(atPath: files.folder(ready).path))
        XCTAssertTrue(favourites.ids.isEmpty)
        XCTAssertEqual(credits.daily, 10)
        XCTAssertEqual(credits.purchased, 20)
        XCTAssertEqual(credits.plan?.tier, .gold)
        XCTAssertEqual(makeCredits().purchased, 20, "persisted ledger untouched")

        try await Task.sleep(for: .milliseconds(100))
        let calls = await service.remoteDeletes
        XCTAssertEqual(calls, ["all+active"], "DELETE /v1/results incl. running jobs")
    }

    func testClearAllDeletesRemoteResultsAndKeepsInProgress() async throws {
        let service = MockGenerationService()
        let files = CreationFiles(root: FileManager.default.temporaryDirectory.appendingPathComponent("Clear-\(UUID())/Creations"))
        let jobs = JobStore(container: CreationStore.makeContainer(inMemory: true), files: files,
                            credits: CreditStore(defaults: nil), service: service)
        let data = Data([0xFF, 0xD8, 0xFF])
        let ready = jobs.insertForDebug(lookId: "night-flash", gender: .women, status: .ready, before: data, after: data)
        let running = jobs.insertForDebug(lookId: "night-flash", gender: .women, status: .processing, before: data, after: nil)
        let readyJob = try XCTUnwrap(jobs.creation(ready)?.jobId)
        jobs.clearAll()
        XCTAssertNil(jobs.creation(ready))
        XCTAssertNotNil(jobs.creation(running))
        try await Task.sleep(for: .milliseconds(100))
        let calls = await service.remoteDeletes
        XCTAssertEqual(calls, ["all"], "DELETE /v1/results without running jobs")
        XCTAssertTrue(jobs.dismissedJobIds.contains(readyJob), "recovery never brings it back")
    }
}
