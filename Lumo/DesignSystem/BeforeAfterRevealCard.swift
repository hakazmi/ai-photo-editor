import SwiftUI

/// Hero-style before/after photo (carousel hero, Look Detail): rests on AFTER and, while `isActive`,
/// loops `SweepTiming.standard` (hold AFTER 2.6s → to BEFORE 1.0s → hold 0.7s → to AFTER 1.2s)
/// with the glass handle and BEFORE/AFTER tags. Reduce Motion: stays on AFTER.
/// Press-and-hold shows BEFORE; releasing fades back to AFTER (0.2s) and restarts the loop.
struct HeroSweep: View {
    let before: Image
    let after: Image
    var isActive: Bool = true
    /// Bottom gradient for text placed over the photo.
    var showsScrim: Bool = false
    var tagInset: CGFloat = 12
    /// Where the BEFORE/AFTER tags sit (bottom when a button covers the top-left corner).
    var tagEdge: VerticalEdge = .top
    /// Extra space below bottom-edge tags (e.g. to keep them above a fade into the background).
    var tagExtraBottom: CGFloat = 0

    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    /// When the current loop started (reset each time the photo becomes active).
    @State private var start = Date()
    /// 1 = BEFORE shown over the photo (press-and-hold).
    @State private var peek: Double = 0
    @State private var peekTask: Task<Void, Never>?
    /// Finger down / up on the photo (the carousel pauses auto-advance while touched).
    var onPressing: ((Bool) -> Void)? = nil

    var body: some View {
        TimelineView(.animation(minimumInterval: nil, paused: !isActive || reduceMotion)) { context in
            layers(progress: progress(at: context.date))
        }
        .contentShape(Rectangle())
        .onLongPressGesture(minimumDuration: 0.35, perform: {}, onPressingChanged: pressingChanged)
        .onChange(of: isActive, initial: true) { _, active in
            if active { start = Date() }
        }
    }

    private func progress(at date: Date) -> CGFloat {
        guard isActive, !reduceMotion else { return 1 }
        return SweepTiming.standard.progress(at: date.timeIntervalSince(start))
    }

    private func layers(progress: CGFloat) -> some View {
        GeometryReader { proxy in
            ZStack(alignment: tagEdge == .top ? .top : .bottom) {
                SweepReveal(before: before, after: after, progress: progress, style: .hero, peek: peek)
                if showsScrim {
                    LinearGradient(colors: [.clear, LumoColor.imageScrim], startPoint: .center, endPoint: .bottom)
                        .allowsHitTesting(false)
                }
                SweepTags(progress: peek > 0.5 ? 0 : progress)
                    .padding(tagInset)
                    .padding(.bottom, tagEdge == .bottom ? tagExtraBottom : 0)
            }
            .frame(width: proxy.size.width, height: proxy.size.height)
        }
    }

    private func pressingChanged(_ pressing: Bool) {
        onPressing?(pressing)
        peekTask?.cancel()
        if pressing {
            peekTask = Task {
                try? await Task.sleep(for: .milliseconds(150))   // a quick tap or swipe doesn't flash BEFORE
                guard !Task.isCancelled else { return }
                withAnimation(.easeOut(duration: 0.12)) { peek = 1 }
            }
        } else if peek > 0 {
            start = Date()   // restart the loop from AFTER
            withAnimation(.easeOut(duration: 0.2)) { peek = 0 }
        }
    }
}

/// Carousel hero card: `HeroSweep` plus a glass panel with the title and a "Try it" button.
/// The animation only runs while `isActive` is true (pass false for off-screen cards, which show AFTER).
struct BeforeAfterRevealCard: View {
    let before: Image
    let after: Image
    var eyebrow: String? = nil
    let title: String
    var actionTitle: String = "Try it →"
    var isActive: Bool = true
    var height: CGFloat = 340
    /// VoiceOver label for the photo area.
    var accessibilityText: String? = nil
    /// Finger down / up on the photo.
    var onPressing: ((Bool) -> Void)? = nil
    let action: () -> Void

    var body: some View {
        HeroSweep(before: before, after: after, isActive: isActive, showsScrim: true, onPressing: onPressing)
            .accessibilityElement(children: .ignore)
            .accessibilityLabel(accessibilityText ?? title)
            .accessibilityAddTraits(.isImage)
            .overlay(alignment: .bottom) { panel }
            .frame(height: height)
            .clipShape(RoundedRectangle(cornerRadius: LumoRadius.hero, style: .continuous))
            .floatingShadow()
    }

    // MARK: Pieces

    private var panel: some View {
        HStack(alignment: .center, spacing: 12) {
            VStack(alignment: .leading, spacing: 4) {
                if let eyebrow {
                    Text(eyebrow)
                        .lumoStyle(.micro)
                        .foregroundStyle(LumoColor.textSecondary)
                }
                Text(title)
                    .lumoStyle(.title)
                    .foregroundStyle(LumoColor.textPrimary)
                    .lineLimit(1)
                    .minimumScaleFactor(0.75)
            }
            Spacer(minLength: 0)
            PrimaryButton(title: actionTitle, fullWidth: false, height: 46, action: action)
                .accessibilityLabel("Try \(title)")
        }
        .padding(.leading, 16)
        .padding(.trailing, 10)
        .padding(.vertical, 10)
        .glassBackground(cornerRadius: LumoRadius.card)
        .padding(10)
    }
}

// MARK: - Page indicator

/// Active page = 16×5 capsule; others 5×5 at 30%.
struct PageIndicator: View {
    let count: Int
    let index: Int

    var body: some View {
        HStack(spacing: 6) {
            ForEach(0..<count, id: \.self) { page in
                Capsule()
                    .fill(LumoColor.textPrimary.opacity(page == index ? 1 : 0.3))
                    .frame(width: page == index ? 16 : 5, height: 5)
            }
        }
        .animation(.spring(response: 0.3, dampingFraction: 0.8), value: index)
        .accessibilityHidden(true)
    }
}

#if DEBUG
#Preview("Before / after") {
    VStack(spacing: 16) {
        BeforeAfterRevealCard(
            before: LumoSample.photo(1),
            after: LumoSample.photo(0),
            eyebrow: "New · Trending",
            title: "Night Flash"
        ) {}
        PageIndicator(count: 4, index: 1)
    }
    .padding(LumoSpacing.cardMargin)
    .frame(maxHeight: .infinity)
    .background(LumoColor.background)
}
#endif
