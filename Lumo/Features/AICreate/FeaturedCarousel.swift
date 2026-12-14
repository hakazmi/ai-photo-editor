import SwiftUI

/// Horizontally paging featured looks with before/after reveal cards,
/// a custom page indicator and 6s auto-advance (paused while touching or when inactive).
struct FeaturedCarousel: View {
    let looks: [Look]
    let gender: LookGender
    /// False when the carousel is scrolled away; pauses card animations and auto-advance.
    let isActive: Bool
    let onTry: (Look) -> Void

    static let cardHeight: CGFloat = 340

    @State private var page: String?
    @GestureState private var isTouching = false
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
            .simultaneousGesture(
                DragGesture(minimumDistance: 0).updating($isTouching) { _, touching, _ in touching = true }
            )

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

    private func card(_ look: Look, index: Int) -> some View {
        let size = CGSize(width: 380, height: Self.cardHeight)
        return LookImageReader(look: look, gender: gender, side: .before, size: size) { before in
            LookImageReader(look: look, gender: gender, side: .after, size: size) { after in
                BeforeAfterRevealCard(
                    before: before,
                    after: after,
                    eyebrow: look.eyebrow,
                    title: look.title,
                    isActive: isActive && index == currentIndex,
                    height: Self.cardHeight,
                    accessibilityText: "\(look.accessibilityText). Featured, page \(index + 1) of \(looks.count)"
                ) {
                    onTry(look)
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
