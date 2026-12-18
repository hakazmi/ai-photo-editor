import Foundation
import Observation
import SwiftData
import UIKit

/// Starts generations and keeps them as `Creation`s (SwiftData + `CreationFiles`): submits and polls the service
/// (`JobStore+Polling.swift`), estimates progress, downloads the result to after.jpg and shows the credit rule right
/// away (1 credit when a job starts, refunded if it fails); with the live backend the server's balance is reconciled
/// through `onJobFinished`. Polling lives here, not in a view, so jobs keep running when screens close.
/// Library work (delete / Undo, Clear all, launch clean-up and resume) is in `JobStore+Library.swift`.
@MainActor
@Observable
final class JobStore {
    /// Injectable time (tests move it).
    final class Clock {
        var now: () -> Date
        init(_ now: @escaping () -> Date = Date.init) { self.now = now }
    }

    typealias Downloader = @Sendable (URL) async throws -> Data

    /// After this long without a result, an in-progress creation fails (and is refunded locally).
    static let staleAfter: TimeInterval = 15 * 60
    /// The backend keeps a result this long (results/ lifecycle); downloads are retried until then.
    static var resultValidity: TimeInterval { TimeInterval(AppConfig.resultRetentionDays) * 86_400 }

    let files: CreationFiles
    let context: ModelContext
    /// Kept alive with the store (a context doesn't retain its container).
    @ObservationIgnored let container: ModelContainer
    let clock: Clock
    @ObservationIgnored let credits: CreditStore
    @ObservationIgnored let service: GenerationService
    @ObservationIgnored let download: Downloader
    /// Seconds until the next status check, by time since polling started; nil stops (the job stays pending and is
    /// picked up again on the next launch / return to the foreground).
    @ObservationIgnored let pollInterval: (TimeInterval) -> TimeInterval?
    /// Waits between submit attempts while offline (attempt number → seconds).
    @ObservationIgnored var retryDelay: (Int) -> TimeInterval = { min(30, 2 * pow(2, Double(min($0, 4)))) }
    @ObservationIgnored var pollTasks: [UUID: Task<Void, Never>] = [:]
    @ObservationIgnored var pendingDeletes: [UUID: PendingDelete] = [:]
    @ObservationIgnored var undoWindow: Duration = .seconds(5)
    @ObservationIgnored var processingSince: [UUID: Date] = [:]
    /// Called after a job finishes or fails (the live app reconciles credits with `/v1/me`).
    @ObservationIgnored var onJobFinished: (@MainActor () -> Void)?
    /// Set while signed in with Apple: Creations mirror the cloud history (`JobStore+Cloud.swift`); nil = guest,
    /// local-only history.
    @ObservationIgnored var cloud: BackendService?
    @ObservationIgnored var cloudSync: Task<Void, Never>?
    /// 403 `consent_required` on submit: re-sends the stored AI consent; true when it worked (then the submit retries).
    @ObservationIgnored var onConsentRequired: (@MainActor () async -> Bool)?
    /// Estimated progress of in-progress jobs, in memory only: saving it every 2–4 s re-ran the Creations @Query
    /// and re-rendered the whole list. SwiftData is written when the status or stage changes (a few times a job).
    var liveProgress: [UUID: Double] = [:]
    /// Result downloads running now (one per job at most); the Creations card shows "Saving…" for them.
    var downloading: Set<UUID> = []
    /// The last download round that failed (after its retries), per job; cleared when a new round starts.
    var downloadFailures: [UUID: DownloadFailure] = [:]
    /// Waits before the retries of one round (the first attempt is immediate); then launch / foreground recovery.
    @ObservationIgnored var downloadRetryDelays: [TimeInterval] = [2, 5, 15]
    @ObservationIgnored var sleep: @MainActor (TimeInterval) async -> Void = { try? await Task.sleep(for: .seconds($0)) }
    /// Whether the phone has a network path now (NWPathMonitor).
    @ObservationIgnored var isOnline: @MainActor () -> Bool = { NetworkMonitor.shared.isOnline }
    /// Each failed attempt, for the backend's count (status code / error type only).
    @ObservationIgnored var onDownloadFailed: (@MainActor (DownloadFailure.Reason) -> Void)?
    /// The waiting creation being submitted now (`JobStore+Queue.swift`); one at a time.
    @ObservationIgnored var promoting: UUID?
    /// A slot freed while `promoting` was in flight: submit the next waiting look once it's settled.
    @ObservationIgnored var promoteRequested = false
    /// Remembers job ids deleted on this phone, so undelivered recovery never brings them back.
    @ObservationIgnored let defaults: UserDefaults?

    /// The live estimate while the job runs, else the stored value.
    func progress(of creation: Creation) -> Double {
        max(creation.progress, liveProgress[creation.id] ?? 0)
    }

    struct PendingDelete {
        let snapshot: CreationSnapshot
        let trashed: URL?
        let task: Task<Void, Never>
    }

    /// How long one polling session lasts before the job is left pending.
    static let pollWindow: TimeInterval = 180

    /// Every 2s for the first 20s, then every 4s, up to 3 minutes (then nil: stop).
    nonisolated static func defaultPollInterval(age: TimeInterval) -> TimeInterval? {
        age < 20 ? 2 : age < pollWindow ? 4 : nil
    }

    /// GETs the result; a non-2xx answer is `DownloadError.http(status)`, transport errors stay `URLError`.
    nonisolated static let urlDownload: Downloader = downloader(session: .shared)

    nonisolated static func downloader(session: URLSession) -> Downloader {
        { url in
            let (data, response) = try await session.data(from: url)
            if let http = response as? HTTPURLResponse, !(200..<300).contains(http.statusCode) {
                throw DownloadError.http(status: http.statusCode)
            }
            return data
        }
    }

    init(container: ModelContainer, files: CreationFiles = .appDefault, credits: CreditStore, service: GenerationService,
         pollInterval: @escaping (TimeInterval) -> TimeInterval? = JobStore.defaultPollInterval,
         download: @escaping Downloader = JobStore.urlDownload, clock: Clock = Clock(),
         defaults: UserDefaults? = .standard) {
        self.defaults = defaults
        self.container = container
        context = container.mainContext
        self.files = files
        self.credits = credits
        self.service = service
        self.pollInterval = pollInterval
        self.download = download
        self.clock = clock
    }

    // MARK: Reading

    func creation(_ id: UUID) -> Creation? {
        var descriptor = FetchDescriptor<Creation>(predicate: #Predicate { $0.id == id })
        descriptor.fetchLimit = 1
        return try? context.fetch(descriptor).first
    }

    /// Newest first.
    var creations: [Creation] {
        (try? context.fetch(FetchDescriptor<Creation>(sortBy: [SortDescriptor(\.createdAt, order: .reverse)]))) ?? []
    }

    /// Creations tab badge: ready results not opened yet.
    var unseenCount: Int {
        let ready = CreationStatus.ready.rawValue
        return (try? context.fetchCount(FetchDescriptor<Creation>(predicate: #Predicate { $0.statusRaw == ready && !$0.seen }))) ?? 0
    }

    /// A stored image, decoded off the main thread (≤ `maxPixel`).
    nonisolated func loadImage(_ relative: String?, maxPixel: CGFloat) async -> UIImage? {
        guard let url = files.url(relative) else { return nil }
        return await Task.detached(priority: .userInitiated) { PhotoPreparation.loadImage(url: url, maxPixel: maxPixel) }.value
    }

    /// A small list thumbnail, from `ThumbnailCache` when it was decoded before.
    nonisolated func loadThumbnail(_ relative: String?, maxPixel: CGFloat) async -> UIImage? {
        guard let url = files.url(relative) else { return nil }
        return await ThumbnailCache.shared.load(url, maxPixel: maxPixel)
    }

    // MARK: Starting

    /// Saves before.jpg (the original stays on the phone for Regenerate / Try again; throws
    /// `GenerationError.photoNotSaved` and starts nothing if it can't), spends 1 credit (throws
    /// `CreditError.insufficient`), records a queued creation with a new idempotency key and submits it. While other
    /// looks wait for a free slot it joins the end of that queue instead (uncharged; `GenerationError.queueFull` when
    /// `maxWaiting` already wait). `imageData` is the prepared upload (≤2048px JPEG, no metadata).
    @discardableResult
    func start(lookId: String, gender: LookGender, imageData: Data) throws -> UUID {
        guard credits.canAfford else { throw CreditError.insufficient }   // nothing written
        let joinsQueue = waitingCount > 0
        if joinsQueue, waitingCount >= Self.maxWaiting { throw GenerationError.queueFull }
        let id = UUID()
        let look = CatalogStore.shared.look(id: lookId)
        // The prepared upload's exact bytes (no second encode).
        guard let beforePath = try? files.writeOriginal(imageData, id: id, base: "before") else {
            files.removeFolder(id)
            throw GenerationError.photoNotSaved
        }
        let spent: CreditSpend
        do {
            spent = try credits.spend(1)
        } catch {
            files.removeFolder(id)
            throw error
        }
        let creation = Creation(id: id, jobId: "", lookId: lookId, lookName: look?.title(for: gender) ?? lookId,
                                lookKind: look?.type ?? .template, gender: gender, createdAt: clock.now(), status: .queued,
                                stage: Self.queuedStage, progress: 0.02, beforePath: beforePath, creditsSpent: 1)
        creation.creditsFromDaily = spent.daily
        creation.idempotencyKey = UUID().uuidString
        context.insert(creation)
        save()
        if joinsQueue {
            _ = park(id)   // the slots are taken: wait behind the others, credit given back until it's submitted
        } else {
            poll(creation, submit: imageData)
        }
        return id
    }

    /// A new creation with the same look and before photo (1 credit): Regenerate on Result, Retry on a failed card.
    func regenerate(_ id: UUID) throws -> UUID? {
        guard let creation = creation(id), let url = files.url(creation.beforePath),
              let data = try? Data(contentsOf: url) else { return nil }
        return try start(lookId: creation.lookId, gender: creation.gender, imageData: data)
    }

    func markSeen(_ id: UUID) {
        guard let creation = creation(id), creation.status == .ready, !creation.seen else { return }
        creation.seen = true
        save()
    }

    /// Saved to Photos (from Result or a Ready card): also counts as seen, so a Ready card moves to History
    /// and the badge drops.
    func markSaved(_ id: UUID) {
        guard let creation = creation(id) else { return }
        creation.savedToPhotos = true
        if creation.status == .ready { creation.seen = true }
        save()
    }

    // MARK: Finishing

    func finishReady(_ id: UUID, resultURL: URL) async {
        pollTasks[id] = nil
        processingSince[id] = nil
        liveProgress[id] = nil
        guard let creation = creation(id) else { return }
        creation.status = .ready
        creation.stage = "Ready"
        creation.progress = 1
        creation.completedAt = clock.now()
        creation.resultURL = resultURL.absoluteString
        creation.seen = false
        save()
        promoteWaiting()   // a slot is free on the server
        await downloadResult(id)
        onJobFinished?()
        if let cloud { scheduleCloudSync(cloud) }   // the server added it to the cloud history: link it (no duplicate)
    }

    func fail(_ id: UUID, _ reason: FailureReason) {
        pollTasks[id] = nil
        processingSince[id] = nil
        liveProgress[id] = nil
        guard let creation = creation(id), creation.status != .failed else { return }
        let wasRunning = !creation.jobId.isEmpty
        creation.isWaitingForSlot = false
        creation.status = .failed
        creation.failureReason = reason.rawValue
        creation.stage = "Failed"
        creation.completedAt = clock.now()
        if reason.refundsCredit {
            let fromDaily = min(creation.creditsFromDaily, creation.creditsSpent)
            credits.refund(CreditSpend(daily: fromDaily, purchased: creation.creditsSpent - fromDaily))
            creation.creditsSpent = 0
            creation.creditsFromDaily = 0
        }
        save()
        if wasRunning { promoteWaiting() }   // it held a slot on the server
        onJobFinished?()
    }

    func save() {
        try? context.save()
    }
}
