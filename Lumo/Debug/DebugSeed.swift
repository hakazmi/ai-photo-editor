#if DEBUG
import SwiftData
import SwiftUI

/// Sets up creations and navigation for the flow `-screen` values (simulator screenshots, UI tests):
///
///     -screen confirmPhoto -look <id> -mockPhoto      Confirm Photo with the look's BEFORE sample
///     -screen generating   -look <id> -mockPhoto      a running mock job (spends 1 credit)
///     -screen result       -look <id> -mockPhoto      a finished creation
///     -screen failure      -look <id> -mockFail noFace
///     -screen creations    -mockPhoto                 one running and one ready creation
///     -screen creations    -seedCreations             every section and card state (wipes the store first)
///     -resetCreations                                 start with no creations (any screen)
///     -screen creations    -seedUnsaved               wipes, then one look being made + one finished but not saved
///                                                     ("Ready · connect to save · 2 days left")
///     -screen editor       [-look <id>] [-filter <id>]  the filter editor with a SampleLooks BEFORE photo
///     -screen resultEditor -look <id>                 a finished result with the editor pushed on top
@MainActor
enum DebugSeed {
    static func apply(router: AppRouter, jobs: JobStore, gender: LookGender) {
        if DebugLaunch.flag("resetCreations") || DebugLaunch.flag("seedCreations") || DebugLaunch.flag("seedUnsaved") {
            jobs.removeEverything()
        }
        if DebugLaunch.flag("seedCreations") { seedCreations(jobs, gender: gender) }
        if DebugLaunch.flag("seedUnsaved") { seedUnsaved(jobs, gender: gender) }
        guard let screen = DebugLaunch.screen else { return }
        let lookId = DebugLaunch.lookOrDefault

        switch screen {
        case .confirmPhoto:
            guard let photo = PhotoPreparation.sampleImage(lookId: lookId, gender: gender, side: .before) else { return }
            router.homePath = [.look(lookId, gender: gender), .confirm(lookId: lookId, gender: gender, photo: PickedPhoto(image: photo))]
        case .generating:
            guard let prepared = preparedSample(lookId, gender),
                  let id = try? jobs.start(lookId: lookId, gender: gender, imageData: prepared.data)
            else { return }
            router.homePath = [.look(lookId, gender: gender), .job(id)]
        case .editor:
            if let photo = FiltersView.samplePhoto() { router.filtersPath = [.editor(photo)] }
        case .result, .failure, .resultEditor:
            guard let prepared = preparedSample(lookId, gender) else { return }
            let id: UUID
            if screen == .failure {
                id = jobs.insertForDebug(lookId: lookId, gender: gender, status: .failed, before: prepared.data, after: nil,
                                         failure: DebugLaunch.mockFail ?? .noFace)
            } else {
                id = jobs.insertForDebug(lookId: lookId, gender: gender, status: .ready, before: prepared.data,
                                         after: afterData(lookId, gender))
            }
            router.homePath = [.look(lookId, gender: gender), .job(id)]
            if screen == .resultEditor, let url = jobs.files.url(jobs.creation(id)?.afterPath), let photo = FilterPhoto(url: url) {
                router.homePath.append(.editor(photo))
            }
        case .creations where DebugLaunch.mockPhoto && !DebugLaunch.flag("seedCreations"):
            let doneLook = "golden-hour"
            if let prepared = preparedSample(doneLook, gender) {
                jobs.insertForDebug(lookId: doneLook, gender: gender, status: .ready, before: prepared.data,
                                    after: afterData(doneLook, gender))
            }
            if let prepared = preparedSample(lookId, gender) {
                _ = try? jobs.start(lookId: lookId, gender: gender, imageData: prepared.data)
            }
        default:
            break
        }
    }

    /// 1 processing, 2 ready (unseen), 6 history: 3 with a result (1 saved), 1 before-only, 1 history-only, 1 failed.
    private static func seedCreations(_ jobs: JobStore, gender: LookGender) {
        let looks = CatalogStore.shared.looks.filter { $0.isAvailable(for: gender) }
        guard looks.count >= 9 else { return }
        let now = Date()
        func add(_ index: Int, _ status: CreationStatus, minutesAgo: Double, after: Bool = true, before: Bool = true,
                 seen: Bool = true, saved: Bool = false, failure: FailureReason? = nil, stage: String = "", progress: Double = 0) {
            let look = looks[index]
            let prepared = before ? preparedSample(look.id, gender) : nil
            jobs.insertForDebug(lookId: look.id, gender: gender, status: status, createdAt: now.addingTimeInterval(-minutesAgo * 60),
                                before: prepared?.data, after: after ? afterData(look.id, gender) : nil, seen: seen,
                                saved: saved, failure: failure, stage: stage, progress: progress)
        }
        add(0, .processing, minutesAgo: 0.2, after: false, stage: "Applying the look", progress: 0.55)
        add(1, .ready, minutesAgo: 3, seen: false)
        add(2, .ready, minutesAgo: 40, seen: false)
        add(3, .ready, minutesAgo: 60 * 2, saved: true)
        add(4, .failed, minutesAgo: 60 * 5, after: false, failure: .system)
        add(5, .ready, minutesAgo: 60 * 26, after: false)   // before only: result not downloaded yet ("connect to save")
        add(6, .ready, minutesAgo: 60 * 50)
        add(7, .ready, minutesAgo: 60 * 24 * 3, after: false, before: false)   // history only
        add(8, .ready, minutesAgo: 60 * 24 * 12, saved: true)
    }

    /// The two notice cards: "Making your look…" and "Ready · connect to save · 2 days left" (finished 26 h ago).
    private static func seedUnsaved(_ jobs: JobStore, gender: LookGender) {
        let looks = CatalogStore.shared.looks.filter { $0.isAvailable(for: gender) }
        guard looks.count >= 2 else { return }
        let now = Date()
        jobs.insertForDebug(lookId: looks[0].id, gender: gender, status: .processing, createdAt: now.addingTimeInterval(-10),
                            before: preparedSample(looks[0].id, gender)?.data, after: nil, stage: "Applying the look",
                            progress: 0.55)
        jobs.insertForDebug(lookId: looks[1].id, gender: gender, status: .ready, createdAt: now.addingTimeInterval(-26 * 3600),
                            before: preparedSample(looks[1].id, gender)?.data, after: nil, seen: false)
    }

    private static func preparedSample(_ lookId: String, _ gender: LookGender) -> PreparedPhoto? {
        PhotoPreparation.sampleImage(lookId: lookId, gender: gender, side: .before).flatMap(PhotoPreparation.prepare)
    }

    private static func afterData(_ lookId: String, _ gender: LookGender) -> Data? {
        MockGenerationService.bundledAfterURL(lookId: lookId, gender: gender).flatMap { try? Data(contentsOf: $0) }
    }
}

/// Environment objects for SwiftUI previews of flow screens.
extension View {
    func previewStores(credits: Int = 12) -> some View {
        let creditStore = CreditStore(defaults: nil, purchased: credits)
        let container = CreationStore.makeContainer(inMemory: true)
        let files = CreationFiles(root: FileManager.default.temporaryDirectory.appendingPathComponent("PreviewCreations"))
        return environment(AppRouter())
            .environment(creditStore)
            .environment(BackendSession(mockWith: creditStore))
            .environment(AIConsent(defaults: nil))
            .environment(PurchaseStore(service: MockPurchaseService(defaults: UserDefaults(suiteName: "preview")!), credits: creditStore, defaults: nil))
            .environment(JobStore(container: container, files: files, credits: creditStore, service: MockGenerationService()))
            .modelContainer(container)
    }
}
#endif
