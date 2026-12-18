import CoreTransferable
import ImageIO
import OSLog
import PhotosUI
import SwiftUI
import UniformTypeIdentifiers

/// A picked photo as a FILE (not `Data`): large or iCloud photos stream to disk instead of into memory. The system's
/// file is only valid inside the import closure, so it's copied to our temporary folder; the caller deletes it.
struct PickedImageFile: Transferable {
    let url: URL

    static var transferRepresentation: some TransferRepresentation {
        FileRepresentation(importedContentType: .image) { received in
            let folder = FileManager.default.temporaryDirectory.appendingPathComponent("PickedPhotos", isDirectory: true)
            try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
            let ext = received.file.pathExtension.isEmpty ? "img" : received.file.pathExtension
            let copy = folder.appendingPathComponent("\(UUID().uuidString).\(ext)")
            try FileManager.default.copyItem(at: received.file, to: copy)
            return PickedImageFile(url: copy)
        }
    }
}

/// Loads one picked photo for Look Detail and Filters, and can never get stuck: the load is a cancellable task
/// (Cancel, a new pick or leaving the screen cancel it), raced against `timeout`, and every exit resets `isLoading`.
/// Shows progress when the system reports it and "can take a moment" after `slowAfter`. Logs content type, bytes,
/// pixel size, duration and the failure kind only (never the image).
@MainActor
@Observable
final class PhotoImport {
    enum Failure: String, Error { case timeout, cancelled, decode, empty, error }

    static let timeout: Duration = .seconds(60)
    static let slowAfter: Duration = .seconds(5)
    /// The message for every failure except Cancel.
    static let failedToast = ToastMessage(text: "Couldn't load this photo. Try another one.", systemImage: "exclamationmark.triangle")

    private(set) var isLoading = false
    /// 0…1 when the system reports a determinate progress.
    private(set) var fraction: Double?
    /// The load has taken longer than `slowAfter`: show the "can take a moment" line with Cancel.
    private(set) var isSlow = false
    @ObservationIgnored private var task: Task<Void, Never>?
    /// The load the state belongs to: an older load's exit never resets a newer one.
    @ObservationIgnored private var token: UUID?

    private static let log = Logger(subsystem: "com.syarix.lumo", category: "PhotoImport")

    /// "Loading photo…" or "Loading photo… 40%".
    var loadingTitle: String {
        guard let fraction, fraction > 0, fraction < 1 else { return "Loading photo…" }
        return "Loading photo… \(Int((fraction * 100).rounded()))%"
    }

    /// Imports `item` and turns the file into `T` off the main thread (`decode` returns nil when it can't); the file is
    /// deleted afterwards. `onLoaded` runs on success; `onFailed` on any failure but Cancel.
    func start<T>(_ item: PhotosPickerItem, decode: @escaping @Sendable (URL) -> (T, CGSize)?,
                  onLoaded: @escaping @MainActor (T) -> Void, onFailed: @escaping @MainActor () -> Void) {
        task?.cancel()
        isLoading = true
        fraction = nil
        isSlow = false
        let started = ContinuousClock.now
        let token = UUID()
        self.token = token
        task = Task { [weak self] in
            let box = ProgressBox()
            let watcher = Task { [weak self] in
                while !Task.isCancelled {
                    try? await Task.sleep(for: .milliseconds(250))
                    guard !Task.isCancelled, let self, self.token == token else { return }
                    if ContinuousClock.now - started >= Self.slowAfter { self.isSlow = true }
                    if let progress = box.progress, !progress.isIndeterminate { self.fraction = progress.fractionCompleted }
                }
            }
            defer {
                watcher.cancel()
                if let self, self.token == token { self.finish() }   // every exit re-enables the button
            }
            let outcome = await Self.load(item, box: box, decode: decode)
            let elapsed = ContinuousClock.now - started
            switch outcome {
            case .success(let loaded):
                Self.log.info("photo loaded: \(loaded.type, privacy: .public), \(loaded.bytes) bytes, \(Int(loaded.pixels.width))x\(Int(loaded.pixels.height)) px, \(elapsed.formatted(.units(allowed: [.seconds, .milliseconds])), privacy: .public)")
                guard !Task.isCancelled else { return }
                onLoaded(loaded.value)
            case .failure(let failure):
                Self.log.error("photo load failed: \(failure.rawValue, privacy: .public) after \(elapsed.formatted(.units(allowed: [.seconds, .milliseconds])), privacy: .public)")
                if failure != .cancelled, !Task.isCancelled { onFailed() }
            }
        }
    }

    /// Cancel button, a new pick or leaving the screen: no message, the button comes back.
    func cancel() {
        guard let task else { return }
        task.cancel()
        finish()
    }

    private func finish() {
        task = nil
        token = nil
        isLoading = false
        fraction = nil
        isSlow = false
    }

    // MARK: Loading

    private struct Loaded<T> {
        let value: T
        let type: String
        let bytes: Int
        let pixels: CGSize
    }

    /// Import (with timeout and cancel) → decode off the main thread → delete the file.
    nonisolated private static func load<T>(_ item: PhotosPickerItem, box: ProgressBox,
                                            decode: @escaping @Sendable (URL) -> (T, CGSize)?) async -> Result<Loaded<T>, Failure> {
        let url: URL
        do {
            url = try await withThrowingTaskGroup(of: URL.self) { group in
                group.addTask { try await importFile(item, box: box) }
                group.addTask {
                    try await Task.sleep(for: timeout)
                    throw Failure.timeout
                }
                defer { group.cancelAll() }
                guard let first = try await group.next() else { throw Failure.error }
                return first
            }
        } catch let failure as Failure {
            return .failure(failure)
        } catch is CancellationError {
            return .failure(.cancelled)
        } catch {
            return .failure(Task.isCancelled ? .cancelled : .error)
        }
        defer { try? FileManager.default.removeItem(at: url) }
        if Task.isCancelled { return .failure(.cancelled) }
        let bytes = ((try? FileManager.default.attributesOfItem(atPath: url.path)[.size]) as? Int) ?? 0
        let type = UTType(filenameExtension: url.pathExtension)?.identifier ?? url.pathExtension
        let decoded = await Task.detached(priority: .userInitiated) { decode(url) }.value
        guard let (value, pixels) = decoded else { return .failure(.decode) }
        return .success(Loaded(value: value, type: type, bytes: bytes, pixels: pixels))
    }

    /// `loadTransferable` with its `Progress`; resumes exactly once, also when cancelled (a late file is deleted).
    nonisolated private static func importFile(_ item: PhotosPickerItem, box: ProgressBox) async throws -> URL {
        let once = ResumeOnce()
        return try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<URL, Error>) in
                once.set(continuation)
                box.progress = item.loadTransferable(type: PickedImageFile.self) { result in
                    switch result {
                    case .success(let file?):
                        if !once.resume(.success(file.url)) { try? FileManager.default.removeItem(at: file.url) }
                    case .success(nil): once.resume(.failure(Failure.empty))
                    case .failure: once.resume(.failure(Failure.error))
                    }
                }
            }
        } onCancel: {
            box.progress?.cancel()
            once.resume(.failure(CancellationError()))
        }
    }
}

/// The import's `Progress`, read by the watcher (set once from the loading task).
private final class ProgressBox: @unchecked Sendable {
    private let lock = NSLock()
    private var value: Progress?
    var progress: Progress? {
        get { lock.withLock { value } }
        set { lock.withLock { value = newValue } }
    }
}

/// Resumes a continuation once; later results are dropped (returns false so a late file can be cleaned up).
private final class ResumeOnce: @unchecked Sendable {
    private let lock = NSLock()
    private var continuation: CheckedContinuation<URL, Error>?
    private var done = false
    private var early: Result<URL, Error>?

    func set(_ continuation: CheckedContinuation<URL, Error>) {
        let pending: Result<URL, Error>? = lock.withLock {
            if let early { done = true; return early }
            self.continuation = continuation
            return nil
        }
        if let pending { continuation.resume(with: pending) }
    }

    /// True when this result is the one delivered (now, or when the continuation is set).
    @discardableResult
    func resume(_ result: Result<URL, Error>) -> Bool {
        var delivered = false
        let target: CheckedContinuation<URL, Error>? = lock.withLock {
            if done || early != nil { return nil }
            delivered = true
            if let continuation {
                done = true
                self.continuation = nil
                return continuation
            }
            early = result   // e.g. cancelled before the continuation existed
            return nil
        }
        target?.resume(with: result)
        return delivered
    }
}

/// Under a "Choose a photo" button while a slow load runs: the reason and Cancel.
struct PhotoImportSlowNote: View {
    let photoImport: PhotoImport

    var body: some View {
        if photoImport.isSlow {
            HStack(spacing: 8) {
                Text("Large or iCloud photos can take a moment to download.")
                    .lumoStyle(.caption)
                    .foregroundStyle(LumoColor.textSecondary)
                    .fixedSize(horizontal: false, vertical: true)
                TextLinkButton(title: "Cancel") { photoImport.cancel() }
                    .accessibilityIdentifier("photoImport.cancel")
            }
            .frame(maxWidth: .infinity)
            .transition(.opacity)
        }
    }
}
