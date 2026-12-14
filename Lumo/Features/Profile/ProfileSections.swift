import SwiftUI

/// "Guest · Saved on this phone only" with sign-in buttons (sign-in arrives with the backend).
struct GuestCard: View {
    let onSignIn: (AuthProvider) -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            HStack(spacing: 14) {
                Image(systemName: "person")
                    .font(.system(size: 22, weight: .regular))
                    .foregroundStyle(LumoColor.textPrimary)
                    .frame(width: 54, height: 54)
                    .glassBackground(in: Circle(), strong: true)
                    .overlay(Circle().strokeBorder(LumoColor.glassStroke, lineWidth: 1))
                VStack(alignment: .leading, spacing: 3) {
                    Text("Guest")
                        .lumoStyle(.sectionTitle)
                        .foregroundStyle(LumoColor.textPrimary)
                    Text("Saved on this phone only")
                        .lumoStyle(.bodyLarge)
                        .foregroundStyle(LumoColor.textSecondary)
                }
            }
            .accessibilityElement(children: .combine)
            .accessibilityIdentifier("profile.guest")
            Text("Sign in to keep your credits, plan and creation history if you change or reset your phone.")
                .lumoStyle(.bodyLarge)
                .foregroundStyle(LumoColor.textSecondary)
                .fixedSize(horizontal: false, vertical: true)
                .padding(.top, 14)
            VStack(spacing: 14) {
                WhiteButton(title: "Continue with Apple", systemImage: "apple.logo", height: 48) { onSignIn(.apple) }
                    .accessibilityIdentifier("profile.apple")
                GlassButton(title: "Continue with Google", height: 48) { onSignIn(.google) }
                    .accessibilityIdentifier("profile.google")
            }
            .padding(.top, 18)
        }
        .padding(18)
        .glassBackground(cornerRadius: LumoRadius.card)
    }
}

/// "Credits left today": daily + purchased, the breakdown, the plan, and Get more.
struct CreditsCard: View {
    let onGetMore: () -> Void

    @Environment(CreditStore.self) private var credits

    var body: some View {
        HStack(alignment: .center, spacing: 12) {
            VStack(alignment: .leading, spacing: 2) {
                Text("Credits left today")
                    .lumoStyle(.bodyLarge)
                    .foregroundStyle(LumoColor.textSecondary)
                HStack(alignment: .firstTextBaseline, spacing: 10) {
                    Text("\(credits.balance)")
                        .font(LumoTextStyle.display.font)
                        .monospacedDigit()
                        .foregroundStyle(LumoColor.textPrimary)
                        .contentTransition(.numericText())
                        .accessibilityIdentifier("profile.balance")
                    Text("\(credits.daily) daily · \(credits.purchased) purchased")
                        .lumoStyle(.subhead)
                        .foregroundStyle(LumoColor.textTertiary)
                        .lineLimit(1)
                        .minimumScaleFactor(0.85)
                        .accessibilityIdentifier("profile.breakdown")
                }
                Text(planLine)
                    .lumoStyle(.bodyLarge)
                    .foregroundStyle(LumoColor.textSecondary)
                    .accessibilityIdentifier("profile.plan")
            }
            Spacer(minLength: 0)
            PrimaryButton(title: "Get more", fullWidth: false, height: 44, action: onGetMore)
                .fixedSize()
                .accessibilityIdentifier("profile.getMore")
        }
        .padding(18)
        .glassBackground(cornerRadius: LumoRadius.card)
    }

    private var planLine: String {
        guard let plan = credits.plan else { return "No plan" }
        return "\(plan.tier.name) · renews \(plan.renewsAt.formatted(.dateTime.month(.abbreviated).day()))"
    }
}

/// "Recent creations" + See all, then the 3 newest creations in one grouped card: status line and a trailing state.
struct RecentCreationsSection: View {
    let creations: [Creation]
    let onSeeAll: () -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack {
                Text("Recent creations")
                    .lumoStyle(.sectionTitle)
                    .foregroundStyle(LumoColor.textPrimary)
                    .accessibilityAddTraits(.isHeader)
                Spacer()
                Button("See all", action: onSeeAll)
                    .font(LumoTextStyle.bodyLarge.font)
                    .foregroundStyle(LumoColor.textSecondary)
                    .frame(minHeight: LumoMetrics.minTapTarget)
                    .accessibilityIdentifier("profile.seeAll")
            }
            VStack(spacing: 0) {
                ForEach(Array(creations.enumerated()), id: \.element.id) { index, creation in
                    if index > 0 { Rectangle().fill(LumoColor.hairline).frame(height: 1) }
                    RecentCreationRow(creation: creation)
                }
            }
            .background(RoundedRectangle(cornerRadius: LumoRadius.card, style: .continuous).fill(LumoColor.groupedFill))
            .overlay(RoundedRectangle(cornerRadius: LumoRadius.card, style: .continuous)
                .strokeBorder(LumoColor.glassStroke, lineWidth: 1))
        }
    }
}

private struct RecentCreationRow: View {
    let creation: Creation

    @Environment(JobStore.self) private var jobs
    @State private var image: UIImage?

    var body: some View {
        HStack(spacing: 14) {
            ZStack {
                if let image, creation.status != .failed {
                    Image(uiImage: image).resizable().scaledToFill()
                } else {
                    Image(systemName: creation.status == .failed ? "arrow.counterclockwise" : "sparkles")
                        .font(.system(size: 16, weight: .medium))
                        .foregroundStyle(LumoColor.textSecondary)
                }
            }
            .frame(width: 44, height: 56)
            .background(LumoColor.glassFill)
            .clipShape(RoundedRectangle(cornerRadius: 12, style: .continuous))
            VStack(alignment: .leading, spacing: 3) {
                Text(creation.lookName)
                    .lumoStyle(.headline)
                    .foregroundStyle(LumoColor.textPrimary)
                    .lineLimit(1)
                Text(CreationStatusLine.text(for: creation))
                    .lumoStyle(.subhead)
                    .foregroundStyle(LumoColor.textSecondary)
                    .lineLimit(1)
                    .minimumScaleFactor(0.85)
            }
            Spacer(minLength: 4)
            Text(trailing.text)
                .lumoStyle(.callout)
                .foregroundStyle(trailing.color)
                .fixedSize()
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 12)
        .accessibilityElement(children: .combine)
        .accessibilityIdentifier("profile.recent")
        .task(id: "\(creation.afterPath ?? "")|\(creation.beforePath ?? "")") {
            image = await jobs.loadImage(creation.afterPath ?? creation.beforePath, maxPixel: 160)
        }
    }

    private var trailing: (text: String, color: Color) {
        switch creation.status {
        case .queued, .processing: ("Creating", LumoColor.textSecondary)
        case .failed: ("Refunded", LumoColor.textTertiary)
        case .ready: ("Ready", LumoColor.success)
        }
    }
}

/// Restore, Manage subscription, Help & support, Privacy, Terms (Delete my data is a separate button).
struct SettingsList: View {
    enum Row: String, CaseIterable {
        case restore, manageSubscription, support, privacy, terms, deleteData

        var title: String {
            switch self {
            case .restore: "Restore purchases"
            case .manageSubscription: "Manage subscription"
            case .support: "Help & support"
            case .privacy: "Privacy policy"
            case .terms: "Terms of use"
            case .deleteData: "Delete my data"
            }
        }

        /// Rows inside the settings card; Delete my data is its own button below it.
        static let listed: [Row] = allCases.filter { $0 != .deleteData }
    }

    let isRestoring: Bool
    let action: (Row) -> Void

    var body: some View {
        VStack(spacing: 0) {
            ForEach(Row.listed, id: \.self) { row in
                if row != .restore { Rectangle().fill(LumoColor.hairline).frame(height: 1) }
                Button { action(row) } label: { label(row) }
                    .buttonStyle(PressableButtonStyle())
                    .disabled(row == .restore && isRestoring)
                    .accessibilityIdentifier("profile.\(row.rawValue)")
            }
        }
        .background(RoundedRectangle(cornerRadius: LumoRadius.card, style: .continuous).fill(LumoColor.groupedFill))
        .overlay(RoundedRectangle(cornerRadius: LumoRadius.card, style: .continuous)
            .strokeBorder(LumoColor.glassStroke, lineWidth: 1))
    }

    private func label(_ row: Row) -> some View {
        HStack(spacing: 14) {
            Text(row.title).lumoStyle(.bodyLarge)
            Spacer(minLength: 8)
            if row == .restore, isRestoring {
                ProgressView().tint(LumoColor.textSecondary)
            } else {
                Image(systemName: "chevron.right")
                    .font(.system(size: 11, weight: .semibold))
                    .foregroundStyle(LumoColor.textTertiary)
            }
        }
        .foregroundStyle(LumoColor.textPrimary)
        .padding(.horizontal, 16)
        .frame(height: 50)
        .contentShape(Rectangle())
    }
}
