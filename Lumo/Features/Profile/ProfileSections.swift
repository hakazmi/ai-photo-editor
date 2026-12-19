import SwiftUI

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
        let day = plan.renewsAt.formatted(.dateTime.month(.abbreviated).day())
        return "\(plan.tier.name) · \(credits.planWillRenew ? "renews" : "ends") \(day)"
    }
}

/// Restore, Manage subscription, Help & support, Privacy, Terms, Account & data.
struct SettingsList: View {
    enum Row: String, CaseIterable {
        case restore, manageSubscription, support, privacy, terms, accountData

        var title: String {
            switch self {
            case .restore: "Restore purchases"
            case .manageSubscription: "Manage subscription"
            case .support: "Help & support"
            case .privacy: "Privacy"
            case .terms: "Terms of use"
            case .accountData: "Account & data"
            }
        }
    }

    let isRestoring: Bool
    let action: (Row) -> Void

    var body: some View {
        VStack(spacing: 0) {
            ForEach(Row.allCases, id: \.self) { row in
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
