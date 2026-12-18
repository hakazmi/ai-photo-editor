import SwiftUI

/// Horizontally paging featured looks with before/after reveal cards,
/// a custom page indicator and 6s auto-advance (paused while touching or when inactive).
struct FeaturedCarousel: View {
    /// One gender's featured looks, or both genders alternating (All mode).
    let looks: [LookCard]
    /// False when the carousel is scrolled away; pauses card animations and auto-advance.
    let isActive: Bool
    let onTry: (LookCard) -> Void

    static let cardHeight: CGFloat = 340

    @State private var page: String?
    /// A finger rests on a card (from the card's press callback). A drag gesture on the paging view would take
    /// vertical swipes away from the Home scroll view, so none is attached; a swipe changes `page`, which restarts
    /// the auto-advance timer anyway.
    @State private var isTouching = false
    @Environment(\.accessibilityVoiceOverEnabled) private var voiceOverEnabled

    private var currentIndex: Int {
        page.flatMap { id in looks.firstIndex { $0.id == id } } ?? 0
    }

    var body: some View {
        VStack(spacing: 14) {
            ScrollView(.horizontal) {
                LazyHStack(spacing: 0) {
                    ForEach(Array(looks.enumerated()), id: \.element.id) { index, look in
                        card(look, index: index)
                            .padding(.horizontal, LumoSpacing.cardMargin)
                            .containerRelativeFrame(.horizontal)
                            .id(look.id)
                    }
                }
                .scrollTargetLayout()
            }
            .scrollTargetBehavior(.paging)
            .scrollPosition(id: $page)
            .scrollIndicators(.hidden)
            .scrollClipDisabled()
            .frame(height: Self.cardHeight)

            if looks.count > 1 {
                PageIndicator(count: looks.count, index: currentIndex)
            }
        }
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("home.carousel")
        .task(id: AdvanceKey(page: page, isTouching: isTouching, isRunning: isActive && !voiceOverEnabled)) {
            await autoAdvance()
        }
        .onChange(of: page) { _, _ in
            guard voiceOverEnabled, looks.indices.contains(currentIndex) else { return }
            AccessibilityNotification.Announcement(
                "Featured \(currentIndex + 1) of \(looks.count): \(looks[currentIndex].title)"
            ).post()
        }
    }

    private func card(_ item: LookCard, index: Int) -> some View {
        let size = CGSize(width: 380, height: Self.cardHeight)
        return LookImageReader(look: item.look, gender: item.gender, side: .before, size: size) { before in
            LookImageReader(look: item.look, gender: item.gender, side: .after, size: size) { after in
                BeforeAfterRevealCard(
                    before: before,
                    after: after,
                    eyebrow: item.look.eyebrow,
                    title: item.title,
                    isActive: isActive && index == currentIndex,
                    height: Self.cardHeight,
                    accessibilityText: "\(item.accessibilityText). Featured, page \(index + 1) of \(looks.count)",
                    onPressing: { isTouching = $0 }
                ) {
                    onTry(item)
                }
            }
        }
    }

    private struct AdvanceKey: Equatable {
        let page: String?
        let isTouching: Bool
        let isRunning: Bool
    }

    private func autoAdvance() async {
        guard isActive, !voiceOverEnabled, !isTouching, looks.count > 1 else { return }
        try? await Task.sleep(for: .seconds(6))
        guard !Task.isCancelled else { return }
        let next = looks[(currentIndex + 1) % looks.count].id
        withAnimation(.easeInOut(duration: 0.6)) { page = next }
    }
}
