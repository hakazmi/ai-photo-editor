import SwiftUI

/// Pinned section header for the Home grid.
///
/// Layout: [compact Templates/Effects control] over [gender toggle | divider | category chips].
/// The compact control and the glass bar only appear while the header is pinned; while it is not
/// pinned the top zone is invisible and overlaps the carousel's page indicator (see `overlap`),
/// so the expanded control in the content and the compact one here are never visible together.
struct FilterBar: View {
    @Bindable var model: AICreateModel
    let isPinned: Bool

    /// Height of the compact-control zone above the filter row (top padding + control + spacing).
    static let compactZoneHeight: CGFloat = 8 + 40 + 10
    /// Full height of the pinned bar (compact zone + filter row + bottom padding).
    static let pinnedHeight: CGFloat = compactZoneHeight + LumoMetrics.chipHeight + 10
    /// How far the header tucks under the content above it while not pinned.
    static let overlap: CGFloat = compactZoneHeight - 20

    var body: some View {
        VStack(spacing: 10) {
            // Only in the hierarchy while pinned, so VoiceOver/UI tests never see a hidden duplicate.
            ZStack {
                Color.clear.frame(height: 40)
                if isPinned {
                    GlassSegmented(options: AICreateView.typeOptions(compact: true), selection: $model.selectedType, height: 40)
                        .padding(.horizontal, LumoSpacing.cardMargin)
                        .transition(.opacity)
                        .accessibilityElement(children: .contain)
                        .accessibilityIdentifier("home.pinnedBar")
                }
            }
            filterRow
        }
        .padding(.top, 8)
        .padding(.bottom, 10)
        .pinnedGlassBar(isVisible: isPinned)
        .animation(.easeInOut(duration: 0.2), value: isPinned)
    }

    private var filterRow: some View {
        ScrollView(.horizontal) {
            HStack(spacing: 8) {
                GenderToggle(selection: $model.selectedGender)
                Rectangle()
                    .fill(LumoColor.glassStroke)
                    .frame(width: 1, height: 20)
                    .accessibilityHidden(true)
                ForEach(model.categoryChips) { chip in
                    Chip(title: chip.title, style: chip.category == model.selectedCategory ? .selected : .normal) {
                        withAnimation(.spring(response: 0.3, dampingFraction: 0.85)) {
                            model.selectedCategory = chip.category
                        }
                    }
                    .accessibilityLabel(chip.category == nil ? "All, \(chip.count) looks" : "\(chip.title), \(chip.count) looks")
                }
            }
            .padding(.horizontal, LumoSpacing.cardMargin)
            .padding(.vertical, 1)
        }
        .scrollIndicators(.hidden)
    }
}
