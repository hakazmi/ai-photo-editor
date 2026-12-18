import Foundation

/// Submitting and polling: one task per in-progress creation.
/// 1. Not submitted yet (`jobId` empty): upload + create the job with the creation's idempotency key. Offline, a 5xx
///    or a 401 that couldn't be fixed retries with backoff and the SAME key for up to `retryWindow` (60 s); then the
///    creation stays pending ("Can't connect") and `resumePending()` (launch, foreground) tries again: the server
///    returns the job it may already have made, never charging twice. 402 fails as `.noCredits`; 429
///    `too_many_active_jobs` parks it until a slot is free (`JobStore+Queue.swift`), other 429s fail as `.busy`;
///    403 `consent_required` re-sends the stored consent once.
/// 2. Poll the job (2s for 20s, then 4s, up to 3 minutes). Failed checks keep polling for up to 60 s, then the
///    creation stays pending; when the window ends it stays pending too. Undelivered recovery also picks it up.
extension JobStore {
    static let queuedStage = "In the queue"
    /// Retrying after a network error / 5xx (the Generating screen says "Waiting for connection…").
    static let offlineStage = "Waiting for connection"
    /// Gave up retrying for now: still pending, picked up again on launch / foreground.
    static let pausedStage = "Can't connect"
    /// How long transient errors are retried before the creation is left pending.
    static let retryWindow: TimeInterval = 60

    /// `image`: the prepared photo for a job not submitted yet (nil reads before.jpg).
    func poll(_ creation: Creation, submit image: Data? = nil) {
        let id = creation.id
        guard pollTasks[id] == nil, creation.isInProgress, !creation.isWaitingForSlot else { return }
        pollTasks[id] = Task { [weak self] in
            await self?.run(id, image: image)
            self?.pollTasks[id] = nil
        }
    }

    /// Starts polling every in-progress creation that has no task (launch, return to the foreground). Jobs never
    /// submitted that are older than `staleAfter` fail (and are refunded). Waiting ones stay waiting; the oldest is
    /// submitted when a slot looks free.
    func resumePending() {
        let now = clock.now()
        for creation in creations where creation.isInProgress && !creation.isWaitingForSlot && pollTasks[creation.id] == nil {
            if creation.jobId.isEmpty, now.timeIntervalSince(submitStart(creation)) > Self.staleAfter {
                fail(creation.id, .system)
            } else {
                poll(creation)
            }
        }
        promoteWaitingIfSlotFree()
    }

    /// Where the stale timeouts count from: the current submission's start (a waiting look's promotion), else creation.
    func submitStart(_ creation: Creation) -> Date { creation.submitStartedAt ?? creation.createdAt }

    private func run(_ id: UUID, image: Data?) async {
        guard let creation = creation(id) else { return }
        var jobId = creation.jobId
        if jobId.isEmpty {
            let promoted = promoting == id
            guard let submitted = await submit(id, image: image) else {
                if promoting == id {
                    promoting = nil
                    // Parked again (server full): an earlier request is stale. Failed for another reason: go on.
                    if self.creation(id)?.isWaitingForSlot == true { promoteRequested = false } else { promoteNextAfterPromotion() }
                }
                return
            }
            jobId = submitted
            if promoted {
                promoting = nil
                promoteNextAfterPromotion()
            }
        } else {
            await service.resume(jobId: jobId, lookId: creation.lookId, gender: creation.gender, startedAt: creation.createdAt)
        }
        await pollJob(id, jobId: jobId)
    }

    /// Returns the job id, or nil when the creation failed, was left pending, or the task was cancelled.
    /// Every attempt uploads the photo again (a new `/v1/uploads` + PUT); an old input key is never reused.
    private func submit(_ id: UUID, image: Data?) async -> String? {
        var attempt = 0
        var failingSince: Date?
        var resentConsent = false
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
                case .rateLimited(let code) where code == Self.slotsFullCode:
                    if !park(id) { fail(id, .busy) }   // waits (uncharged) for a free slot, unless the queue is full
                    return nil
                case .rateLimited: fail(id, .busy); return nil
                case .consentRequired:
                    // The server lost the consent (e.g. a new guest after sign-out): send the stored one once.
                    if !resentConsent, let resend = onConsentRequired, await resend() {
                        resentConsent = true
                        continue
                    }
                    fail(id, .system)
                    return nil
                case let other where other.isTransient:
                    let now = clock.now()
                    if now.timeIntervalSince(submitStart(creation)) > Self.staleAfter {
                        fail(id, .system)
                        return nil
                    }
                    let since = failingSince ?? now
                    failingSince = since
                    if now.timeIntervalSince(since) >= Self.retryWindow {
                        update(id, .queued, stage: Self.pausedStage, progress: 0.02)   // pending, nothing lost
                        return nil
                    }
                    update(id, .queued, stage: Self.offlineStage, progress: 0.02)
                    attempt += 1
                    let left = Self.retryWindow - now.timeIntervalSince(since)
                    try? await Task.sleep(for: .seconds(min(retryDelay(attempt), max(left, 0))))
                default: fail(id, .system); return nil
                }
            }
        }
        return nil
    }

    private func pollJob(_ id: UUID, jobId: String) async {
        let started = clock.now()
        var failingSince: Date?
        while !Task.isCancelled {
            let age = clock.now().timeIntervalSince(started)
            guard let interval = pollInterval(age) else {
                // Window over: stays pending; a stale one (the server sweeps jobs long before this) fails.
                if let creation = creation(id), clock.now().timeIntervalSince(submitStart(creation)) > Self.staleAfter {
                    fail(id, .system)
                }
                return
            }
            try? await Task.sleep(for: .seconds(interval))
            guard !Task.isCancelled else { return }
            let status: JobStatus
            do {
                status = try await service.status(jobId: jobId)
                failingSince = nil
            } catch BackendError.notFound, GenerationError.unknownJob {
                fail(id, .system)
                return
            } catch {
                // Network / 5xx: keep polling for up to a minute, then leave it pending (resumed later).
                let now = clock.now()
                let since = failingSince ?? now
                failingSince = since
                if now.timeIntervalSince(since) >= Self.retryWindow, let creation = creation(id) {
                    update(id, creation.status, stage: Self.pausedStage, progress: creation.progress)
                    return
                }
                continue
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
        let best = max(self.progress(of: creation), progress)
        guard creation.status != status || creation.stage != stage else {
            // Only the estimate moved: memory only, so the Creations list isn't refetched.
            if liveProgress[id] != best { liveProgress[id] = best }
            return
        }
        liveProgress[id] = nil
        creation.status = status
        creation.stage = stage
        creation.progress = best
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
