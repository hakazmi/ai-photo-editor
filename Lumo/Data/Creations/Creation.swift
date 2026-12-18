import Foundation
import SwiftData

enum CreationStatus: String, Codable, CaseIterable, Sendable {
    case queued, processing, ready, failed

    var isInProgress: Bool { self == .queued || self == .processing }
}

/// One AI generation the user started, kept on this phone (SwiftData; files in `CreationFiles`).
/// Enums are stored as raw strings so predicates and migrations stay simple.
@Model
final class Creation {
    @Attribute(.unique) var id: UUID
    /// The backend's job id ("" until the job was submitted).
    var jobId: String
    var lookId: String
    /// Display name at creation time (the look may leave the catalog later).
    var lookName: String
    var lookKindRaw: String
    var genderRaw: String
    var createdAt: Date
    var completedAt: Date?
    var statusRaw: String
    /// Progress text ("Applying the look").
    var stage: String
    /// 0…1 (estimated while processing).
    var progress: Double
    /// Relative to the Creations folder ("<id>/before.jpg"); nil when missing.
    var beforePath: String?
    var afterPath: String?
    var seen: Bool
    var savedToPhotos: Bool
    /// Net credits spent (0 after a refund).
    var creditsSpent: Int
    /// The part of `creditsSpent` taken from the plan's daily credits (the rest was purchased); refunds go back there.
    var creditsFromDaily: Int = 0
    var failureReason: String?
    /// The backend's result URL; downloads are retried while it's valid (24h after completion).
    var resultURL: String?
    /// Made once per generation and sent with every submit attempt, so a retry never charges twice.
    var idempotencyKey: String = ""
    /// The server's creation id once it's in the signed-in user's cloud history (nil for guests / not uploaded).
    var cloudId: String?
    /// The server refused it for now (429 `too_many_active_jobs`): it waits on this phone, uncharged, until a running
    /// look finishes (`JobStore+Queue.swift`). Status stays `.queued`, `jobId` empty.
    var isWaitingForSlot: Bool = false
    /// When the current submission started (a waiting creation is submitted long after `createdAt`); the stale
    /// timeouts count from here. nil = `createdAt`.
    var submitStartedAt: Date?

    init(id: UUID = UUID(), jobId: String, lookId: String, lookName: String, lookKind: LookType, gender: LookGender,
         createdAt: Date, status: CreationStatus = .queued, stage: String = "", progress: Double = 0,
         beforePath: String? = nil, afterPath: String? = nil, seen: Bool = false, savedToPhotos: Bool = false,
         creditsSpent: Int = 0, failureReason: FailureReason? = nil, completedAt: Date? = nil, resultURL: String? = nil) {
        self.id = id
        self.jobId = jobId
        self.lookId = lookId
        self.lookName = lookName
        lookKindRaw = lookKind.rawValue
        genderRaw = gender.rawValue
        self.createdAt = createdAt
        self.completedAt = completedAt
        statusRaw = status.rawValue
        self.stage = stage
        self.progress = progress
        self.beforePath = beforePath
        self.afterPath = afterPath
        self.seen = seen
        self.savedToPhotos = savedToPhotos
        self.creditsSpent = creditsSpent
        self.failureReason = failureReason?.rawValue
        self.resultURL = resultURL
    }

    var status: CreationStatus {
        get { CreationStatus(rawValue: statusRaw) ?? .failed }
        set { statusRaw = newValue.rawValue }
    }

    var gender: LookGender { LookGender(rawValue: genderRaw) ?? .women }
    /// The title to show: the catalog's title for the gender saved with this creation (so a Men creation of
    /// "City Girl" shows "City Boy", a Women one keeps "City Girl"); the stored name when the look is gone.
    var displayName: String {
        CatalogStore.shared.look(id: lookId)?.title(for: gender) ?? lookName
    }
    var lookKind: LookType { LookType(rawValue: lookKindRaw) ?? .template }
    var failure: FailureReason? { failureReason.flatMap(FailureReason.init(rawValue:)) }
    var isInProgress: Bool { status.isInProgress }

    /// Where the Creations screen lists it.
    enum Section: String, CaseIterable {
        case inProgress, ready, history
    }

    var section: Section {
        if isInProgress { return .inProgress }
        return status == .ready && !seen ? .ready : .history
    }
}

/// A deleted creation's fields, kept until its Undo toast ends.
struct CreationSnapshot {
    let id: UUID, jobId: String, lookId: String, lookName: String, lookKind: LookType, gender: LookGender
    let createdAt: Date, completedAt: Date?, status: CreationStatus, stage: String, progress: Double
    let beforePath: String?, afterPath: String?, seen: Bool, savedToPhotos: Bool, creditsSpent: Int
    let failureReason: FailureReason?, resultURL: String?, cloudId: String?

    init(_ c: Creation) {
        id = c.id; jobId = c.jobId; lookId = c.lookId; lookName = c.lookName; lookKind = c.lookKind; gender = c.gender
        createdAt = c.createdAt; completedAt = c.completedAt; status = c.status; stage = c.stage; progress = c.progress
        beforePath = c.beforePath; afterPath = c.afterPath; seen = c.seen; savedToPhotos = c.savedToPhotos
        creditsSpent = c.creditsSpent; failureReason = c.failure; resultURL = c.resultURL; cloudId = c.cloudId
    }

    func makeCreation() -> Creation {
        let creation = Creation(id: id, jobId: jobId, lookId: lookId, lookName: lookName, lookKind: lookKind, gender: gender,
                 createdAt: createdAt, status: status, stage: stage, progress: progress, beforePath: beforePath,
                 afterPath: afterPath, seen: seen, savedToPhotos: savedToPhotos, creditsSpent: creditsSpent,
                 failureReason: failureReason, completedAt: completedAt, resultURL: resultURL)
        creation.cloudId = cloudId
        return creation
    }
}

enum CreationStore {
    /// The app's one container (on disk, no CloudKit). Falls back to memory rather than crash if the store can't open.
    static func makeContainer(inMemory: Bool = false) -> ModelContainer {
        let configuration = ModelConfiguration("Creations", isStoredInMemoryOnly: inMemory, cloudKitDatabase: .none)
        if let container = try? ModelContainer(for: Creation.self, configurations: configuration) { return container }
        return try! ModelContainer(for: Creation.self, configurations: ModelConfiguration(isStoredInMemoryOnly: true))
    }
}
