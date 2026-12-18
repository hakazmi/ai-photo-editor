import SwiftUI

/// Two-column grid of looks. Each card rests on AFTER and sweeps to BEFORE and back, driven by one shared `SweepClock`
/// (wave offset by position among visible cards). Cross-fades when the filter changes.
struct LookGrid: View {
    let looks: [Look]
    let gender: LookGender
    /// Changes with the filter; a new key cross-fades old results into new ones.
    let filterKey: String
    let clock: SweepClock
    /// Parts of the scroll viewport covered by chrome (pinned bar, floating tab bar);
    /// cards behind them don't count as visible.
    var obscured = EdgeInsets()
    let onSelect: (Look) -> Void

    static let cardHeight: CGFloat = 232
    private let columns = [GridItem(.flexible(), spacing: 10), GridItem(.flexible(), spacing: 10)]

    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        ZStack(alignment: .top) {
            content
                .id(filterKey)
                .transition(.opacity)
        }
        .padding(.horizontal, LumoSpacing.cardMargin)
        .onChange(of: reduceMotion, initial: true) { _, reduce in
            clock.setEnabled(!(reduce || DebugLaunch.reduceMotion))
        }
    }

    @ViewBuilder
    private var content: some View {
        if looks.isEmpty {
            emptyState
        } else {
            LazyVGrid(columns: columns, spacing: 10) {
                ForEach(Array(looks.enumerated()), id: \.element.id) { index, look in
                    LookGridCell(
                        look: look,
                        gender: gender,
                        cellID: "\(filterKey)/\(look.id)",
                        order: index,
                        clock: clock,
                        obscured: obscured
                    ) {
                        onSelect(look)
                    }
                }
            }
        }
    }

    private var emptyState: some View {
        VStack(spacing: 8) {
            Image(systemName: "sparkles")
                .font(.system(size: 22, weight: .semibold))
                .foregroundStyle(LumoColor.textSecondary)
            Text("No looks here yet")
                .lumoStyle(.headline)
                .foregroundStyle(LumoColor.textPrimary)
            Text("Try another category, or switch between Women and Men.")
                .lumoStyle(.body)
                .foregroundStyle(LumoColor.textSecondary)
                .multilineTextAlignment(.center)
        }
        .padding(24)
        .frame(maxWidth: .infinity)
        .glassBackground(cornerRadius: LumoRadius.card)
    }
}

/// One grid card: loads the gender's sample pair, tracks its own visibility (≥60%),
/// opens the look on tap and shows BEFORE while pressed and held (fades back to AFTER on release).
private struct LookGridCell: View {
    let look: Look
    let gender: LookGender
    let cellID: String
    let order: Int
    let clock: SweepClock
    let obscured: EdgeInsets
    let onSelect: () -> Void

    @State private var isVisible = false
    @State private var isPressing = false
    /// 1 = BEFORE shown over the card (press-and-hold).
    @State private var peek: Double = 0
    @State private var peekTask: Task<Void, Never>?

    private static let visibleThreshold: CGFloat = 0.6
    /// Touch-down this long before BEFORE shows, so a quick tap doesn't flash it.
    private static let peekDelay: Duration = .milliseconds(150)

    var body: some View {
        let size = CGSize(width: 190, height: LookGrid.cardHeight)
        LookImageReader(look: look, gender: gender, side: .before, size: size) { before in
            LookImageReader(look: look, gender: gender, side: .after, size: size) { after in
                ClockedSweepCard(
                    before: before, after: after, title: look.title(for: gender),
                    accessibilityText: look.accessibilityText(for: gender),
                    accessibilityID: "lookCard.\(look.id)",
                    cellID: cellID, clock: clock, isVisible: isVisible, peek: peek,
                    onSelect: onSelect
                )
            }
        }
        .onGeometryChange(for: Bool.self) { proxy in
            Self.visibleFraction(proxy, obscured: obscured) >= Self.visibleThreshold
        } action: { visible in
            isVisible = visible
            clock.setVisible(cellID, order: order, visible)
        }
        .onDisappear {
            isVisible = false
            clock.setVisible(cellID, order: order, false)
        }
        .animation(.spring(response: 0.25, dampingFraction: 0.7)) { $0.scaleEffect(isPressing ? 0.97 : 1) }
        .contentShape(RoundedRectangle(cornerRadius: LumoRadius.card, style: .continuous))
        .onTapGesture(perform: onSelect)
        .onLongPressGesture(minimumDuration: 0.35, perform: {}, onPressingChanged: pressingChanged)
    }

    private func pressingChanged(_ pressing: Bool) {
        peekTask?.cancel()
        if pressing {
            isPressing = true
            peekTask = Task {
                try? await Task.sleep(for: Self.peekDelay)
                guard !Task.isCancelled else { return }
                withAnimation(.easeOut(duration: 0.12)) { peek = 1 }
            }
            return
        }
        isPressing = false
        guard peek > 0 else { return }
        peekTask = Task {
            if let hold = DebugLaunch.peekHold {
                // DEBUG/UI tests only: keep BEFORE visible briefly after release so it can be asserted.
                try? await Task.sleep(for: .seconds(hold))
                guard !Task.isCancelled else { return }
            }
            endPeek()
        }
    }

    /// Back to AFTER with a 0.2s fade; the card's loop restarts from AFTER.
    private func endPeek() {
        clock.restart(cellID)
        withAnimation(.easeOut(duration: 0.2)) { peek = 0 }
    }

    /// Fraction of the card inside the scroll view's unobscured bounds.
    private static func visibleFraction(_ proxy: GeometryProxy, obscured: EdgeInsets) -> CGFloat {
        guard proxy.size.height > 0, var viewport = proxy.bounds(of: .scrollView) else { return 0 }
        viewport.origin.y += obscured.top
        viewport.size.height = max(0, viewport.size.height - obscured.top - obscured.bottom)
        let card = CGRect(origin: .zero, size: proxy.size)
        let overlap = card.intersection(viewport)
        return overlap.isNull ? 0 : overlap.height / proxy.size.height
    }
}

/// The only view that reads the clock, so each frame re-renders just the animating cards.
private struct ClockedSweepCard: View {
    let before: Image
    let after: Image
    let title: String
    let accessibilityText: String
    let accessibilityID: String
    let cellID: String
    let clock: SweepClock
    let isVisible: Bool
    let peek: Double
    let onSelect: () -> Void

    var body: some View {
        BeforeAfterSweepCard(
            before: before,
            after: after,
            title: title,
            progress: progress,
            peek: peek,
            height: LookGrid.cardHeight,
            accessibilityText: accessibilityText
        )
        // The card is one accessibility element: "<title>, <Template|Effect>", a button,
        // valued "before"/"after" by what it currently shows.
        .accessibilityValue(peek > 0.5 || progress < 0.5 ? "before" : "after")
        .accessibilityAddTraits(.isButton)
        .accessibilityIdentifier(accessibilityID)
        .accessibilityAction { onSelect() }
    }

    private var progress: CGFloat {
        guard clock.isAnimating, isVisible else { return 1 }   // static / off-screen: AFTER
        return clock.progress(for: cellID)
    }
}
