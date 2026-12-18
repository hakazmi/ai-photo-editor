import Foundation
import Observation

/// One chip in the category row. `category == nil` is "All".
struct CategoryChip: Identifiable, Hashable {
    let category: String?
    let title: String
    let count: Int

    var id: String { category ?? "__all__" }
}

/// One card on Home: a look shown with one gender's sample pair and title. In All mode every look gets a women's
/// and a men's card.
struct LookCard: Identifiable, Hashable {
    let look: Look
    let gender: LookGender
    /// All mode: the accessibility identifier names the gender (`lookCard.<id>.<women|men>`); otherwise `lookCard.<id>`.
    var tagsGender = false

    var id: String { "\(look.id).\(gender.rawValue)" }
    var accessibilityID: String { tagsGender ? "lookCard.\(look.id).\(gender.rawValue)" : "lookCard.\(look.id)" }
    var title: String { look.title(for: gender) }
    var accessibilityText: String {
        tagsGender ? "\(look.accessibilityText(for: gender)), \(gender == .men ? "men" : "women")" : look.accessibilityText(for: gender)
    }
}

/// The Home gender filter, saved between launches. Never chosen (no onboarding answer, existing users) = All.
struct HomeGenderPreference {
    static let key = "home.genderFilter"
    var defaults: UserDefaults = .standard

    func load() -> GenderOption {
        defaults.string(forKey: Self.key).flatMap(GenderOption.init(rawValue:)) ?? .all
    }

    func save(_ option: GenderOption) {
        defaults.set(option.rawValue, forKey: Self.key)
    }
}

/// State for the AI Create (Home) tab.
@Observable
final class AICreateModel {
    /// Display order for categories; unknown categories follow alphabetically.
    static let categoryOrder = ["Trending", "Party", "Glam", "Film", "Y2K", "Night", "Studio", "Travel", "Retouch"]

    let looks: [Look]

    var selectedType: LookType = .template {
        didSet { reconcileCategory() }
    }

    var selectedGender: GenderOption = .women {
        didSet {
            preference?.save(selectedGender)
            reconcileCategory()
        }
    }

    /// nil = All.
    var selectedCategory: String?

    /// Saves the gender filter on every change (nil: not saved, e.g. DEBUG `-screen` launches and tests).
    @ObservationIgnored private let preference: HomeGenderPreference?

    /// With a preference, the gender filter starts from the saved choice (All when none); without, Women.
    init(looks: [Look], preference: HomeGenderPreference? = nil) {
        self.looks = looks
        self.preference = preference
        if let preference { selectedGender = preference.load() }
    }

    // MARK: Derived

    /// The selected gender as a catalog gender (All → women; for flows that need one gender, e.g. DEBUG seeds).
    var lookGender: LookGender { selectedGender.lookGender ?? .women }

    /// The genders shown: one, or both in All mode (women first).
    var shownGenders: [LookGender] { selectedGender.lookGender.map { [$0] } ?? [.women, .men] }

    /// Looks of the selected type that are available for a shown gender, any category.
    var looksForTypeAndGender: [Look] {
        looks.filter { look in look.type == selectedType && shownGenders.contains { look.isAvailable(for: $0) } }
    }

    var visibleLooks: [Look] {
        looksForTypeAndGender.filter { look in
            selectedCategory.map { look.categories.contains($0) } ?? true
        }
    }

    /// Featured looks for the selected type that are available for the selected gender.
    var featuredLooks: [Look] {
        looksForTypeAndGender.filter(\.isFeatured)
    }

    /// The grid's cards: one per visible look, or in All mode a women's and a men's card interleaved W, M, W, M.
    var visibleCards: [LookCard] { Self.cards(visibleLooks, genders: shownGenders) }

    /// The carousel's cards (alternating genders in All mode).
    var featuredCards: [LookCard] { Self.cards(featuredLooks, genders: shownGenders) }

    /// Categories with at least one look for the current type + gender, in display order.
    var availableCategories: [String] {
        let present = Set(looksForTypeAndGender.flatMap(\.categories))
        let known = Self.categoryOrder.filter(present.contains)
        let unknown = present.subtracting(Self.categoryOrder).sorted()
        return known + unknown
    }

    /// "All · N" first, then each available category.
    var categoryChips: [CategoryChip] {
        let base = looksForTypeAndGender
        let all = CategoryChip(category: nil, title: "All · \(base.count)", count: base.count)
        return [all] + availableCategories.map { category in
            CategoryChip(category: category, title: category, count: base.filter { $0.categories.contains(category) }.count)
        }
    }

    /// Changes whenever the visible results change (used to cross-fade the grid).
    var filterKey: String {
        "\(selectedType.rawValue)-\(selectedGender.rawValue)-\(selectedCategory ?? "all")"
    }

    // MARK: Rules

    /// Cards for `looks` in their order. One gender: one card per look available for it. Several: each gender's
    /// available looks, merged alternately (W, M, W, M…; when one runs out the other continues), so a look available
    /// to both shows its women's card next to its men's card.
    static func cards(_ looks: [Look], genders: [LookGender]) -> [LookCard] {
        let tagged = genders.count > 1
        let lanes = genders.map { gender in
            looks.filter { $0.isAvailable(for: gender) }.map { LookCard(look: $0, gender: gender, tagsGender: tagged) }
        }
        var result: [LookCard] = []
        for index in 0..<(lanes.map(\.count).max() ?? 0) {
            for lane in lanes where index < lane.count { result.append(lane[index]) }
        }
        return result
    }

    /// Keep the category if it still has looks for the new type/gender, otherwise reset to All.
    private func reconcileCategory() {
        if let category = selectedCategory, !availableCategories.contains(category) {
            selectedCategory = nil
        }
    }
}
