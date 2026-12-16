import Foundation
import SwiftData

/// Creations library: delete with Undo, Clear all, and launch maintenance (clean-up, resume, retries).
extension JobStore {
    // MARK: Delete / Undo

    /// Deletes a ready or history creation; its folder waits in the trash until the Undo window ends.
    /// In-progress creations can't be deleted (returns false).
    @discardableResult
    func delete(_ id: UUID) -> Bool {
        guard let creation = creation(id), !creation.isInProgress else { return false }
        let snapshot = CreationSnapshot(creation)
        let trashed = files.moveToTrash(id)
        context.delete(creation)
        save()
        pendingDeletes[id]?.task.cancel()
        let window = undoWindow
        let task = Task { [weak self] in
            try? await Task.sleep(for: window)
            guard !Task.isCancelled else { return }
            self?.finalizeDelete(id)
        }
        pendingDeletes[id] = PendingDelete(snapshot: snapshot, trashed: trashed, task: task)
        return true
    }

    /// Brings back the record and its files (within the Undo window).
    func undoDelete(_ id: UUID) {
        guard let pending = pendingDeletes.removeValue(forKey: id) else { return }
        pending.task.cancel()
        if let trashed = pending.trashed { files.restoreFromTrash(trashed, id: id) }
        context.insert(pending.snapshot.makeCreation())
        save()
    }

    /// The Undo window ended: the files go for good.
    func finalizeDelete(_ id: UUID) {
        guard let pending = pendingDeletes.removeValue(forKey: id) else { return }
        if let trashed = pending.trashed { try? FileManager.default.removeItem(at: trashed) }
        if let cloudId = pending.snapshot.cloudId { deleteFromCloud([cloudId]) }
    }

    /// Removes every ready and history creation with its files (no Undo); in-progress ones stay.
    func clearAll() {
        let cleared = creations.filter { !$0.isInProgress }
        for creation in cleared {
            files.removeFolder(creation.id)
            context.delete(creation)
        }
        save()
        deleteRemote(cleared.map(\.jobId))
        deleteFromCloud(cleared.compactMap(\.cloudId))
    }

    /// Asks the backend to delete stored results of these jobs (best effort, in the background).
    func deleteRemote(_ jobIds: [String]) {
        let ids = jobIds.filter { !$0.isEmpty }
        guard !ids.isEmpty else { return }
        let service = service
        Task { try? await service.deleteRemoteResults(jobIds: ids) }
    }

    // MARK: Launch

    /// Run once per launch: tidy files and records, resume pending jobs (submit or poll), retry missing downloads.
    func resumeAfterLaunch() {
        cleanUp()
        resumePending()
        let now = clock.now()
        for creation in creations {
            if creation.status == .ready, creation.afterPath == nil, creation.resultURL != nil,
                      let completed = creation.completedAt, now.timeIntervalSince(completed) < Self.resultValidity {
                let id = creation.id
                Task { await downloadResult(id) }
            }
        }
    }

    /// Deletes folders with no record and leftovers in the trash; clears paths of missing files. A finished
    /// creation with no files left stays as history (look name + date), unless it has no name either.
    func cleanUp() {
        files.emptyTrash()
        let all = creations
        let known = Set(all.map(\.id))
        for id in files.folderIDs() where !known.contains(id) { files.removeFolder(id) }
        for creation in all {
            if creation.beforePath != nil, !files.exists(creation.beforePath) { creation.beforePath = nil }
            if creation.afterPath != nil, !files.exists(creation.afterPath) { creation.afterPath = nil }
            if !creation.isInProgress, creation.beforePath == nil, creation.afterPath == nil,
               creation.lookName.trimmingCharacters(in: .whitespaces).isEmpty {
                files.removeFolder(creation.id)
                context.delete(creation)
            }
        }
        save()
    }

    /// Deletes everything (DEBUG `-resetCreations` / `-seedCreations`).
    /// Delete my data: every creation (in progress too), its files and its stored online result.
    /// `remote: false` after Delete account (the server already deleted everything).
    func removeEverything(remote: Bool = true) {
        for task in pollTasks.values { task.cancel() }
        pollTasks.removeAll()
        cloudSync?.cancel()
        cloudSync = nil
        if remote {
            deleteRemote(creations.map(\.jobId))
            deleteFromCloud(creations.compactMap(\.cloudId))
        }
        for creation in creations { context.delete(creation) }
        save()
        files.removeAll()
    }

    #if DEBUG
    /// Adds a creation directly (seeds, flow screenshots): no credits, no polling until `resumeAfterLaunch`.
    @discardableResult
    func insertForDebug(lookId: String, gender: LookGender, status: CreationStatus, createdAt: Date? = nil,
                        before: Data?, after: Data?, seen: Bool = false, saved: Bool = false,
                        failure: FailureReason? = nil, stage: String = "", progress: Double = 0, lookName: String? = nil,
                        jobId: String = UUID().uuidString) -> UUID {
        let id = UUID()
        let look = CatalogStore.shared.look(id: lookId)
        let beforePath = before.flatMap { try? files.write(imageData: $0, id: id, name: CreationFiles.beforeName) }
        let afterPath = after.flatMap { try? files.write(imageData: $0, id: id, name: CreationFiles.afterName) }
        let created = createdAt ?? clock.now()
        let creation = Creation(id: id, jobId: jobId, lookId: lookId, lookName: lookName ?? look?.title ?? lookId,
                                lookKind: look?.type ?? .template, gender: gender, createdAt: created, status: status,
                                stage: stage, progress: status == .ready ? 1 : progress, beforePath: beforePath,
                                afterPath: afterPath, seen: seen, savedToPhotos: saved, creditsSpent: status == .failed ? 0 : 1,
                                failureReason: failure, completedAt: status.isInProgress ? nil : created.addingTimeInterval(20))
        context.insert(creation)
        save()
        return id
    }
    #endif
}
