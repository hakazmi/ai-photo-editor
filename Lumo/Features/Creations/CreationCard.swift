import SwiftUI

/// One creation in the Creations list (design `design/Creations.png`): thumbnail, look name and a status line.
/// In progress: "Making your look…" over a linear iridescent bar. Finished but not on the phone yet (offline, no space,
/// a bad download): "Ready · connect to save · N days left" (days from the job's finish time; gone once saved). Ready (not seen yet): its own card
/// with an iridescent ring and Save (to Photos). History: a row inside one grouped card (`grouped`), with "Today · Saved on this phone",
/// "Result not on this phone" (BEFORE tag), "Photos not on this phone" or "Failed, credit refunded" + Try again.
/// Thumbnail: after.jpg, else before.jpg with a BEFORE tag, else a glass placeholder with an icon.
struct CreationCard: View {
    let creation: Creation
    var onRetry: (() -> Void)? = nil
    /// Ready cards: Save to Photos (nil when after.jpg isn't on this phone).
    var onSave: (() -> Void)? = nil
    /// Save in progress: the button shows a spinner and ignores taps.
    var isSaving = false
    /// History rows sit in one grouped card that the list draws; the row brings no glass of its own.
    var grouped = false

    @Environment(JobStore.self) private var jobs
    @State private var image: UIImage?
    @State private var thumbnail: CreationThumbnail = .none

    private var isUnseenReady: Bool { creation.status == .ready && !grouped }

    var body: some View {
        HStack(spacing: 14) {
            thumbnailView
            VStack(alignment: .leading, spacing: 5) {
                Text(creation.displayName)
                    .lumoStyle(.headline)
                    .foregroundStyle(LumoColor.textPrimary)
                    .lineLimit(1)
                subtitle
                if creation.isInProgress {
                    ProgressBar(progress: jobs.progress(of: creation))
                        .padding(.top, 6)
                }
            }
            Spacer(minLength: 0)
            trailing
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 12)
        .padding(.trailing, creation.isInProgress ? 4 : 0)
        .background {
            if !grouped {
                Color.clear.glassBackground(cornerRadius: LumoRadius.card)
            }
        }
        .overlay {
            // Own cards: the glass hairline, or the iridescent ring when ready. Grouped rows: none (the group has one).
            if !grouped { Color.clear.selectionRing(isUnseenReady, cornerRadius: LumoRadius.card).allowsHitTesting(false) }
        }
        .task(id: "\(creation.afterPath ?? "")|\(creation.beforePath ?? "")") {
            thumbnail = creation.thumbnail(in: jobs.files)
            switch thumbnail {
            case .after: image = await jobs.loadThumbnail(creation.afterPath, maxPixel: 240)
            case .before: image = await jobs.loadThumbnail(creation.beforePath, maxPixel: 240)
            case .none: image = nil
            }
        }
        .task(id: creation.afterPath == nil) {
            // A finished result not on the phone and not tried in this session: start saving it (no-op if running).
            if delivery == .saving, jobs.downloadFailures[creation.id] == nil { jobs.ensureDownload(creation.id) }
        }
    }

    private var placeholderIcon: String {
        switch creation.status {
        case .failed: "arrow.counterclockwise"
        case .queued, .processing: "sparkles"
        case .ready: "photo"
        }
    }

    private var thumbnailView: some View {
        ZStack {
            if let image, thumbnail != .none, creation.status != .failed {
                Image(uiImage: image).resizable().scaledToFill()
                    .frame(width: 52, height: 66)
                    .clipped()
            } else {
                Color.clear
                    .glassBackground(cornerRadius: 14)
                    .overlay {
                        Image(systemName: placeholderIcon)
                            .font(.system(size: 18, weight: .medium))
                            .foregroundStyle(LumoColor.textSecondary)
                    }
            }
        }
        .frame(width: 52, height: 66)
        .overlay(alignment: .bottom) {
            if case .before = thumbnail, creation.status == .ready {
                Text("Before")
                    .lumoStyle(.tagCompact)
                    .foregroundStyle(LumoColor.textPrimary)
                    .lineLimit(1)
                    .fixedSize()
                    .padding(.horizontal, 6)
                    .padding(.vertical, 3)
                    .background(Capsule(style: .continuous).fill(LumoColor.tagScrim))
                    .padding(.bottom, 4)
                    .accessibilityIdentifier("creation.originalTag")
            }
        }
        .clipShape(RoundedRectangle(cornerRadius: 14, style: .continuous))
    }

    private var day: String {
        CreationStatusLine.day(creation.createdAt, now: jobs.clock.now(), calendar: .current)
    }

    @ViewBuilder
    private var subtitle: some View {
        switch creation.status {
        case .queued where creation.isWaitingForSlot:
            line("Waiting… starts when one finishes")
                .accessibilityIdentifier("creation.waiting")
        case .queued, .processing:
            line(creation.stage == JobStore.pausedStage ? "Making your look… · waiting for connection" : "Making your look…")
        case .ready where Self.awaitsDownload(creation, now: jobs.clock.now()):
            line(Self.deliveryLine(delivery, creation: creation, now: jobs.clock.now()))
                .accessibilityIdentifier("creation.unsaved")
        case .failed where creation.failure == .expired:
            line(FailureReason.expired.message)
                .accessibilityIdentifier("creation.expired")
        case .failed:
            line("\(day) · \((creation.failure ?? .system).cardLine)")
        case .ready:
            if !grouped {
                let finished = RelativeDate.short(creation.completedAt ?? creation.createdAt, now: jobs.clock.now())
                line("Finished \(finished.lowercased()) · \(creation.savedToPhotos ? "saved" : "not saved yet")")
            } else {
                switch thumbnail {
                case .after:
                    line("\(day) · \(creation.savedToPhotos ? "Saved to Photos" : "Saved on this phone")")
                        .accessibilityIdentifier(creation.savedToPhotos ? "creation.saved" : "")
                case .before: line("\(day) · Result not on this phone")
                case .none: line("\(day) · Photos not on this phone")
                }
            }
        }
    }

    /// How a finished result that isn't on this phone yet is doing.
    enum Delivery: Equatable {
        /// A download runs now (or is about to start).
        case saving
        /// The last round failed with no network: "Ready · connect to save · N days left".
        case connectToSave
        /// The last round failed while online: "Couldn't save · tap to retry".
        case retry
    }

    /// nil when there's nothing to deliver (no result yet, already saved, or past 3 days).
    static func delivery(_ creation: Creation, now: Date, downloading: Bool, failure: DownloadFailure?) -> Delivery? {
        guard awaitsDownload(creation, now: now) else { return nil }
        if downloading { return .saving }
        guard let failure else { return .saving }   // not tried yet: the card starts a round
        return failure.offline ? .connectToSave : .retry
    }

    static func deliveryLine(_ delivery: Delivery?, creation: Creation, now: Date) -> String {
        switch delivery {
        case .connectToSave: unsavedLine(creation, now: now)
        case .retry: "Couldn't save · tap to retry"
        case .saving, nil: "Saving…"
        }
    }

    private var delivery: Delivery? {
        Self.delivery(creation, now: jobs.clock.now(), downloading: jobs.downloading.contains(creation.id),
                      failure: jobs.downloadFailures[creation.id])
    }

    /// Finished, not on this phone yet, and still on the server (within 3 days of the job's finish).
    static func awaitsDownload(_ creation: Creation, now: Date) -> Bool {
        guard creation.status == .ready, creation.afterPath == nil else { return false }
        return now.timeIntervalSince(creation.completedAt ?? creation.createdAt) < JobStore.resultValidity
    }

    /// "Ready · connect to save · 2 days left": the result is on the server, not on this phone yet.
    static func unsavedLine(_ creation: Creation, now: Date) -> String {
        "Ready · connect to save · \(daysLeftText(creation, now: now))"
    }

    static func daysLeftText(_ creation: Creation, now: Date) -> String {
        let finished = creation.completedAt ?? creation.createdAt
        let left = JobStore.resultValidity - now.timeIntervalSince(finished)
        let days = min(AppConfig.resultRetentionDays, max(1, Int((left / 86_400).rounded(.up))))
        return AppConfig.days(days, qualifier: nil) + " left"
    }

    private func line(_ text: String) -> some View {
        Text(text)
            .lumoStyle(.subhead)
            .foregroundStyle(LumoColor.textSecondary)
            .lineLimit(2)
            .fixedSize(horizontal: false, vertical: true)
    }

    @ViewBuilder
    private var trailing: some View {
        switch creation.status {
        case .queued, .processing:
            EmptyView()
        case .failed:
            if let onRetry {
                Button(action: onRetry) {
                    Text("Try again")
                        .lumoStyle(.callout)
                        .foregroundStyle(LumoColor.textPrimary)
                        .padding(.horizontal, 14)
                        .frame(height: 34)
                        .glassBackground(cornerRadius: LumoRadius.pill)
                        .overlay(Capsule(style: .continuous).strokeBorder(LumoColor.glassStroke, lineWidth: 1))
                }
                .buttonStyle(PressableButtonStyle())
                .accessibilityIdentifier("creation.retry")
            }
        case .ready:
            if let onSave, !grouped {
                PrimaryButton(title: "Save", systemImage: "arrow.down.to.line", fullWidth: false, height: 40,
                              isLoading: isSaving, action: onSave)
                    .fixedSize()
                    .accessibilityLabel("Save to Photos")
                    .accessibilityIdentifier("creation.save")
            } else {
                Image(systemName: "chevron.right")
                    .font(.system(size: 13, weight: .semibold))
                    .foregroundStyle(LumoColor.textTertiary)
            }
        }
    }
}

/// One row's slice of the grouped History card: glass, rounded only at the group's top / bottom, with a hairline
/// between rows.
struct GroupedRowBackground: View {
    let index: Int
    let count: Int

    var body: some View {
        let radius = LumoRadius.card
        let top: CGFloat = index == 0 ? radius : 0
        let bottom: CGFloat = index == count - 1 ? radius : 0
        let shape = UnevenRoundedRectangle(
            topLeadingRadius: top, bottomLeadingRadius: bottom,
            bottomTrailingRadius: bottom, topTrailingRadius: top, style: .continuous
        )
        shape
            .fill(LumoColor.groupedFill)
            .overlay(alignment: .bottom) {
                if index < count - 1 {
                    Rectangle().fill(LumoColor.hairline).frame(height: 1)
                }
            }
    }
}

/// Thin linear iridescent bar on a glass track (in-progress creations).
struct ProgressBar: View {
    let progress: Double

    var body: some View {
        GeometryReader { proxy in
            ZStack(alignment: .leading) {
                Capsule().fill(LumoColor.glassFillStrong)
                Capsule().fill(LumoColor.iridescent)
                    .frame(width: max(6, proxy.size.width * min(max(progress, 0), 1)))
            }
        }
        .frame(height: 3)
        .animation(.easeOut(duration: 0.4), value: progress)
        .accessibilityLabel("Progress")
        .accessibilityValue("\(Int((progress * 100).rounded())) percent")
    }
}

/// "Just now", "5m ago", "2h ago", "3d ago", then the date.
enum RelativeDate {
    static func short(_ date: Date, now: Date = Date()) -> String {
        let seconds = max(0, now.timeIntervalSince(date))
        switch seconds {
        case ..<60: return "Just now"
        case ..<3600: return "\(Int(seconds / 60))m ago"
        case ..<86_400: return "\(Int(seconds / 3600))h ago"
        case ..<(7 * 86_400): return "\(Int(seconds / 86_400))d ago"
        default: return date.formatted(.dateTime.month(.abbreviated).day())
        }
    }
}
