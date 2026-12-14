import SwiftUI

/// Category tabs (scrolling) with fixed Favourites (star) and Search buttons at the right end.
/// In search mode the row becomes an inline glass search field with Cancel.
struct CategoryBar: View {
    let categories: [String]
    /// Highlighted tab (nil while showing favourites).
    let selected: String?
    let isShowingFavourites: Bool
    @Binding var isSearching: Bool
    @Binding var searchText: String
    let onSelectCategory: (String) -> Void
    let onToggleFavourites: () -> Void

    @FocusState private var isSearchFocused: Bool

    static let height: CGFloat = 32
    static let iconSize: CGFloat = 28

    var body: some View {
        ZStack {
            if isSearching {
                searchField.transition(.opacity.combined(with: .scale(scale: 0.98, anchor: .trailing)))
            } else {
                tabsRow.transition(.opacity)
            }
        }
        .frame(height: Self.height)
        .animation(.spring(response: 0.3, dampingFraction: 0.9), value: isSearching)
    }

    private var tabsRow: some View {
        HStack(spacing: 4) {
            ScrollViewReader { proxy in
                ScrollView(.horizontal) {
                    HStack(spacing: 20) {
                        ForEach(categories, id: \.self) { name in
                            tab(name).id(name)
                        }
                    }
                    .padding(.horizontal, LumoSpacing.textMargin)
                }
                .scrollIndicators(.hidden)
                .onChange(of: selected) { _, name in
                    guard let name else { return }
                    withAnimation(.easeInOut(duration: 0.25)) { proxy.scrollTo(name, anchor: .center) }
                }
                .onAppear { if let selected { proxy.scrollTo(selected, anchor: .center) } }
            }
            .mask(LinearGradient(stops: [.init(color: .black, location: 0.9), .init(color: .clear, location: 1)],
                                 startPoint: .leading, endPoint: .trailing))
            iconButton(isShowingFavourites ? "star.fill" : "star", label: "Favourites", id: "editor.favourites",
                       isOn: isShowingFavourites, action: onToggleFavourites)
            iconButton("magnifyingglass", label: "Search filters", id: "editor.search", isOn: false) {
                isSearching = true
                isSearchFocused = true
            }
            .padding(.trailing, LumoSpacing.cardMargin - 4)
        }
    }

    private func tab(_ name: String) -> some View {
        let isSelected = name == selected
        return Button { onSelectCategory(name) } label: {
            Text(name)
                .lumoStyle(isSelected ? .headline : .callout)
                .foregroundStyle(isSelected ? LumoColor.textPrimary : LumoColor.textTertiary)
                .frame(height: Self.height)
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityAddTraits(isSelected ? .isSelected : [])
        .accessibilityIdentifier("category.\(name)")
    }

    private func iconButton(_ systemImage: String, label: String, id: String, isOn: Bool,
                            action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Image(systemName: systemImage)
                .font(.system(size: 15, weight: .semibold))
                .foregroundStyle(isOn ? LumoColor.iridescentLilac : LumoColor.textSecondary)
                .frame(width: Self.iconSize, height: Self.iconSize)
                .padding(.horizontal, 4)
                .contentShape(Rectangle().inset(by: -6))
        }
        .buttonStyle(PressableButtonStyle())
        .accessibilityLabel(label)
        .accessibilityAddTraits(isOn ? .isSelected : [])
        .accessibilityIdentifier(id)
    }

    private var searchField: some View {
        HStack(spacing: 8) {
            HStack(spacing: 8) {
                Image(systemName: "magnifyingglass")
                    .font(.system(size: 14, weight: .semibold))
                    .foregroundStyle(LumoColor.textTertiary)
                TextField("", text: $searchText, prompt: Text("Search filters").foregroundStyle(LumoColor.textTertiary))
                    .font(LumoTextStyle.callout.font)
                    .foregroundStyle(LumoColor.textPrimary)
                    .focused($isSearchFocused)
                    .submitLabel(.search)
                    .autocorrectionDisabled()
                    .textInputAutocapitalization(.never)
                    .accessibilityIdentifier("editor.searchField")
                if !searchText.isEmpty {
                    Button { searchText = "" } label: {
                        Image(systemName: "xmark.circle.fill").foregroundStyle(LumoColor.textTertiary)
                    }
                    .accessibilityLabel("Clear search")
                }
            }
            .padding(.horizontal, 14)
            .frame(height: Self.height)
            .glassBackground(cornerRadius: LumoRadius.pill)
            Button("Cancel") {
                searchText = ""
                isSearching = false
                isSearchFocused = false
            }
            .font(LumoTextStyle.callout.font)
            .foregroundStyle(LumoColor.textPrimary)
            .accessibilityIdentifier("editor.searchCancel")
        }
        .padding(.horizontal, LumoSpacing.cardMargin)
    }
}
