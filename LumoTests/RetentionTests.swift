import UIKit
import XCTest
@testable import Lumo

/// B4 app rules: undelivered recovery, regenerate re-uploads, the decode check, expired results, 429 / 5xx handling,
/// and the AI consent gate.
@MainActor
final class RetentionTests: XCTestCase {
    private var files: CreationFiles!
    private var credits: CreditStore!
    private var downloads: FakeDownloads!
    private var now = Date(timeIntervalSince1970: 1_800_000_000)
    private var defaults: UserDefaults!

    override func setUp() async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("RetentionTests-\(UUID().uuidString)/Creations")
        files = CreationFiles(root: root)
        credits = CreditStore(defaults: nil, purchased: 12)
        downloads = FakeDownloads()
        defaults = UserDefaults(suiteName: "RetentionTests-\(UUID())")
    }

    private func makeStore(_ service: GenerationService, pollInterval: @escaping (TimeInterval) -> TimeInterval? = { _ in 0.01 })
        -> JobStore {
        let clock = JobStore.Clock { [unowned self] in now }
        let store = JobStore(container: CreationStore.makeContainer(inMemory: true), files: files, credits: credits,
                             service: service, pollInterval: pollInterval, download: downloads.downloader, clock: clock,
                             defaults: defaults)
        store.retryDelay = { _ in 0.01 }
        store.sleep = { _ in }   // download retries: no real waiting
        return store
    }

    private func wait(timeout: TimeInterval = 5, _ condition: () -> Bool) async {
        let deadline = Date().addingTimeInterval(timeout)
        while !condition(), Date() < deadline { try? await Task.sleep(for: .milliseconds(5)) }
    }

    private let url = URL(string: "https://results.example/job.jpg")!

    // MARK: Undelivered recovery

    func testUndeliveredRecoveryAfterReinstall() async {
        let service = ScriptedService([.queued])
        let finished = now.addingTimeInterval(-86_400)
        await service.setUndelivered([UndeliveredJob(jobId: "job-9", lookId: "night-flash", finishedAt: finished, resultURL: url)])
        let jobs = makeStore(service)   // a fresh install: no creations
        await jobs.recoverUndelivered()
        XCTAssertEqual(jobs.creations.count, 1)
        let creation = jobs.creations[0]
        XCTAssertEqual(creation.jobId, "job-9")
        XCTAssertEqual(creation.status, .ready)
        XCTAssertFalse(creation.seen, "shows as a new result")
        XCTAssertNotNil(creation.afterPath, "downloaded")
        XCTAssertEqual(creation.completedAt, finished, "days are counted from the job's finish")
        await jobs.recoverUndelivered()
        XCTAssertEqual(jobs.creations.count, 1, "matched by job id: no duplicate")
    }

    func testRecoveryFillsAnUnsavedCreationAndSkipsDeletedOnes() async throws {
        let service = ScriptedService([.queued])
        let jobs = makeStore(service)
        let unsaved = jobs.insertForDebug(lookId: "night-flash", gender: .women, status: .ready, before: downloads.data,
                                          after: nil, jobId: "job-1")
        let deleted = jobs.insertForDebug(lookId: "night-flash", gender: .women, status: .ready, before: downloads.data,
                                          after: downloads.data, jobId: "job-2")
        jobs.undoWindow = .milliseconds(1)
        XCTAssertTrue(jobs.delete(deleted))
        await service.setUndelivered([UndeliveredJob(jobId: "job-1", lookId: "night-flash", finishedAt: now, resultURL: url),
                                      UndeliveredJob(jobId: "job-2", lookId: "night-flash", finishedAt: now, resultURL: url)])
        await jobs.recoverUndelivered()
        XCTAssertNotNil(jobs.creation(unsaved)?.afterPath, "the missing result arrived")
        XCTAssertNil(jobs.creations.first { $0.jobId == "job-2" }, "a job deleted on this phone never comes back")
        try await Task.sleep(for: .milliseconds(50))
        let deletes = await service.remoteDeletes
        XCTAssertEqual(deletes, ["job-2"], "deleting a creation deletes its server result")
    }

    // MARK: Regenerate re-uploads

    func testRegenerateUploadsTheOriginalAgain() async throws {
        let service = ScriptedService([.queued])
        let jobs = makeStore(service)
        let first = try jobs.start(lookId: "night-flash", gender: .women, imageData: downloads.data)
        let before = try XCTUnwrap(jobs.creation(first)?.beforePath, "the original is kept on the phone")
        XCTAssertTrue(files.exists(before))
        await wait { jobs.creation(first)?.jobId.isEmpty == false }
        let second = try XCTUnwrap(try jobs.regenerate(first))
        await wait { jobs.creation(second)?.jobId.isEmpty == false }
        let keys = await service.submittedKeys, images = await service.submittedImages
        XCTAssertEqual(keys.count, 2)
        XCTAssertNotEqual(keys[0], keys[1], "a new job, not the old one")
        XCTAssertEqual(images.count, 2, "the photo is sent again")
        XCTAssertFalse(images[1].isEmpty)
    }

    func testLiveSubmitAlwaysMakesANewUpload() async throws {
        let backend = FakeBackend()
        let service = LiveGenerationService(backend: backend)
        let job = JobSubmission(lookId: "night-flash", gender: .women, image: downloads.data, idempotencyKey: "k")
        _ = try await service.submit(job)
        _ = try await service.submit(job)
        let uploads = await backend.uploadsCreated, keys = await backend.jobInputKeys
        XCTAssertEqual(uploads, 2)
        XCTAssertEqual(Set(keys).count, 2, "never an old input_key")
    }

    func testStartKeepsNothingWhenTheOriginalCantBeSaved() {
        let jobs = makeStore(ScriptedService([.queued]))
        XCTAssertThrowsError(try jobs.start(lookId: "night-flash", gender: .women, imageData: Data("not a photo".utf8))) {
            XCTAssertEqual($0 as? GenerationError, .photoNotSaved)
        }
        XCTAssertTrue(jobs.creations.isEmpty)
        XCTAssertEqual(credits.balance, 12, "nothing spent")
    }

    // MARK: Decode check

    func testUndecodableDownloadRefetchesOnceThenSaves() async throws {
        let fresh = URL(string: "https://results.example/fresh.jpg")!
        let jobs = makeStore(ScriptedService([.done(resultURL: fresh)]))
        downloads.corrupt = 1
        let id = jobs.insertForDebug(lookId: "night-flash", gender: .women, status: .ready, before: nil, after: nil, jobId: "job-1")
        jobs.creation(id)?.resultURL = url.absoluteString
        await jobs.downloadResult(id)
        XCTAssertNotNil(jobs.creation(id)?.afterPath)
        XCTAssertEqual(jobs.creation(id)?.resultURL, fresh.absoluteString)
        XCTAssertEqual(downloads.attempts, 2)
    }

    func testUndecodableEveryTimeStaysUnsaved() async throws {
        let jobs = makeStore(ScriptedService([.done(resultURL: url)]))
        downloads.corrupt = 10   // every attempt of the round (now + 3 retries)
        let id = jobs.insertForDebug(lookId: "night-flash", gender: .women, status: .ready, before: nil, after: nil, jobId: "job-1")
        jobs.creation(id)?.resultURL = url.absoluteString
        await jobs.downloadResult(id)
        let creation = try XCTUnwrap(jobs.creation(id))
        XCTAssertNil(creation.afterPath, "never saved a broken image")
        XCTAssertEqual(creation.status, .ready, "kept pending")
        XCTAssertTrue(CreationCard.awaitsDownload(creation, now: now))
        XCTAssertEqual(CreationCard.unsavedLine(creation, now: now), "Ready · connect to save · 3 days left")
    }

    // MARK: Expired

    func testExpiredResultShowsTheMessageWithoutRefund() async {
        let jobs = makeStore(ScriptedService([.failed(reason: .expired)]))
        let id = try? jobs.start(lookId: "night-flash", gender: .women, imageData: downloads.data)
        await wait { jobs.creation(id!)?.status == .failed }
        XCTAssertEqual(jobs.creation(id!)?.failure, .expired)
        XCTAssertEqual(FailureReason.expired.message, "This result expired after 3 days and can't be downloaded.")
        XCTAssertEqual(credits.balance, 11, "the result was made: no refund")
        XCTAssertEqual(FailureReason(backendCode: "expired"), .expired)
        XCTAssertEqual(LiveGenerationService.map(JobState(jobId: "j", status: "expired", errorCode: "expired")),
                       .failed(reason: .expired))
    }

    func testDaysLeftCountFromTheFinishTime() {
        let creation = Creation(jobId: "j", lookId: "l", lookName: "L", lookKind: .template, gender: .women, createdAt: now,
                                status: .ready, completedAt: now.addingTimeInterval(-26 * 3600))
        XCTAssertEqual(CreationCard.unsavedLine(creation, now: now), "Ready · connect to save · 2 days left")
        creation.completedAt = now.addingTimeInterval(-3.5 * 86_400)
        XCTAssertFalse(CreationCard.awaitsDownload(creation, now: now), "past 3 days: no card")
    }

    // MARK: API errors in the job flow

    func testTooManyActiveJobsWaitsUncharged() async {
        let service = ScriptedService([.queued], submitErrors: [BackendError.rateLimited(code: "too_many_active_jobs")])
        let jobs = makeStore(service)
        let id = try? jobs.start(lookId: "night-flash", gender: .women, imageData: downloads.data)
        await wait { jobs.creation(id!)?.isWaitingForSlot == true }
        XCTAssertEqual(jobs.creation(id!)?.status, .queued, "waits for a free slot instead of failing")
        XCTAssertNil(jobs.creation(id!)?.failure)
        let attempts = await service.submittedKeys.count
        XCTAssertEqual(attempts, 1, "no long retry")
        XCTAssertEqual(credits.balance, 12, "nothing charged while it waits")
    }

    func testOtherRateLimitsFailAtOnceWithAClearMessage() async {
        let service = ScriptedService([.queued], submitErrors: [BackendError.rateLimited(code: "rate_limited")])
        let jobs = makeStore(service)
        let id = try? jobs.start(lookId: "night-flash", gender: .women, imageData: downloads.data)
        await wait { jobs.creation(id!)?.status == .failed }
        XCTAssertEqual(jobs.creation(id!)?.failure, .busy)
        XCTAssertEqual(FailureReason.busy.message, "You have too many looks in progress. Try again in a moment.")
        XCTAssertEqual(credits.balance, 12, "refunded")
    }

    func testServerErrorsRetryForAMinuteThenStayPendingWithoutLosingTheJob() async throws {
        let errors = Array(repeating: BackendError.server(status: 503, code: "unavailable") as Error, count: 10)
        let service = ScriptedService([.queued], submitErrors: errors)
        let jobs = makeStore(service)
        jobs.retryDelay = { [unowned self] _ in now += 20; return 0.01 }   // each wait moves the clock 20 s
        let id = try jobs.start(lookId: "night-flash", gender: .women, imageData: downloads.data)
        await wait { jobs.creation(id)?.stage == JobStore.pausedStage }
        let creation = try XCTUnwrap(jobs.creation(id))
        XCTAssertTrue(creation.isInProgress, "kept pending, not failed")
        XCTAssertEqual(credits.balance, 11, "not refunded: it may exist on the server")
        let keys = await service.submittedKeys
        XCTAssertTrue((3...5).contains(keys.count), "\(keys.count) attempts within the minute")
        XCTAssertEqual(Set(keys).count, 1, "always the same idempotency key")

        await service.setSubmitErrors([])
        await wait { jobs.pollTasks[id] == nil }
        jobs.resumePending()   // back online (launch / foreground)
        await wait { jobs.creation(id)?.jobId.isEmpty == false }
        let again = await service.submittedKeys
        XCTAssertEqual(Set(again).count, 1, "the same key again: never charged twice")
        XCTAssertEqual(credits.balance, 11)
    }

    func testPollingOutageForAMinuteKeepsTheJobPending() async throws {
        let service = ScriptedService([.queued])
        let errors = Array(repeating: BackendError.network as Error, count: 20)
        await service.setStatusErrors(errors)
        var store: JobStore?
        store = makeStore(service, pollInterval: { [unowned self] _ in now += 15; return 0.01 })
        let jobs = try XCTUnwrap(store)
        let id = try jobs.start(lookId: "night-flash", gender: .women, imageData: downloads.data)
        await wait { jobs.creation(id)?.stage == JobStore.pausedStage }
        let creation = try XCTUnwrap(jobs.creation(id))
        XCTAssertTrue(creation.isInProgress)
        XCTAssertFalse(creation.jobId.isEmpty, "the job exists: kept, picked up later")
        XCTAssertEqual(credits.balance, 11)
    }

    func testConsentRequiredResendsTheStoredConsentOnce() async throws {
        let service = ScriptedService([.queued], submitErrors: [BackendError.consentRequired])
        let jobs = makeStore(service)
        var resends = 0
        jobs.onConsentRequired = { resends += 1; return true }
        let id = try jobs.start(lookId: "night-flash", gender: .women, imageData: downloads.data)
        await wait { jobs.creation(id)?.jobId.isEmpty == false }
        XCTAssertEqual(resends, 1)
    }

    // MARK: Consent gate

    func testConsentGateAgreeNotNowWithdraw() async throws {
        let backend = FakeBackend()
        let consent = AIConsent(defaults: defaults, now: { [unowned self] in now })
        consent.backend = backend
        var ran = 0
        consent.whenGiven { ran += 1 }
        XCTAssertNotNil(consent.request, "the consent sheet shows")
        XCTAssertEqual(ran, 0, "nothing is sent before Agree")

        consent.notNow()
        XCTAssertNil(consent.request)
        XCTAssertEqual(ran, 0, "Not now: the AI action doesn't run")
        consent.whenGiven { ran += 1 }
        XCTAssertNotNil(consent.request, "asked again next time")

        consent.agree()
        XCTAssertEqual(ran, 1)
        XCTAssertTrue(consent.isGiven)
        XCTAssertEqual(defaults.integer(forKey: AIConsent.versionKey), AIConsent.currentVersion)
        XCTAssertEqual(consent.agreedAt, now)
        try await Task.sleep(for: .milliseconds(50))
        var calls = await backend.consentCalls
        XCTAssertEqual(calls, ["set:\(AIConsent.currentVersion)"], "sent to the server")
        consent.whenGiven { ran += 1 }
        XCTAssertEqual(ran, 2, "no sheet once agreed")
        XCTAssertNil(consent.request)

        consent.withdraw()
        XCTAssertFalse(consent.isGiven)
        XCTAssertNil(defaults.object(forKey: AIConsent.versionKey))
        try await Task.sleep(for: .milliseconds(50))
        calls = await backend.consentCalls
        XCTAssertEqual(calls.last, "withdraw")
        consent.whenGiven { ran += 1 }
        XCTAssertEqual(ran, 2)
        XCTAssertNotNil(consent.request, "asks again after withdrawing")
    }

    func testConsentIsAskedOnlyWithoutConsentForTheCurrentVersion() {
        let consent = AIConsent(defaults: defaults)
        consent.agree()
        var ran = 0
        for _ in 0..<5 { consent.whenGiven { ran += 1 } }
        XCTAssertEqual(ran, 5, "every AI action runs")
        XCTAssertNil(consent.request, "no sheet on any of them")
        XCTAssertTrue(AIConsent(defaults: defaults).isGiven, "a new launch reads the stored consent")

        defaults.set(AIConsent.currentVersion - 1, forKey: AIConsent.versionKey)   // stored text is older
        let bumped = AIConsent(defaults: defaults)
        XCTAssertFalse(bumped.isGiven, "a version bump asks again")
        bumped.whenGiven { ran += 1 }
        XCTAssertNotNil(bumped.request)
        XCTAssertEqual(ran, 5)
    }

    func testConsentPersistsAndSyncsToAServerWithoutIt() async throws {
        let first = AIConsent(defaults: defaults)
        first.agree()
        let reopened = AIConsent(defaults: defaults)
        XCTAssertTrue(reopened.isGiven, "stored on the phone")
        let backend = FakeBackend()
        reopened.backend = backend
        let me = try await backend.me()
        let sent = await reopened.sync(with: me)
        XCTAssertTrue(sent, "a new guest (or merged account) gets the stored consent")
        let again = await reopened.sync(with: try await backend.me())
        XCTAssertFalse(again, "already there")
    }
}
