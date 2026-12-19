import Foundation

/// The subscription plans: credits refilled every day.
enum PlanTier: String, Codable, CaseIterable, Sendable {
    case plus, gold

    var name: String {
        switch self {
        case .plus: "Plus"
        case .gold: "Gold"
        }
    }

    var dailyCredits: Int {
        switch self {
        case .plus: 5
        case .gold: 10
        }
    }
}

/// An active subscription.
struct ActivePlan: Codable, Equatable, Sendable {
    var tier: PlanTier
    var renewsAt: Date
}
