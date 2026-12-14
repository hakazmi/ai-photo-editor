import Foundation
import Observation
import SwiftData
import UIKit

/// Starts generations and keeps them as `Creation`s (SwiftData + `CreationFiles`): polls the service until a job
/// finishes, estimates progress, downloads the result to after.jpg and applies the credit rule (1 credit when a job
/// starts, refunded if it fails). Polling lives here, not in a view, so jobs keep running when screens close.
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

    /// After this long without a result, an in-progress creation fails (and is refunded) at the next launch.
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
    @ObservationIgnored private let pollInterval: (TimeInterval) -> TimeInterval
    @ObservationIgnored var pollTasks: [UUID: Task<Void, Never>] = [:]
    @ObservationIgnored var pendingDeletes: [UUID: PendingDelete] = [:]
    @ObservationIgnored var undoWindow: Duration = .seconds(5)
    @ObservationIgnored private var processingSince: [UUID: Date] = [:]

    struct PendingDelete {
        let snapshot: CreationSnapshot
        let trashed: URL?
        let task: Task<Void, Never>
    }

    /// Every 2s for the first 30s, then every 4s.
    nonisolated static func defaultPollInterval(age: TimeInterval) -> TimeInterval {
        age < 30 ? 2 : 4
    }

    nonisolated static let urlDownload: Downloader = { url in
        try await URLSession.shared.data(from: url).0
    }

    init(container: ModelContainer, files: CreationFiles = .appDefault, credits: CreditStore, service: GenerationService,
         pollInterval: @escaping (TimeInterval) -> TimeInterval = JobStore.defaultPollInterval,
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
    /// creation and starts polling. `imageData` is the prepared upload (≤1536px JPEG, no metadata).
    @discardableResult
    func start(lookId: String, gender: LookGender, imageData: Data) throws -> UUID {
        let spent = try credits.spend(1)
        let id = UUID(), jobId = UUID()
        let look = CatalogStore.shared.look(id: lookId)
        let beforePath = try? files.write(imageData: imageData, id: id, name: CreationFiles.beforeName)
        let creation = Creation(id: id, jobId: jobId.uuidString, lookId: lookId, lookName: look?.title ?? lookId,
                                lookKind: look?.type ?? .template, gender: gender, createdAt: clock.now(), status: .queued,
                                stage: Self.queuedStage, progress: 0.02, beforePath: beforePath, creditsSpent: 1)
        creation.creditsFromDaily = spent.daily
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

    // MARK: Polling

    static let queuedStage = "In the queue"

    /// `submit`: the photo to upload for a new job; nil resumes a job started before a relaunch.
    func poll(_ creation: Creation, submit image: Data?) {
        let id = creation.id
        guard pollTasks[id] == nil, let jobId = UUID(uuidString: creation.jobId) else { return }
        let lookId = creation.lookId, gender = creation.gender, createdAt = creation.createdAt
        pollTasks[id] = Task { [weak self] in
            guard let self else { return }
            if let image {
                do {
                    try await service.start(jobId: jobId, lookId: lookId, gender: gender, image: image)
                } catch {
                    fail(id, .system)
                    return
                }
            } else {
                await service.resume(jobId: jobId, lookId: lookId, gender: gender, startedAt: createdAt)
            }
            while !Task.isCancelled {
                let age = clock.now().timeIntervalSince(createdAt)
                if age > Self.staleAfter {
                    fail(id, .system)
                    return
                }
                try? await Task.sleep(for: .seconds(pollInterval(age)))
                guard !Task.isCancelled else { return }
                guard let status = try? await service.status(jobId: jobId) else { continue }   // transient: keep polling
                switch status {
                case .queued: update(id, .queued, stage: Self.queuedStage, progress: 0.05)
                case .running: updateProcessing(id)
                case .done(let url):
                    await finishReady(id, resultURL: url)
                    return
                case .failed(let reason):
                    fail(id, reason)
                    return
                }
            }
        }
    }

    private func update(_ id: UUID, _ status: CreationStatus, stage: String, progress: Double) {
        guard let creation = creation(id), creation.isInProgress else { return }
        creation.status = status
        creation.stage = stage
        creation.progress = max(creation.progress, progress)
        save()
    }

    /// Estimated: eases towards 95% over the usual 10–30 seconds.
    private func updateProcessing(_ id: UUID) {
        let since = processingSince[id] ?? clock.now()
        processingSince[id] = since
        let t = clock.now().timeIntervalSince(since)
        let stage = t < 4 ? "Analyzing your photo" : t < 12 ? "Applying the look" : "Adding final touches"
        update(id, .processing, stage: stage, progress: 0.1 + 0.85 * (1 - exp(-t / 10)))
    }

    private func finishReady(_ id: UUID, resultURL: URL) async {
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
    }

    /// Fetches the result into after.jpg. On failure the creation stays ready with no after.jpg; the next launch
    /// retries while the result URL is valid.
    func downloadResult(_ id: UUID) async {
        guard let creation = creation(id), creation.afterPath == nil,
              let string = creation.resultURL, let url = URL(string: string) else { return }
        guard let data = try? await download(url) else { return }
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
    }

    func save() {
        try? context.save()
    }
}
