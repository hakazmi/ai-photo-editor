import SwiftUI

/// AI Create (Home) tab.
struct AICreateView: View {
    @Bindable var model: AICreateModel
    @Binding var path: [AppRoute]
    @Environment(CreditStore.self) private var credits

    @State private var isShowingProfile = DebugLaunch.screen == .profile
    /// The credit pill opens the paywall.
    @State private var isShowingPaywall: PurchaseRoute?
    /// Bottom of the carousel in content coordinates (constant once laid out, so it stays valid
    /// even after the lazy stack unloads the carousel).
    @State private var carouselBottom: CGFloat = 0
    /// Top of the filter bar in content coordinates; moves down past `carouselBottom` while pinned.
    @State private var filterBarTop: CGFloat = 0
    /// Content offset: 0 at rest, negative when scrolled.
    @State private var contentTop: CGFloat = 0
    /// Shared clock for the grid's before/after sweep.
    @State private var gridClock = SweepClock()

    private static let gridAnchor = "home.grid"
    private static let endAnchor = "home.end"
    /// Space below the last row so its titles clear the floating tab bar when scrolled to the end.
    private static let bottomClearance: CGFloat = LumoMetrics.tabBarHeight + 96

    private static let contentSpace = "home.content"

    /// True while the filter row is pinned (it has been pushed down from its natural position).
    private var isPinned: Bool { filterBarTop - carouselBottom > 1 }

    static func typeOptions(compact: Bool) -> [SegmentOption<LookType>] {
        [
            SegmentOption(value: .template, title: LookType.template.title, subtitle: compact ? nil : "You in a new scene"),
            SegmentOption(value: .effect, title: LookType.effect.title, subtitle: compact ? nil : "Restyle your photo"),
        ]
    }

    var body: some View {
        NavigationStack(path: $path) {
            home
                .toolbar(.hidden, for: .navigationBar)
                .navigationDestination(for: AppRoute.self) { route in
                    AppDestination(route: route)
                }
        }
        .tint(LumoColor.textPrimary)
        .sensoryFeedback(.impact(weight: .light), trigger: model.selectedType)
        .sensoryFeedback(.impact(weight: .light), trigger: model.selectedGender)
        .sensoryFeedback(.impact(weight: .light), trigger: model.selectedCategory)
        .sheet(isPresented: $isShowingProfile) {
            ProfileView()
                .presentationDragIndicator(.visible)
                .presentationCornerRadius(LumoRadius.sheet)
                .presentationBackground(LumoColor.background)
        }
        .purchaseFlow($isShowingPaywall)
    }

    private var home: some View {
        ScrollViewReader { proxy in
            ScrollView {
                LazyVStack(alignment: .leading, spacing: 0, pinnedViews: [.sectionHeaders]) {
                    header

                    GlassSegmented(options: Self.typeOptions(compact: false), selection: $model.selectedType, height: 48)
                        .padding(.horizontal, LumoSpacing.cardMargin)
                        .padding(.top, 14)
                        .opacity(isPinned ? 0 : 1)

                    FeaturedCarousel(looks: model.featuredCards, isActive: !isPinned, onTry: open)
                        .id("\(model.selectedType)-\(model.selectedGender)")
                        .transition(.opacity)
                        .padding(.top, 18)
                        .padding(.bottom, -FilterBar.overlap)
                        .onGeometryChange(for: CGFloat.self) { $0.frame(in: .named(Self.contentSpace)).maxY } action: {
                            carouselBottom = $0
                        }

                    Section {
                        LookGrid(
                            cards: model.visibleCards,
                            filterKey: model.filterKey,
                            clock: gridClock,
                            obscured: EdgeInsets(
                                top: isPinned ? FilterBar.pinnedHeight : 0, leading: 0,
                                bottom: LumoMetrics.tabBarHeight + 24, trailing: 0
                            ),
                            onSelect: open
                        )
                            .padding(.top, 4)
                            .id(Self.gridAnchor)
                    } header: {
                        FilterBar(model: model, isPinned: isPinned)
                            .onGeometryChange(for: CGFloat.self) { $0.frame(in: .named(Self.contentSpace)).minY } action: {
                                filterBarTop = $0
                            }
                    }

                    Color.clear
                        .frame(height: Self.bottomClearance)
                        .id(Self.endAnchor)
                }
                .coordinateSpace(name: Self.contentSpace)
                .onGeometryChange(for: CGFloat.self) { $0.frame(in: .scrollView).minY } action: {
                    contentTop = $0
                    gridClock.scrollDidMove()
                }
            }
            .scrollIndicators(.hidden)
            .task {
                switch DebugLaunch.screen {
                case .homeScrolled:
                    try? await Task.sleep(for: .milliseconds(400))
                    proxy.scrollTo(Self.gridAnchor, anchor: .top)
                case .homeEnd:
                    try? await Task.sleep(for: .milliseconds(400))
                    proxy.scrollTo(Self.endAnchor, anchor: .bottom)
                default:
                    break
                }
            }
        }
        .overlay(alignment: .top) { statusBarScrim }
        .background(LumoColor.background)
    }

    /// Keeps scrolled content from colliding with the status bar.
    private var statusBarScrim: some View {
        Color.clear
            .frame(height: 0)
            .background(alignment: .bottom) {
                LumoColor.barBackground
                    .background(.ultraThinMaterial)
                    .ignoresSafeArea(edges: .top)
            }
            .opacity(contentTop < -1 ? 1 : 0)
            .animation(.easeInOut(duration: 0.15), value: contentTop < -1)
            .allowsHitTesting(false)
    }

    private var header: some View {
        HStack(spacing: 8) {
            Text("lumo")
                .lumoStyle(.wordmark)
                .foregroundStyle(LumoColor.textPrimary)
                .accessibilityAddTraits(.isHeader)
            Spacer(minLength: 0)
            Button { isShowingPaywall = .paywall } label: { CreditPill(count: credits.balance) }
                .buttonStyle(PressableButtonStyle())
                .accessibilityHint("Opens the paywall")
                .accessibilityIdentifier("home.credits")
            GlassIconButton(systemImage: "person", accessibilityLabel: "Profile") {
                isShowingProfile = true
            }
        }
        .padding(.leading, LumoSpacing.textMargin)
        .padding(.trailing, LumoSpacing.cardMargin)
        .padding(.top, 6)
    }

    /// Look Detail in the card's gender.
    private func open(_ card: LookCard) {
        path.append(.look(card.look.id, gender: card.gender))
    }
}

#if DEBUG
private struct AICreatePreview: View {
    @State private var model = AICreateModel(looks: CatalogStore.shared.looks)
    @State private var path: [AppRoute] = []

    var body: some View {
        AICreateView(model: model, path: $path)
            .previewStores()
    }
}

#Preview { AICreatePreview() }
#endif
