import Foundation

/// The editor's filter strip as one continuous list: "None", then every category's filters in catalog order
/// (a filter in two categories appears in both). Maps category tabs ↔ strip items both ways.
struct FilterStripLayout: Equatable {
    struct Item: Identifiable, Hashable {
        /// Unique within the strip: "none", or "<category>/<filter id>".
        let id: String
        let filter: FilterDefinition?
        /// Category section the item belongs to (nil for "None" and flat lists).
        let category: String?
    }

    static let noneID = "none"

    let items: [Item]
    /// Categories with at least one item, in strip order.
    let categories: [String]

    /// "None" + each category's filters, in category order.
    static func byCategory(_ catalog: FilterCatalog) -> FilterStripLayout {
        var items = [Item(id: noneID, filter: nil, category: nil)]
        var categories: [String] = []
        for category in catalog.categories {
            let filters = catalog.filters(in: category)
            guard !filters.isEmpty else { continue }
            categories.append(category)
            items += filters.map { Item(id: "\(category)/\($0.id)", filter: $0, category: category) }
        }
        return FilterStripLayout(items: items, categories: categories)
    }

    /// "None" + a flat list (favourites, search results).
    static func list(_ filters: [FilterDefinition]) -> FilterStripLayout {
        FilterStripLayout(items: [Item(id: noneID, filter: nil, category: nil)]
            + filters.map { Item(id: "list/\($0.id)", filter: $0, category: nil) }, categories: [])
    }

    /// Item to scroll to for a category tab.
    func firstItemID(in category: String) -> String? {
        items.first { $0.category == category }?.id
    }

    /// Category tab to highlight when `id` is the leading visible item ("None" → the first category).
    func category(ofItem id: String) -> String? {
        guard let item = items.first(where: { $0.id == id }) else { return nil }
        return item.category ?? categories.first
    }

    func index(of id: String) -> Int? {
        items.firstIndex { $0.id == id }
    }

    /// The item showing a filter (its first appearance; "None" for nil).
    func itemID(forFilter filterId: String?) -> String? {
        guard let filterId else { return Self.noneID }
        return items.first { $0.filter?.id == filterId }?.id
    }
}
