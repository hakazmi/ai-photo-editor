import Foundation
import Observation

/// One chip in the category row. `category == nil` is "All".
struct CategoryChip: Identifiable, Hashable {
    let category: String?
    let title: String
    let count: Int

    var id: String { category ?? "__all__" }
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
        didSet { reconcileCategory() }
    }

    /// nil = All.
    var selectedCategory: String?

    init(looks: [Look]) {
        self.looks = looks
    }

    // MARK: Derived

    /// The selected gender as a catalog gender.
    var lookGender: LookGender { Self.lookGender(for: selectedGender) }

    /// Looks of the selected type that are available for the selected gender, any category.
    var looksForTypeAndGender: [Look] {
        looks.filter { $0.type == selectedType && $0.isAvailable(for: lookGender) }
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

    static func lookGender(for option: GenderOption) -> LookGender {
        switch option {
        case .women: .women
        case .men: .men
        }
    }

    /// Keep the category if it still has looks for the new type/gender, otherwise reset to All.
    private func reconcileCategory() {
        if let category = selectedCategory, !availableCategories.contains(category) {
            selectedCategory = nil
        }
    }
}
