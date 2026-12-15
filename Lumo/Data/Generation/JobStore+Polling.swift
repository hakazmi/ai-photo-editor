import Foundation

/// Submitting and polling: one task per in-progress creation.
/// 1. Not submitted yet (`jobId` empty): upload + create the job with the creation's idempotency key. Offline or a
///    5xx waits and tries again with the SAME key (the server never charges twice); 402 fails as `.noCredits`.
/// 2. Poll the job (2s for 20s, then 4s, up to 3 minutes). Network errors keep polling; when the window ends the
///    creation stays pending and `resumePending()` (launch, foreground) starts a new window.
extension JobStore {
    static let queuedStage = "In the queue"
    static let offlineStage = "Waiting for connection"

    /// `image`: the prepared photo for a job not submitted yet (nil reads before.jpg).
    func poll(_ creation: Creation, submit image: Data? = nil) {
        let id = creation.id
        guard pollTasks[id] == nil, creation.isInProgress else { return }
        pollTasks[id] = Task { [weak self] in
            await self?.run(id, image: image)
            self?.pollTasks[id] = nil
        }
    }

    /// Starts polling every in-progress creation that has no task (launch, return to the foreground). Jobs never
    /// submitted that are older than `staleAfter` fail (and are refunded).
    func resumePending() {
        let now = clock.now()
        for creation in creations where creation.isInProgress && pollTasks[creation.id] == nil {
            if creation.jobId.isEmpty, now.timeIntervalSince(creation.createdAt) > Self.staleAfter {
                fail(creation.id, .system)
            } else {
                poll(creation)
            }
        }
    }

    private func run(_ id: UUID, image: Data?) async {
        guard let creation = creation(id) else { return }
        var jobId = creation.jobId
        if jobId.isEmpty {
            guard let submitted = await submit(id, image: image) else { return }
            jobId = submitted
        } else {
            await service.resume(jobId: jobId, lookId: creation.lookId, gender: creation.gender, startedAt: creation.createdAt)
        }
        await pollJob(id, jobId: jobId)
    }

    /// Returns the job id, or nil when the creation failed or the task was cancelled.
    private func submit(_ id: UUID, image: Data?) async -> String? {
        var attempt = 0
        while !Task.isCancelled {
            guard let creation = creation(id), creation.isInProgress else { return nil }
            if creation.idempotencyKey.isEmpty {   // made before keys existed
                creation.idempotencyKey = UUID().uuidString
                save()
            }
            guard let data = image ?? files.url(creation.beforePath).flatMap({ try? Data(contentsOf: $0) }) else {
                fail(id, .system)
                return nil
            }
            let job = JobSubmission(lookId: creation.lookId, gender: creation.gender, image: data,
                                    idempotencyKey: creation.idempotencyKey)
            do {
                let jobId = try await service.submit(job)
                guard let creation = self.creation(id) else { return nil }
                creation.jobId = jobId
                save()
                update(id, .queued, stage: Self.queuedStage, progress: 0.05)
                return jobId
            } catch {
                switch error as? BackendError ?? .network {
                case .insufficientCredits: fail(id, .noCredits); return nil
                case .blocked: fail(id, .unsafeContent); return nil
                case let other where other.isTransient:
                    if clock.now().timeIntervalSince(creation.createdAt) > Self.staleAfter {
                        fail(id, .system)
                        return nil
                    }
                    update(id, .queued, stage: Self.offlineStage, progress: 0.02)
                    attempt += 1
                    try? await Task.sleep(for: .seconds(retryDelay(attempt)))
                default: fail(id, .system); return nil
                }
            }
        }
        return nil
    }

    private func pollJob(_ id: UUID, jobId: String) async {
        let started = clock.now()
        while !Task.isCancelled {
            let age = clock.now().timeIntervalSince(started)
            guard let interval = pollInterval(age) else {
                // Window over: stays pending; a stale one (the server sweeps jobs long before this) fails.
                if let creation = creation(id), clock.now().timeIntervalSince(creation.createdAt) > Self.staleAfter {
                    fail(id, .system)
                }
                return
            }
            try? await Task.sleep(for: .seconds(interval))
            guard !Task.isCancelled else { return }
            let status: JobStatus
            do {
                status = try await service.status(jobId: jobId)
            } catch BackendError.notFound, GenerationError.unknownJob {
                fail(id, .system)
                return
            } catch {
                continue   // transient: keep polling
            }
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
            if let creation = creation(id), !creation.isInProgress { return }
        }
    }

    func update(_ id: UUID, _ status: CreationStatus, stage: String, progress: Double) {
        guard let creation = creation(id), creation.isInProgress else { return }
        creation.status = status
        creation.stage = stage
        creation.progress = max(creation.progress, progress)
        save()
    }

    /// Estimated: eases towards 95% over the usual 10–30 seconds.
    func updateProcessing(_ id: UUID) {
        let since = processingSince[id] ?? clock.now()
        processingSince[id] = since
        let t = clock.now().timeIntervalSince(since)
        let stage = t < 4 ? "Analyzing your photo" : t < 12 ? "Applying the look" : "Adding final touches"
        update(id, .processing, stage: stage, progress: 0.1 + 0.85 * (1 - exp(-t / 10)))
    }
}
