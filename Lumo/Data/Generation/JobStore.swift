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
    /// The backend keeps a result this long; downloads are retried until then.
    static let resultValidity: TimeInterval = 24 * 3600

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

    nonisolated static let urlDownload: Downloader = { url in
        try await URLSession.shared.data(from: url).0
    }

    init(container: ModelContainer, files: CreationFiles = .appDefault, credits: CreditStore, service: GenerationService,
         pollInterval: @escaping (TimeInterval) -> TimeInterval? = JobStore.defaultPollInterval,
         download: @escaping Downloader = JobStore.urlDownload, clock: Clock = Clock()) {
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

    // MARK: Starting

    /// Spends 1 credit (throws `CreditError.insufficient` and creates nothing), saves before.jpg, records a queued
    /// creation with a new idempotency key and submits it. `imageData` is the prepared upload (≤2048px JPEG, no
    /// metadata).
    @discardableResult
    func start(lookId: String, gender: LookGender, imageData: Data) throws -> UUID {
        let spent = try credits.spend(1)
        let id = UUID()
        let look = CatalogStore.shared.look(id: lookId)
        let beforePath = try? files.write(imageData: imageData, id: id, name: CreationFiles.beforeName)
        let creation = Creation(id: id, jobId: "", lookId: lookId, lookName: look?.title ?? lookId,
                                lookKind: look?.type ?? .template, gender: gender, createdAt: clock.now(), status: .queued,
                                stage: Self.queuedStage, progress: 0.02, beforePath: beforePath, creditsSpent: 1)
        creation.creditsFromDaily = spent.daily
        creation.idempotencyKey = UUID().uuidString
        context.insert(creation)
        save()
        poll(creation, submit: imageData)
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
        guard let creation = creation(id) else { return }
        creation.status = .ready
        creation.stage = "Ready"
        creation.progress = 1
        creation.completedAt = clock.now()
        creation.resultURL = resultURL.absoluteString
        creation.seen = false
        save()
        await downloadResult(id)
        onJobFinished?()
        if let cloud { scheduleCloudSync(cloud) }   // the server added it to the cloud history: link it (no duplicate)
    }

    /// Fetches the result into after.jpg. A failed download asks the job for a fresh result URL (signed URLs
    /// expire) and tries once more; after that the creation stays ready with no after.jpg and the next launch retries
    /// while the result is valid.
    func downloadResult(_ id: UUID) async {
        guard let creation = creation(id), creation.afterPath == nil,
              let string = creation.resultURL, let url = URL(string: string) else { return }
        let jobId = creation.jobId
        var data = try? await download(url)
        if data == nil, !jobId.isEmpty, case .done(let fresh)? = try? await service.status(jobId: jobId), fresh != url {
            self.creation(id)?.resultURL = fresh.absoluteString
            data = try? await download(fresh)
        }
        guard let data else { return }
        let files = files
        let path = await Task.detached(priority: .utility) {
            try? files.write(imageData: data, id: id, name: CreationFiles.afterName)
        }.value
        guard let path, let creation = self.creation(id) else { return }
        creation.afterPath = path
        save()
    }

    func fail(_ id: UUID, _ reason: FailureReason) {
        pollTasks[id] = nil
        processingSince[id] = nil
        guard let creation = creation(id), creation.status != .failed else { return }
        creation.status = .failed
        creation.failureReason = reason.rawValue
        creation.stage = "Failed"
        creation.completedAt = clock.now()
        let fromDaily = min(creation.creditsFromDaily, creation.creditsSpent)
        credits.refund(CreditSpend(daily: fromDaily, purchased: creation.creditsSpent - fromDaily))
        creation.creditsSpent = 0
        creation.creditsFromDaily = 0
        save()
        onJobFinished?()
    }

    func save() {
        try? context.save()
    }
}
