import Foundation

/// Undelivered recovery: `GET /v1/jobs/undelivered` lists finished jobs of the last 3 days whose result is still on
/// the server. On launch and on returning to the foreground the app downloads the ones it doesn't have (matched by
/// job id): after a reinstall, on a new phone after Apple sign-in, or after the app was killed. Downloading never
/// deletes anything on the server. Jobs deleted on this phone are remembered (`dismissedJobIds`) and never come back.
extension JobStore {
    static let dismissedKey = "creations.dismissedJobIds"
    /// Longer than the server keeps results, so a dismissed job can't reappear.
    static let dismissedFor: TimeInterval = 4 * 86_400

    func recoverUndelivered() async {
        guard let jobs = try? await service.undelivered() else { return }   // offline: next time
        let dismissed = dismissedJobIds
        let deleting = Set(pendingDeletes.values.map(\.snapshot.jobId))
        for job in jobs where !dismissed.contains(job.jobId) && !deleting.contains(job.jobId) {
            if let local = creations.first(where: { $0.jobId == job.jobId }) {
                await deliver(job, to: local)
            } else {
                await insertRecovered(job)
            }
        }
    }

    private func deliver(_ job: UndeliveredJob, to local: Creation) async {
        guard local.afterPath == nil else { return }   // already on the phone
        let id = local.id
        if local.isInProgress {
            guard pollTasks[id] == nil else { return }   // polling will get it
            await finishReady(id, resultURL: job.resultURL)
        } else if local.status == .ready || local.failure == .system {
            // Ready without after.jpg, or failed here only because the phone gave up (the server made it).
            local.status = .ready
            local.failureReason = nil
            local.stage = "Ready"
            local.progress = 1
            local.completedAt = job.finishedAt ?? local.completedAt
            local.resultURL = job.resultURL.absoluteString
            save()
            await downloadResult(id)
        }
    }

    /// A result this phone has no record of (reinstall, new phone): a ready creation without a before photo.
    private func insertRecovered(_ job: UndeliveredJob) async {
        let look = CatalogStore.shared.look(id: job.lookId)
        let finished = job.finishedAt ?? clock.now()
        let creation = Creation(jobId: job.jobId, lookId: job.lookId, lookName: look?.title ?? job.lookId,
                                lookKind: look?.type ?? .template, gender: .women, createdAt: finished, status: .ready,
                                stage: "Ready", progress: 1, seen: false, creditsSpent: 1, completedAt: finished,
                                resultURL: job.resultURL.absoluteString)
        context.insert(creation)
        save()
        await downloadResult(creation.id)
    }

    // MARK: Dismissed job ids

    var dismissedJobIds: Set<String> {
        Set(dismissedEntries.keys)
    }

    private var dismissedEntries: [String: Double] {
        let now = clock.now().timeIntervalSince1970
        let stored = defaults?.dictionary(forKey: Self.dismissedKey) as? [String: Double] ?? [:]
        return stored.filter { now - $0.value < Self.dismissedFor }
    }

    func dismissJobs(_ jobIds: [String]) {
        let ids = jobIds.filter { !$0.isEmpty }
        guard !ids.isEmpty, let defaults else { return }
        var entries = dismissedEntries
        let now = clock.now().timeIntervalSince1970
        for id in ids { entries[id] = now }
        defaults.set(entries, forKey: Self.dismissedKey)
    }

    func undismissJob(_ jobId: String) {
        guard let defaults else { return }
        var entries = dismissedEntries
        entries[jobId] = nil
        defaults.set(entries, forKey: Self.dismissedKey)
    }
}
