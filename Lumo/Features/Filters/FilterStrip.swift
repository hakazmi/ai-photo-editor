import SwiftUI

/// The editor's horizontal filter list: "None" + filters (by category, favourites or search results) as live
/// 64×84 thumbnails of the user's photo, the name on a dark plate inside the thumbnail. Tap selects, long-press toggles a favourite.
/// `scrolledID` is the leading visible item (drives the category highlight; set it to scroll).
struct FilterStrip: View {
    let layout: FilterStripLayout
    @Binding var scrolledID: String?
    let session: EditSession
    let favourites: FavouriteFilters
    /// Shown after "None" when the list has no filters (favourites / search).
    var emptyMessage: String?
    let onSelect: (FilterDefinition?) -> Void
    let onToggleFavourite: (FilterDefinition) -> Void

    static let thumbSize = CGSize(width: 64, height: 84)
    /// Width the name may use on the plate (3pt inset each side); long names shrink to 75%, never truncate.
    static let captionWidth: CGFloat = thumbSize.width - 6
    static let captionMinScale: CGFloat = 0.75

    var body: some View {
        ScrollView(.horizontal) {
            LazyHStack(alignment: .top, spacing: 8) {
                ForEach(layout.items) { item in
                    cell(item).id(item.id)
                }
                if layout.items.count == 1, let emptyMessage {
                    Text(emptyMessage)
                        .lumoStyle(.callout)
                        .foregroundStyle(LumoColor.textSecondary)
                        .frame(height: Self.thumbSize.height)
                        .padding(.leading, 6)
                        .accessibilityIdentifier("editor.stripEmpty")
                }
            }
            .scrollTargetLayout()
        }
        .contentMargins(.horizontal, LumoSpacing.cardMargin, for: .scrollContent)
        .scrollIndicators(.hidden)
        .scrollPosition(id: $scrolledID, anchor: .leading)
        .frame(height: Self.thumbSize.height)
        .accessibilityIdentifier("editor.strip")
    }

    private func cell(_ item: FilterStripLayout.Item) -> some View {
        let filter = item.filter
        let isSelected = filter?.id == session.state.filterId
        let isFavourite = filter.map { favourites.contains($0.id) } ?? false
        return thumbnail(for: filter)
            .frame(width: Self.thumbSize.width, height: Self.thumbSize.height)
            .overlay(alignment: .bottom) { namePlate(filter?.name ?? "None", isSelected: isSelected) }
            .clipShape(RoundedRectangle(cornerRadius: LumoRadius.filterThumb, style: .continuous))
            .overlay {
                if isSelected {
                    // Lilac ring with a thin dark gap inside it (no checkmark, no dimming).
                    ZStack {
                        RoundedRectangle(cornerRadius: LumoRadius.filterThumb, style: .continuous)
                            .strokeBorder(LumoColor.iridescentLilac, lineWidth: 2)
                        RoundedRectangle(cornerRadius: LumoRadius.filterThumb - 2, style: .continuous)
                            .strokeBorder(LumoColor.background, lineWidth: 1.5)
                            .padding(2)
                    }
                }
            }
            .overlay(alignment: .topTrailing) {
                if isFavourite {
                    Image(systemName: "star.fill")
                        .font(.system(size: 8, weight: .bold))
                        .foregroundStyle(LumoColor.textPrimary)
                        .frame(width: 16, height: 16)
                        .background(LumoColor.tagScrim, in: Circle())
                        .padding(4)
                        .accessibilityHidden(true)
                }
            }
        .contentShape(Rectangle())
        .onTapGesture { onSelect(filter) }
        .onLongPressGesture(minimumDuration: 0.45) {
            if let filter { onToggleFavourite(filter) }
        }
        .onAppear { if let filter { session.requestThumbnail(filter.id) } }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(filter?.name ?? "None")
        .accessibilityValue(isFavourite ? "Favourite" : "")
        .accessibilityAddTraits(isSelected ? [.isButton, .isSelected] : .isButton)
        .accessibilityAction { onSelect(filter) }
        .accessibilityAction(named: isFavourite ? "Remove from favourites" : "Add to favourites") {
            if let filter { onToggleFavourite(filter) }
        }
        .accessibilityIdentifier("filter.\(filter?.id ?? FilterStripLayout.noneID)")
    }

    /// The name on a dark gradient plate at the thumbnail's bottom: caption, white, centred, one line.
    private func namePlate(_ name: String, isSelected: Bool) -> some View {
        Text(name)
            .lumoStyle(isSelected ? .captionStrong : .caption)
            .foregroundStyle(LumoColor.textPrimary)
            .lineLimit(1)
            .minimumScaleFactor(Self.captionMinScale)
            .frame(width: Self.captionWidth)
            .padding(.top, 14)
            .padding(.bottom, 6)
            .frame(maxWidth: .infinity)
            .background(LinearGradient(colors: [.clear, LumoColor.thumbPlate], startPoint: .top, endPoint: .bottom))
    }

    @ViewBuilder
    private func thumbnail(for filter: FilterDefinition?) -> some View {
        let image = filter.map { session.thumbnails[$0.id] } ?? session.original
        if let image {
            Image(decorative: image, scale: 1)
                .resizable()
                .scaledToFill()
                .transition(.opacity.animation(.easeOut(duration: 0.2)))
        } else {
            ShimmerPlaceholder()
        }
    }
}
