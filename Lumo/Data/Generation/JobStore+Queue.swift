import Foundation
import SwiftData

/// The local queue for looks beyond the server's running limit (`MaxActiveJobsPerUser`, 3 on staging).
/// A 429 `too_many_active_jobs` (or a new look while others already wait) parks the creation: status `.queued`,
/// `isWaitingForSlot`, no job id, the optimistic credit given back ("Waiting… starts when one finishes"). When a
/// running look finishes (done or failed), and on launch / foreground, the OLDEST waiting one is charged again and
/// submitted with its same idempotency key, one at a time (a slot freed meanwhile is remembered); after it's
/// accepted the next is tried only while fewer than `assumedSlots` run (another 429 parks it again, keeping its place). At most `maxWaiting` wait; the queue lives in SwiftData, so it survives restarts.
extension JobStore {
    static let waitingStage = "Waiting for a free slot"
    /// The server's error code when all running slots are taken.
    static let slotsFullCode = "too_many_active_jobs"
    static let maxWaiting = 10
    /// The server's usual running limit: launch / foreground submit a waiting look only below it (a guess; a 429
    /// just parks it again).
    static let assumedSlots = 3

    /// Waiting creations, oldest first (the submit order).
    var waitingCreations: [Creation] {
        let descriptor = FetchDescriptor<Creation>(predicate: #Predicate { $0.isWaitingForSlot },
                                                   sortBy: [SortDescriptor(\.createdAt)])
        return (try? context.fetch(descriptor)) ?? []
    }

    var waitingCount: Int {
        (try? context.fetchCount(FetchDescriptor<Creation>(predicate: #Predicate { $0.isWaitingForSlot }))) ?? 0
    }

    /// Looks submitted to the server and still running there.
    var runningCount: Int {
        creations.filter { $0.isInProgress && !$0.isWaitingForSlot && !$0.jobId.isEmpty }.count
    }

    /// Parks a not-yet-submitted creation until a slot is free and gives its credit back. False (nothing changed) when
    /// `maxWaiting` others already wait.
    @discardableResult
    func park(_ id: UUID) -> Bool {
        guard let creation = creation(id), creation.isInProgress, creation.jobId.isEmpty else { return false }
        if !creation.isWaitingForSlot, waitingCount >= Self.maxWaiting { return false }
        if creation.creditsSpent > 0 {
            let fromDaily = min(creation.creditsFromDaily, creation.creditsSpent)
            credits.refund(CreditSpend(daily: fromDaily, purchased: creation.creditsSpent - fromDaily))
            creation.creditsSpent = 0
            creation.creditsFromDaily = 0
        }
        creation.isWaitingForSlot = true
        creation.status = .queued
        creation.stage = Self.waitingStage
        creation.progress = 0
        liveProgress[id] = nil
        save()
        return true
    }

    /// Submits the oldest waiting creation (one at a time): charges 1 credit again and polls it with its same key.
    /// No credit left → it fails as `.noCredits` (the others keep waiting).
    func promoteWaiting() {
        guard promoting == nil else {
            promoteRequested = true   // a slot freed meanwhile: handled when the one in flight settles
            return
        }
        guard let next = waitingCreations.first else { return }
        let spent: CreditSpend
        do {
            spent = try credits.spend(1)
        } catch {
            fail(next.id, .noCredits)
            return
        }
        next.isWaitingForSlot = false
        next.creditsSpent = 1
        next.creditsFromDaily = spent.daily
        next.stage = Self.queuedStage
        next.progress = 0.02
        next.submitStartedAt = clock.now()
        save()
        promoting = next.id
        poll(next)
    }

    /// After a promoted look settled: the next one if a slot freed meanwhile or the usual slots aren't all busy.
    func promoteNextAfterPromotion() {
        let requested = promoteRequested
        promoteRequested = false
        if requested { promoteWaiting() } else { promoteWaitingIfSlotFree() }
    }

    /// Launch / foreground: submit the oldest waiting look unless every usual slot is busy.
    func promoteWaitingIfSlotFree() {
        guard runningCount < Self.assumedSlots else { return }
        promoteWaiting()
    }

    /// Cancels a waiting look: the record and its files go; nothing was charged.
    func cancelWaiting(_ id: UUID) {
        guard let creation = creation(id), creation.isWaitingForSlot else { return }
        pollTasks[id]?.cancel()
        pollTasks[id] = nil
        files.removeFolder(id)
        context.delete(creation)
        save()
    }
}
