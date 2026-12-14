import SwiftUI

// MARK: - Style switches

enum SweepStyle {
    /// Show compact BEFORE/AFTER tags on grid cards too (off by default; flip to compare styles).
    static let gridShowsTags = false
}

// MARK: - Timing

/// One after → before → after loop. Shared by the hero carousel and the grid cards.
/// AFTER is the resting state: every loop starts (and every delay waits) on the after image.
struct SweepTiming: Equatable, Sendable {
    var holdAfter: TimeInterval
    var hide: TimeInterval
    var holdBefore: TimeInterval
    var reveal: TimeInterval

    var cycle: TimeInterval { holdAfter + hide + holdBefore + reveal }
    /// Time away from AFTER in one loop: sweep to BEFORE + hold + sweep back.
    var away: TimeInterval { hide + holdBefore + reveal }

    /// Hold AFTER 2.6s → sweep right-to-left to BEFORE 1.0s → hold BEFORE 0.7s → sweep back to AFTER 1.2s.
    static let standard = SweepTiming(holdAfter: 2.6, hide: 1.0, holdBefore: 0.7, reveal: 1.2)

    /// 0 = before, 1 = after, eased in-out. Time ≤ 0 holds on AFTER (used for wave offsets).
    func progress(at time: TimeInterval) -> CGFloat {
        guard time > 0, cycle > 0 else { return 1 }
        let t = time.truncatingRemainder(dividingBy: cycle)
        if t < holdAfter { return 1 }
        return awayProgress(at: t - holdAfter)
    }

    /// The away part alone, starting at 0: AFTER → BEFORE → AFTER; AFTER outside `0..<away`.
    func awayProgress(at time: TimeInterval) -> CGFloat {
        guard time > 0, time < away else { return 1 }
        var t = time
        if t < hide { return 1 - Self.easeInOut(t / hide) }
        t -= hide
        if t < holdBefore { return 0 }
        t -= holdBefore
        return Self.easeInOut(t / reveal)
    }

    private static func easeInOut(_ x: Double) -> CGFloat {
        let clamped = min(max(x, 0), 1)
        return CGFloat(clamped * clamped * (3 - 2 * clamped))
    }
}

// MARK: - Grid wave

/// Sequenced grid wave: the visible cards (reading order) take turns leaving AFTER.
/// Card `rank` starts its away cycle at `startDelay + rank × interval`, then again every `period`,
/// so with `interval` 1.6s and a 2.9s away cycle at most 2 cards are off AFTER at once.
struct SweepWave: Equatable, Sendable {
    var timing: SweepTiming = .standard
    /// Gap between two consecutive cards starting.
    var interval: TimeInterval = 1.6
    /// Wait on AFTER before the first card starts.
    var startDelay: TimeInterval = 0.8
    /// Minimum rest on AFTER between two cycles of the same card (matters for 1–2 visible cards).
    var minRest: TimeInterval = 1.2

    /// Loop length for `count` visible cards.
    func period(count: Int) -> TimeInterval {
        max(Double(count) * interval, timing.away + minRest)
    }

    /// Which loop a card is in at `time` (nil before its first start).
    func cycleIndex(rank: Int, count: Int, time: TimeInterval) -> Int? {
        let local = time - startDelay - Double(rank) * interval
        guard local >= 0 else { return nil }
        return Int(local / period(count: count))
    }

    /// 0 = before, 1 = after for card `rank` of `count` at `time`.
    func progress(rank: Int, count: Int, time: TimeInterval) -> CGFloat {
        let local = time - startDelay - Double(rank) * interval
        guard local >= 0, count > 0 else { return 1 }
        return timing.awayProgress(at: local.truncatingRemainder(dividingBy: period(count: count)))
    }
}

// MARK: - Reveal layer

/// Before image underneath, after image on top masked from the leading edge to the divider,
/// with a glowing divider at the mask edge. Drawn purely from `progress` (no animation state).
/// `peek` (0…1) lays the before image over everything: press-and-hold shows BEFORE with it.
struct SweepReveal: View {
    enum Style: Equatable {
        /// 2pt divider + 36pt glass handle at 1/3 height; hidden at rest.
        case hero
        /// Calm: 1.5pt divider + 22pt handle at 45% height; hidden at rest.
        case grid
    }

    let before: Image
    let after: Image
    let progress: CGFloat
    var style: Style = .grid
    var peek: Double = 0

    var body: some View {
        GeometryReader { proxy in
            let size = proxy.size
            let edge = size.width * progress
            ZStack(alignment: .topLeading) {
                photo(before, size: size)
                photo(after, size: size)
                    .mask(alignment: .leading) { Rectangle().frame(width: edge) }

                if showsDivider {
                    Rectangle()
                        .fill(LumoColor.textPrimary)
                        .frame(width: dividerWidth, height: size.height)
                        .shadow(color: LumoColor.iridescentGlow.opacity(style == .hero ? 0.9 : 0.7), radius: style == .hero ? 8 : 6)
                        .offset(x: edge - dividerWidth / 2)

                    let handle = handleMetrics
                    SweepHandle(diameter: handle.diameter, iconSize: handle.icon)
                        .opacity(handleOpacity)
                        .offset(x: edge - handle.diameter / 2, y: size.height * handle.y - handle.diameter / 2)
                }

                if peek > 0 {
                    photo(before, size: size).opacity(peek)
                }
            }
            .frame(width: size.width, height: size.height)
        }
        .allowsHitTesting(false)
    }

    private var dividerWidth: CGFloat { style == .hero ? 2 : 1.5 }

    /// Handle size and vertical position (fraction of height): hero 36pt at 1/3, grid 22pt at 45%.
    private var handleMetrics: (diameter: CGFloat, icon: CGFloat, y: CGFloat) {
        style == .hero ? (36, 12, 1.0 / 3.0) : (22, 9, 0.45)
    }

    /// Grid: the handle fades out within 12% of either edge (fully visible between 12% and 88%).
    private var handleOpacity: Double {
        guard style == .grid else { return 1 }
        return Double(min(1, min(progress, 1 - progress) / 0.12))
    }

    private var showsDivider: Bool {
        progress > 0.001 && progress < 0.999   // hidden at rest (AFTER) and on BEFORE
    }

    private func photo(_ image: Image, size: CGSize) -> some View {
        Color.clear
            .frame(width: size.width, height: size.height)
            .overlay { image.resizable().scaledToFill() }
            .clipped()
    }
}

// MARK: - Handle & tags

/// Round glass handle with left-right chevrons that rides on the sweep divider.
struct SweepHandle: View {
    var diameter: CGFloat = 36
    var iconSize: CGFloat = 12

    var body: some View {
        Image(systemName: "chevron.left.chevron.right")
            .font(.system(size: iconSize, weight: .bold))
            .foregroundStyle(LumoColor.textPrimary)
            .frame(width: diameter, height: diameter)
            .glassBackground(in: Circle())
            .overlay(Circle().strokeBorder(LumoColor.handleBorder, lineWidth: 1))
    }
}

/// BEFORE (top-left) and AFTER (top-right) tags on a dark glass pill (readable on bright photos).
/// Each tag fades in only while its side covers most of the card.
struct SweepTags: View {
    /// 0 = before, 1 = after.
    let progress: CGFloat
    var compact: Bool = false

    private var beforeIsMajority: Bool { progress < 0.5 }

    var body: some View {
        HStack {
            tag("Before").opacity(beforeIsMajority ? 1 : 0)
            Spacer()
            tag("After").opacity(beforeIsMajority ? 0 : 1)
        }
        .animation(.easeInOut(duration: 0.25), value: beforeIsMajority)
        .allowsHitTesting(false)
        .accessibilityHidden(true)
    }

    private func tag(_ text: String) -> some View {
        Text(text)
            .lumoStyle(compact ? .tagCompact : .micro)
            .foregroundStyle(LumoColor.textPrimary)
            .padding(.horizontal, compact ? 7 : 10)
            .frame(height: compact ? 20 : 26)
            .background {
                Capsule().fill(.ultraThinMaterial).overlay(Capsule().fill(LumoColor.tagScrim))
            }
            .overlay(Capsule().strokeBorder(LumoColor.hairline, lineWidth: 0.5))
    }
}

// MARK: - Grid card

/// Grid card that sweeps between after and before. Progress comes from outside (one shared clock),
/// so 20+ cards don't each run their own repeating animation.
struct BeforeAfterSweepCard: View {
    let before: Image
    let after: Image
    let title: String
    /// 0 = before, 1 = after.
    let progress: CGFloat
    /// 1 = BEFORE laid over everything (press-and-hold).
    var peek: Double = 0
    var height: CGFloat = 232
    /// VoiceOver label; defaults to `title`.
    var accessibilityText: String? = nil

    var body: some View {
        SweepReveal(before: before, after: after, progress: progress, style: .grid, peek: peek)
            .frame(maxWidth: .infinity)
            .frame(height: height)
            .clipShape(RoundedRectangle(cornerRadius: LumoRadius.card, style: .continuous))
            .overlay(alignment: .top) {
                if SweepStyle.gridShowsTags {
                    SweepTags(progress: peek > 0.5 ? 0 : progress, compact: true).padding(8)
                }
            }
            .overlay(alignment: .bottomLeading) { GlassTitleLabel(title: title) }
            .accessibilityElement(children: .ignore)
            .accessibilityLabel(accessibilityText ?? title)
            .accessibilityAddTraits(.isImage)
    }
}

#if DEBUG
private struct SweepCardPreview: View {
    var body: some View {
        TimelineView(.animation) { context in
            let t = context.date.timeIntervalSinceReferenceDate
            HStack(spacing: 10) {
                ForEach(0..<2) { index in
                    BeforeAfterSweepCard(
                        before: LumoSample.photo(1),
                        after: LumoSample.photo(0),
                        title: "Look \(index + 1)",
                        progress: SweepWave().progress(rank: index, count: 2, time: t)
                    )
                }
            }
        }
        .padding(LumoSpacing.cardMargin)
        .frame(maxHeight: .infinity)
        .background(LumoColor.background)
    }
}

#Preview("Sweep card") { SweepCardPreview() }
#endif
