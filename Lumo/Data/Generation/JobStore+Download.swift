import Foundation

/// A failed result download (after one round of retries).
struct DownloadFailure: Equatable, Sendable {
    enum Reason: Equatable, Sendable {
        case http(Int)          // non-2xx from S3 (403 = expired / not allowed)
        case network(Int)       // URLError code
        case undecodable        // the body isn't an image
        case other

        /// For the backend event: the status code (if any) and an error type. No URLs, no ids.
        var report: (status: Int?, error: String) {
            switch self {
            case .http(let code): (code, "http")
            case .network(let code): (nil, "network:\(code)")
            case .undecodable: (nil, "undecodable")
            case .other: (nil, "other")
            }
        }

        /// A fresh presigned URL may help (expired signature, or an error page instead of the image).
        var needsFreshURL: Bool {
            switch self {
            case .http(let code): code == 403 || code == 400 || code == 404
            case .undecodable: true
            case .network, .other: false
            }
        }
    }

    let reason: Reason
    /// The phone had no network path when the round ended ("connect to save"); otherwise "couldn't save".
    let offline: Bool
}

enum DownloadError: Error, Equatable {
    case http(status: Int)
}

/// Result delivery: the last stage of a generation. One round = an immediate attempt + retries after
/// `downloadRetryDelays` (2 s, 5 s, 15 s); a 403 / undecodable body asks the job for a fresh URL first. After a
/// failed round, launch / foreground / undelivered recovery start a new one. Never two downloads for one job.
/// The bytes are saved as they are (`CreationFiles.writeOriginal`, decode-checked, never re-encoded).
extension JobStore {
    /// Starts a round in the background unless one is running (Result fallback, Creations cards, Try again).
    func ensureDownload(_ id: UUID) {
        guard !downloading.contains(id), let creation = creation(id), creation.status == .ready,
              creation.afterPath == nil, creation.resultURL != nil else { return }
        downloading.insert(id)   // claimed now, so a second tap can't start another
        Task { await runDownload(id) }
    }

    /// Generating → "Couldn't save yet" → Try again.
    func retryDownload(_ id: UUID) {
        downloadFailures[id] = nil
        ensureDownload(id)
    }

    /// One round for `id` (no-op while another round runs or when the file is already here).
    func downloadResult(_ id: UUID) async {
        guard !downloading.contains(id) else { return }
        downloading.insert(id)
        await runDownload(id)
    }

    private func runDownload(_ id: UUID) async {
        defer { downloading.remove(id) }
        guard let creation = creation(id), creation.afterPath == nil, creation.resultURL != nil else { return }
        downloadFailures[id] = nil
        var last = DownloadFailure.Reason.other
        for (attempt, delay) in ([0] + downloadRetryDelays).enumerated() {
            if attempt > 0 { await sleep(delay) }
            guard let current = self.creation(id), current.afterPath == nil, current.status == .ready,
                  let url = current.resultURL.flatMap(URL.init(string:)) else { return }
            guard let reason = await attemptDownload(id, from: url) else { return }   // saved
            last = reason
            onDownloadFailed?(reason)
            if reason.needsFreshURL, !current.jobId.isEmpty, let status = try? await service.status(jobId: current.jobId) {
                switch status {
                case .done(let fresh):
                    self.creation(id)?.resultURL = fresh.absoluteString
                    save()
                case .failed(.expired):
                    fail(id, .expired)   // gone after 3 days: no refund
                    return
                default:
                    break
                }
            }
        }
        downloadFailures[id] = DownloadFailure(reason: last, offline: !isOnline())
    }

    /// nil when saved; otherwise why it failed.
    private func attemptDownload(_ id: UUID, from url: URL) async -> DownloadFailure.Reason? {
        let data: Data
        do {
            data = try await download(url)
        } catch DownloadError.http(let status) {
            return .http(status)
        } catch let error as URLError {
            return .network(error.errorCode)
        } catch {
            return .other
        }
        let files = files
        let path = await Task.detached(priority: .utility) {
            try? files.writeOriginal(data, id: id, base: CreationFiles.afterBase)   // nil when it doesn't decode
        }.value
        guard let path, let creation = creation(id) else { return .undecodable }
        creation.afterPath = path
        downloadFailures[id] = nil
        save()
        return nil
    }
}
