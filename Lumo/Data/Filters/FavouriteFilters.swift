import Foundation
import Observation

/// Favourite filter ids (most recently added last), persisted in UserDefaults.
@MainActor
@Observable
final class FavouriteFilters {
    static let shared = FavouriteFilters()
    static let defaultsKey = "favouriteFilterIds"

    private(set) var ids: [String]
    @ObservationIgnored private let defaults: UserDefaults

    /// `catalog` drops stored ids of filters that no longer exist (renamed or removed looks), so they never
    /// show as empty favourites or star badges.
    init(defaults: UserDefaults = .standard, catalog: FilterCatalog? = .shared) {
        self.defaults = defaults
        let stored = defaults.stringArray(forKey: Self.defaultsKey) ?? []
        ids = catalog.map { catalog in stored.filter { catalog.filter(id: $0) != nil } } ?? stored
        if ids != stored { defaults.set(ids, forKey: Self.defaultsKey) }
        #if DEBUG
        // `-favourites id,id` seeds the list (simulator screenshots, UI tests).
        if defaults == .standard, let seeded = DebugLaunch.value(for: "favourites") {
            replace(with: seeded.split(separator: ",").map(String.init))
        }
        #endif
    }

    func contains(_ id: String) -> Bool { ids.contains(id) }

    /// Removes ids that `catalog` doesn't know (call after the catalog changes).
    func prune(to catalog: FilterCatalog) {
        let valid = ids.filter { catalog.filter(id: $0) != nil }
        if valid != ids { ids = valid; defaults.set(ids, forKey: Self.defaultsKey) }
    }

    /// Adds or removes `id`; returns true when it is now a favourite.
    @discardableResult
    func toggle(_ id: String) -> Bool {
        let added: Bool
        if let index = ids.firstIndex(of: id) {
            ids.remove(at: index)
            added = false
        } else {
            ids.append(id)
            added = true
        }
        defaults.set(ids, forKey: Self.defaultsKey)
        return added
    }

    func replace(with newIds: [String], catalog: FilterCatalog? = .shared) {
        ids = newIds.filter { id in !id.isEmpty && (catalog?.filter(id: id) != nil || catalog == nil) }
        defaults.set(ids, forKey: Self.defaultsKey)
    }

    /// Favourite filters that still exist, in the order they were added.
    func filters(in catalog: FilterCatalog) -> [FilterDefinition] {
        ids.compactMap(catalog.filter(id:))
    }
}
