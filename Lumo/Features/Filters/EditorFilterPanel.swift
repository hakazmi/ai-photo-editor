import SwiftUI

/// Filters tool: intensity slider (hidden for "None"), category tabs + favourites/search, and the filter strip.
/// Tapping a tab scrolls the strip to that category; scrolling the strip moves the tab highlight.
struct EditorFilterPanel: View {
    let session: EditSession
    @Binding var toast: ToastMessage?

    @State private var favourites = FavouriteFilters.shared
    @State private var showsFavourites = DebugLaunch.flag("showFavourites")
    @State private var isSearching = DebugLaunch.value(for: "search") != nil
    @State private var searchText = DebugLaunch.value(for: "search") ?? ""
    @State private var selectedCategory: String?
    @State private var scrolledID: String?
    /// Strip scroll updates are ignored until then (a tab tap is scrolling the strip).
    @State private var programmaticScrollUntil = Date.distantPast
    @State private var favouriteHaptic = 0

    private let fullLayout = FilterStripLayout.byCategory(.shared)

    /// Slider row 8 + 36 + 8, category row 32, strip 84. Adjust and Beautify use the same height.
    static let sliderRow: CGFloat = 36
    static let sliderPadding: CGFloat = 8
    static let height: CGFloat = sliderRow + 2 * sliderPadding + CategoryBar.height + FilterStrip.thumbSize.height

    var body: some View {
        VStack(spacing: 0) {
            sliderRow
            CategoryBar(
                categories: fullLayout.categories,
                selected: showsFavourites || isSearching ? nil : selectedCategory,
                isShowingFavourites: showsFavourites,
                isSearching: $isSearching,
                searchText: $searchText,
                onSelectCategory: scroll(to:),
                onToggleFavourites: toggleFavouritesMode
            )
            FilterStrip(
                layout: layout,
                scrolledID: $scrolledID,
                session: session,
                favourites: favourites,
                emptyMessage: emptyMessage,
                onSelect: { session.select($0) },
                onToggleFavourite: toggleFavourite
            )
        }
        .onChange(of: scrolledID) { _, id in
            guard !showsFavourites, !isSearching, Date() > programmaticScrollUntil,
                  let id, let category = fullLayout.category(ofItem: id) else { return }
            selectedCategory = category
        }
        .onChange(of: isSearching) { scrolledID = nil }
        .onChange(of: searchText) { scrolledID = nil }
        .sensoryFeedback(.impact(weight: .medium), trigger: favouriteHaptic)
        .task {
            // After the editor applied any initial filter (`-filter`).
            try? await Task.sleep(for: .milliseconds(80))
            positionInitially()
        }
    }

    // MARK: Pieces

    private var layout: FilterStripLayout {
        if isSearching { return .list(session.catalog.search(searchText)) }
        if showsFavourites { return .list(favourites.filters(in: session.catalog)) }
        return fullLayout
    }

    private var emptyMessage: String? {
        if isSearching { return "No filters match \u{201C}\(searchText)\u{201D}" }
        if showsFavourites { return "Long-press a filter to save it here" }
        return nil
    }

    /// Hidden (not just transparent) for "None"; the row keeps its height so nothing jumps.
    private var sliderRow: some View {
        ZStack {
            if let filter = session.selectedFilter {
                HStack(spacing: 12) {
                    IntensitySlider(
                        value: session.state.intensity,
                        defaultValue: filter.defaultIntensity,
                        onChange: { session.setIntensity($0) },
                        onRelease: { session.commitIntensity() },
                        onReset: { session.resetIntensity() }
                    )
                    .frame(height: Self.sliderRow)
                    Text("\(IntensitySlider.percent(session.state.intensity))")
                        .lumoStyle(.callout)
                        .monospacedDigit()
                        .foregroundStyle(LumoColor.textPrimary)
                        .frame(width: 34, alignment: .trailing)
                        .accessibilityHidden(true)
                }
                .padding(.horizontal, LumoSpacing.textMargin)
                .transition(.opacity)
            }
        }
        .frame(height: Self.sliderRow)
        .padding(.vertical, Self.sliderPadding)
        .animation(.easeOut(duration: 0.2), value: session.selectedFilter == nil)
    }

    // MARK: Actions

    private func scroll(to category: String) {
        showsFavourites = false
        selectedCategory = category
        programmaticScrollUntil = Date().addingTimeInterval(0.7)
        withAnimation(.easeInOut(duration: 0.4)) {
            scrolledID = fullLayout.firstItemID(in: category)
        }
    }

    private func toggleFavouritesMode() {
        withAnimation(.easeInOut(duration: 0.2)) { showsFavourites.toggle() }
        scrolledID = nil
        if !showsFavourites, let category = selectedCategory {
            Task { scroll(to: category) }
        }
    }

    private func toggleFavourite(_ filter: FilterDefinition) {
        let added = favourites.toggle(filter.id)
        favouriteHaptic += 1
        toast = ToastMessage(text: added ? "Added to favourites" : "Removed from favourites",
                             systemImage: added ? "star.fill" : "star")
    }

    private func positionInitially() {
        if let requested = DebugLaunch.value(for: "category"), fullLayout.categories.contains(requested) {
            scroll(to: requested)
        } else if let id = fullLayout.itemID(forFilter: session.state.filterId), id != FilterStripLayout.noneID {
            selectedCategory = fullLayout.category(ofItem: id)
            // Near the start the strip stays put ("None" visible); further along, bring the filter in.
            if (fullLayout.index(of: id) ?? 0) > 3 {
                programmaticScrollUntil = Date().addingTimeInterval(0.7)
                scrolledID = id
            }
        } else {
            selectedCategory = fullLayout.categories.first
        }
    }
}
