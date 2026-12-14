#if DEBUG
import SwiftUI

/// Category tabs; the selected one is bright and bold.
struct LabCategoryRow: View {
    let categories: [String]
    let selected: String
    let onSelect: (String) -> Void

    var body: some View {
        ScrollView(.horizontal) {
            HStack(spacing: 22) {
                ForEach(categories, id: \.self) { name in
                    Button { onSelect(name) } label: {
                        Text(name)
                            .lumoStyle(name == selected ? .headline : .callout)
                            .foregroundStyle(name == selected ? LumoColor.textPrimary : LumoColor.textTertiary)
                            .frame(minHeight: LumoMetrics.minTapTarget)
                    }
                    .buttonStyle(.plain)
                }
            }
            .padding(.horizontal, LumoSpacing.textMargin)
        }
        .scrollIndicators(.hidden)
    }
}

/// "None" + the category's filters as live thumbnails of the photo, with our names.
struct LabFilterStrip: View {
    let filters: [FilterDefinition]
    let selectedId: String?
    let thumbnails: [String: CGImage]
    let original: CGImage?
    let onSelect: (FilterDefinition?) -> Void

    var body: some View {
        ScrollViewReader { proxy in
            ScrollView(.horizontal) {
                LazyHStack(spacing: 10) {
                    cell(id: "none", name: "None", image: original, isSelected: selectedId == nil) { onSelect(nil) }
                    ForEach(filters) { filter in
                        cell(id: filter.id, name: filter.name, image: thumbnails[filter.id],
                             isSelected: filter.id == selectedId) { onSelect(filter) }
                    }
                }
                .padding(.horizontal, LumoSpacing.cardMargin)
            }
            .scrollIndicators(.hidden)
            .onAppear { proxy.scrollTo(selectedId ?? "none", anchor: .center) }
        }
        .frame(height: 112)
    }

    private func cell(id: String, name: String, image: CGImage?, isSelected: Bool, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            VStack(spacing: 6) {
                Group {
                    if let image {
                        Image(decorative: image, scale: 1).resizable().scaledToFill()
                    } else {
                        LumoColor.glassFill
                    }
                }
                .frame(width: 72, height: 80)
                .clipShape(RoundedRectangle(cornerRadius: LumoRadius.thumbnail, style: .continuous))
                .overlay {
                    RoundedRectangle(cornerRadius: LumoRadius.thumbnail, style: .continuous)
                        .strokeBorder(isSelected ? LumoColor.textPrimary : LumoColor.glassStroke, lineWidth: isSelected ? 2 : 1)
                }
                Text(name)
                    .lumoStyle(isSelected ? .callout : .caption)
                    .foregroundStyle(isSelected ? LumoColor.textPrimary : LumoColor.textSecondary)
                    .lineLimit(1)
            }
            .frame(width: 76)
        }
        .buttonStyle(PressableButtonStyle())
        .id(id)
        .accessibilityIdentifier("filterLab.filter.\(id)")
        .accessibilityAddTraits(isSelected ? .isSelected : [])
    }
}
#endif
