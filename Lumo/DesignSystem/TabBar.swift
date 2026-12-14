import SwiftUI

// MARK: - Tabs

enum LumoTab: String, CaseIterable, Identifiable {
    case aiCreate, filters, creations

    var id: String { rawValue }

    var title: String {
        switch self {
        case .aiCreate: "AI Create"
        case .filters: "Filters"
        case .creations: "Creations"
        }
    }
}

/// Icon for a tab, sized for the tab bar.
struct LumoTabIcon: View {
    let tab: LumoTab

    var body: some View {
        Group {
            switch tab {
            case .aiCreate:
                Image(systemName: "sparkle").font(.system(size: 18, weight: .medium))
            case .filters:
                ThreeCircles().stroke(lineWidth: 1.6).frame(width: 20, height: 20)
            case .creations:
                Image(systemName: "square.on.square").font(.system(size: 18, weight: .medium))
            }
        }
        .frame(width: 24, height: 24)
    }
}

/// Three overlapping circles (the Filters icon).
struct ThreeCircles: Shape {
    func path(in rect: CGRect) -> Path {
        let size = min(rect.width, rect.height)
        let radius = size * 0.29
        let origin = CGPoint(x: rect.midX - size / 2, y: rect.midY - size / 2)
        let centers = [
            CGPoint(x: 0.5, y: 0.33),
            CGPoint(x: 0.33, y: 0.64),
            CGPoint(x: 0.67, y: 0.64),
        ]
        var path = Path()
        for unit in centers {
            let center = CGPoint(x: origin.x + unit.x * size, y: origin.y + unit.y * size)
            path.addEllipse(in: CGRect(x: center.x - radius, y: center.y - radius, width: radius * 2, height: radius * 2))
        }
        return path
    }
}

// MARK: - Floating tab bar

/// Centred floating glass capsule with three tabs.
struct FloatingTabBar: View {
    @Binding var selection: LumoTab
    /// Optional badge counts per tab.
    var badges: [LumoTab: Int] = [:]
    /// Optional long-press handler (used for DEBUG tools). No gesture is attached when nil.
    var onLongPress: ((LumoTab) -> Void)? = nil

    @Namespace private var namespace

    var body: some View {
        HStack(spacing: 4) {
            ForEach(LumoTab.allCases) { tab in
                item(tab)
            }
        }
        .padding(.horizontal, 8)
        .frame(height: LumoMetrics.tabBarHeight)
        .glassBackground(cornerRadius: LumoRadius.pill)
        .floatingShadow()
        .sensoryFeedback(.selection, trigger: selection)
    }

    private func item(_ tab: LumoTab) -> some View {
        let isSelected = tab == selection
        let badge = badges[tab] ?? 0

        return Button {
            guard tab != selection else { return }
            withAnimation(.spring(response: 0.38, dampingFraction: 0.8)) {
                selection = tab
            }
        } label: {
            HStack(spacing: 8) {
                LumoTabIcon(tab: tab)
                    .opacity(isSelected ? 1 : 0.6)
                    .overlay(alignment: .topTrailing) {
                        if badge > 0, !isSelected { TabBadge(count: badge).offset(x: 9, y: -7) }
                    }
                if isSelected {
                    Text(tab.title)
                        .lumoStyle(.callout)
                        .fixedSize()
                        .transition(.opacity.combined(with: .scale(scale: 0.9, anchor: .leading)))
                    if badge > 0 { TabBadge(count: badge, large: true) }
                }
            }
            .foregroundStyle(isSelected ? LumoColor.inkOnIridescent : LumoColor.textPrimary)
            .padding(.horizontal, isSelected ? 18 : 16)
            .frame(height: 48)
            .background {
                if isSelected {
                    IridescentPill(glow: true)
                        .matchedGeometryEffect(id: "tab.selection", in: namespace)
                }
            }
            .contentShape(Capsule())
        }
        .buttonStyle(PressableButtonStyle())
        .simultaneousGesture(
            LongPressGesture(minimumDuration: 0.6).onEnded { _ in onLongPress?(tab) },
            including: onLongPress == nil ? .subviews : .all
        )
        .accessibilityLabel(tab.title)
        .accessibilityValue(badge > 0 ? "\(badge) new" : "")
        .accessibilityAddTraits(isSelected ? .isSelected : [])
    }
}

/// White badge with a number: small on an icon, `large` next to the selected tab's label.
struct TabBadge: View {
    let count: Int
    var large: Bool = false

    var body: some View {
        Text(count > 99 ? "99+" : "\(count)")
            .lumoStyle(.badge)
            .monospacedDigit()
            .foregroundStyle(LumoColor.inkOnIridescent)
            .padding(.horizontal, 4)
            .frame(minWidth: large ? 20 : 16, minHeight: large ? 20 : 16)
            .background(Capsule().fill(LumoColor.textPrimary))
            .accessibilityHidden(true)
    }
}

#if DEBUG
private struct TabBarPreview: View {
    @State private var selection = LumoTab.aiCreate

    var body: some View {
        VStack {
            Spacer()
            FloatingTabBar(selection: $selection, badges: [.creations: 3])
        }
        .frame(maxWidth: .infinity)
        .background(LumoColor.background)
    }
}

#Preview("Tab bar") { TabBarPreview() }
#endif
