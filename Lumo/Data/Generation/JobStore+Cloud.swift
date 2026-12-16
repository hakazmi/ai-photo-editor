import Foundation
import SwiftData

/// Cloud history for signed-in users. SwiftData stays the store: it's the on-device cache of `GET /v1/creations`,
/// keyed by the server's creation id (`Creation.cloudId`). Presigned URLs are used right away and never stored.
extension JobStore {
    static let cloudPageSize = 50
    /// Safety stop for a runaway cursor (50 × 40 = 2000 creations).
    static let cloudMaxPages = 40

    /// Debounced sync in the background (after a result arrives, on foreground).
    func scheduleCloudSync(_ backend: BackendService) {
        cloudSync?.cancel()
        cloudSync = Task { [weak self] in try? await self?.syncCloud(backend) }
    }

    /// Mirrors the cloud history into the local cache:
    /// - each cloud creation matches a local one by cloud id, then job id (a result this phone made: the server added
    ///   it for us), then client id (one this phone imported); otherwise a new ready, seen record is cached;
    /// - local records whose cloud id is gone from the cloud are removed (deleted on another phone);
    /// - missing result images are downloaded from the fresh URLs.
    func syncCloud(_ backend: BackendService) async throws {
        var remote: [CloudCreation] = []
        var cursor: String?
        for _ in 0..<Self.cloudMaxPages {
            let page = try await backend.listCreations(cursor: cursor, limit: Self.cloudPageSize)
            remote += page.creations
            cursor = page.nextCursor
            if cursor == nil || page.creations.isEmpty { break }
        }
        try Task.checkCancellation()
        let deleting = Set(pendingDeletes.values.compactMap(\.snapshot.cloudId))
        var downloads: [(UUID, URL)] = []
        var local = creations
        for item in remote where !deleting.contains(item.id) {
            let creation = match(item, in: local) ?? insertCached(item, into: &local)
            creation.cloudId = item.id
            if creation.status != .ready { continue }
            if creation.afterPath == nil, let url = URL(string: item.url) { downloads.append((creation.id, url)) }
        }
        let ids = Set(remote.map(\.id))
        for creation in local where !creation.isInProgress {
            guard let cloudId = creation.cloudId, !ids.contains(cloudId) else { continue }
            files.removeFolder(creation.id)
            context.delete(creation)
        }
        save()
        for (id, url) in downloads { await cacheResult(id, from: url) }
    }

    /// Uploads this phone's finished creations that aren't in the cloud yet (after.jpg + look + date). Safe to repeat:
    /// the server keeps one creation per `client_id` (= the local id). Failures are skipped (the next sign-in retries).
    func importLocal(_ backend: BackendService) async {
        let pending = creations.filter { $0.status == .ready && $0.cloudId == nil && $0.afterPath != nil }
        for creation in pending {
            guard let url = files.url(creation.afterPath), let data = try? Data(contentsOf: url) else { continue }
            let id = creation.id, lookId = creation.lookId, createdAt = creation.createdAt
            do {
                let ticket = try await backend.createUpload(contentLength: data.count)
                try await backend.upload(data, to: ticket)
                let cloud = try await backend.importCreation(uploadKey: ticket.key, lookId: lookId, createdAt: createdAt,
                                                             clientId: id.uuidString.lowercased())
                self.creation(id)?.cloudId = cloud.id
                save()
            } catch {
                continue
            }
        }
    }

    /// Deletes these cloud creations on the server (best effort, in the background).
    func deleteFromCloud(_ cloudIds: [String]) {
        guard let cloud, !cloudIds.isEmpty else { return }
        Task { for id in cloudIds { try? await cloud.deleteCreation(id) } }
    }

    // MARK: Helpers

    private func match(_ item: CloudCreation, in local: [Creation]) -> Creation? {
        if let found = local.first(where: { $0.cloudId == item.id }) { return found }
        if let jobId = item.jobId, !jobId.isEmpty, let found = local.first(where: { $0.jobId == jobId }) { return found }
        if let client = item.clientId?.lowercased(),
           let found = local.first(where: { $0.id.uuidString.lowercased() == client }) { return found }
        return nil
    }

    private func insertCached(_ item: CloudCreation, into local: inout [Creation]) -> Creation {
        let look = CatalogStore.shared.look(id: item.lookId)
        let created = item.created ?? clock.now()
        let creation = Creation(jobId: item.jobId ?? "", lookId: item.lookId, lookName: look?.title ?? item.lookId,
                                lookKind: look?.type ?? .template, gender: .women, createdAt: created, status: .ready,
                                stage: "Ready", progress: 1, seen: true, completedAt: created)
        creation.cloudId = item.id
        context.insert(creation)
        local.append(creation)
        return creation
    }

    /// Writes a cloud result into the cache as after.jpg.
    private func cacheResult(_ id: UUID, from url: URL) async {
        guard let data = try? await download(url) else { return }
        let files = files
        let path = await Task.detached(priority: .utility) {
            try? files.write(imageData: data, id: id, name: CreationFiles.afterName)
        }.value
        guard let path, let creation = creation(id), creation.afterPath == nil else { return }
        creation.afterPath = path
        save()
    }
}
