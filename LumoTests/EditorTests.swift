import UIKit
import XCTest
@testable import Lumo

/// Editor logic: undo/redo, per-filter intensity memory, favourites, category ↔ strip mapping, search.
@MainActor
final class EditorTests: XCTestCase {
    private let catalog = FilterCatalog.shared

    private func session() throws -> EditSession {
        let url = try XCTUnwrap(Bundle.main.urls(forResourcesWithExtension: "jpg", subdirectory: nil)?.first)
        let photo = try XCTUnwrap(FilterPhoto(url: url))
        return EditSession(photo: photo, catalog: catalog, renderPreviews: false)
    }

    private func filter(_ index: Int) -> FilterDefinition { catalog.filters[index] }

    // MARK: Undo / redo

    func testFilterChangeIsOneUndoStep() throws {
        let s = try session()
        XCTAssertFalse(s.canUndo)
        s.select(filter(0))
        s.select(filter(1))
        XCTAssertEqual(s.state.filterId, filter(1).id)
        s.undo()
        XCTAssertEqual(s.state.filterId, filter(0).id)
        s.undo()
        XCTAssertNil(s.state.filterId)
        XCTAssertFalse(s.canUndo)
        XCTAssertTrue(s.canRedo)
        s.redo()
        XCTAssertEqual(s.state.filterId, filter(0).id)
        XCTAssertEqual(s.state.intensity, filter(0).defaultIntensity, accuracy: 0.0001)
    }

    func testSliderRecordsOnlyOnRelease() throws {
        let s = try session()
        s.select(filter(0))
        let stepsAfterSelect = s.history.undoStack.count
        for value in [0.5, 0.42, 0.35, 0.27, 0.2] { s.setIntensity(value) }   // drag ticks
        XCTAssertEqual(s.history.undoStack.count, stepsAfterSelect, "no undo step while dragging")
        s.commitIntensity()                                                                   // release
        XCTAssertEqual(s.history.undoStack.count, stepsAfterSelect + 1)
        s.commitIntensity()                                                                   // no change → nothing
        XCTAssertEqual(s.history.undoStack.count, stepsAfterSelect + 1)
        s.undo()
        XCTAssertEqual(s.state.intensity, filter(0).defaultIntensity, accuracy: 0.0001)
        s.redo()
        XCTAssertEqual(s.state.intensity, 0.2, accuracy: 0.0001)
    }

    func testNewEditClearsRedo() throws {
        let s = try session()
        s.select(filter(0))
        s.undo()
        XCTAssertTrue(s.canRedo)
        s.select(filter(2))
        XCTAssertFalse(s.canRedo)
    }

    func testUndoDepthIsCappedAt30() throws {
        let s = try session()
        for i in 0..<40 { s.select(filter(i % 2)) }
        XCTAssertEqual(s.history.undoStack.count, EditHistory.maxDepth)
        var undone = 0
        while s.canUndo { s.undo(); undone += 1 }
        XCTAssertEqual(undone, 30)
    }

    func testHistoryStruct() {
        var history = EditHistory()
        let a = EditState(filterId: "a", intensity: 0.5), b = EditState(filterId: "b", intensity: 1)
        history.record(.original)
        history.record(a)
        XCTAssertEqual(history.undo(from: b), a)
        XCTAssertEqual(history.redo(from: a), b)
        XCTAssertNil(history.redo(from: b))
    }

    func testIntensityIsRememberedPerFilterAndResetGoesToDefault() throws {
        let s = try session()
        s.select(filter(0))
        s.setIntensity(0.3)
        s.commitIntensity()
        s.select(filter(1))
        XCTAssertEqual(s.state.intensity, filter(1).defaultIntensity, accuracy: 0.0001, "first visit: default")
        s.select(filter(0))
        XCTAssertEqual(s.state.intensity, 0.3, accuracy: 0.0001, "remembered")
        s.resetIntensity()
        XCTAssertEqual(s.state.intensity, filter(0).defaultIntensity, accuracy: 0.0001)
        XCTAssertTrue(s.hasEdits)
        s.select(nil)
        XCTAssertFalse(s.hasEdits)
    }

    // MARK: Favourites

    func testFavouritesPersist() throws {
        let suite = "favourites-test-\(UUID().uuidString)"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }

        let favourites = FavouriteFilters(defaults: defaults)
        XCTAssertTrue(favourites.toggle("coast"))
        XCTAssertTrue(favourites.toggle("mono"))
        XCTAssertEqual(FavouriteFilters(defaults: defaults).ids, ["coast", "mono"], "reloaded from UserDefaults")
        XCTAssertFalse(favourites.toggle("coast"))
        let reloaded = FavouriteFilters(defaults: defaults)
        XCTAssertEqual(reloaded.ids, ["mono"])
        XCTAssertEqual(reloaded.filters(in: catalog).map(\.id), ["mono"])
        favourites.replace(with: ["missing-id", "lilac"])
        XCTAssertEqual(FavouriteFilters(defaults: defaults).filters(in: catalog).map(\.id), ["lilac"], "unknown ids are skipped")
    }

    /// Ids stored by an older catalog (removed or renamed looks) are dropped on load: no crash, no empty star badges.
    func testStaleFavouriteIdsArePruned() throws {
        let suite = "favourites-stale-\(UUID().uuidString)"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        defaults.set(["warmth", "coast", "retired-look", "mono"], forKey: FavouriteFilters.defaultsKey)

        let favourites = FavouriteFilters(defaults: defaults, catalog: catalog)
        XCTAssertEqual(favourites.ids, ["coast", "mono"])
        XCTAssertFalse(favourites.contains("warmth"))
        XCTAssertEqual(defaults.stringArray(forKey: FavouriteFilters.defaultsKey), ["coast", "mono"], "pruned list is saved")
    }

    // MARK: Strip layout

    func testCategoryStripMapping() {
        let layout = FilterStripLayout.byCategory(catalog)
        XCTAssertEqual(layout.items.first?.id, FilterStripLayout.noneID)
        XCTAssertEqual(layout.categories, catalog.categories.filter { !catalog.filters(in: $0).isEmpty })
        XCTAssertEqual(layout.items.count, 1 + layout.categories.reduce(0) { $0 + catalog.filters(in: $1).count })
        XCTAssertEqual(layout.category(ofItem: FilterStripLayout.noneID), layout.categories.first)

        var starts: [Int] = []
        for category in layout.categories {
            guard let first = layout.firstItemID(in: category), let index = layout.index(of: first) else {
                return XCTFail("no first item for \(category)")
            }
            XCTAssertEqual(layout.category(ofItem: first), category, "tab → first item → same tab")
            XCTAssertEqual(layout.items[index].filter?.id, catalog.filters(in: category).first?.id)
            starts.append(index)
        }
        XCTAssertEqual(starts, starts.sorted(), "categories appear in tab order")
        XCTAssertEqual(starts.first, 1, "first category starts right after None")
        // Every item maps back to the category whose section it is in.
        for item in layout.items.dropFirst() {
            XCTAssertEqual(layout.category(ofItem: item.id), item.category)
        }
        XCTAssertEqual(layout.itemID(forFilter: nil), FilterStripLayout.noneID)
        XCTAssertEqual(layout.itemID(forFilter: "mono"), "B&W/mono")
    }

    func testSearchFiltersTheStrip() {
        let layout = FilterStripLayout.list(catalog.search("co"))
        let names = layout.items.compactMap { $0.filter?.name }
        XCTAssertEqual(layout.items.first?.id, FilterStripLayout.noneID, "None stays first")
        XCTAssertTrue(names.contains("Coral"))
        XCTAssertTrue(names.contains("Night Colors"))
        XCTAssertTrue(names.allSatisfy { $0.localizedCaseInsensitiveContains("co") })
        XCTAssertLessThan(names.count, catalog.filters.count)
        XCTAssertEqual(FilterStripLayout.list(catalog.search("qqq")).items.count, 1)
        XCTAssertEqual(FilterStripLayout.list(catalog.search("")).items.count, catalog.filters.count + 1)
    }

    // MARK: Name fit

    /// Every name fits the plate inside the 64pt thumbnail (58pt wide) on one line at ≥ 0.75 scale
    /// (selected = semibold, the widest), so it shrinks but never truncates.
    func testNamesFitThumbnailCaption() throws {
        XCTAssertEqual(FilterStrip.thumbSize, CGSize(width: 64, height: 84))
        let font = try XCTUnwrap(UIFont(name: "Geist-SemiBold", size: 12 * FilterStrip.captionMinScale))
        let width = FilterStrip.captionWidth
        var widest = ("", CGFloat(0))
        for filter in catalog.filters {
            let needed = (filter.name as NSString).size(withAttributes: [.font: font]).width
            XCTAssertLessThanOrEqual(needed, width, "\(filter.name) needs \(needed)pt")
            if needed > widest.1 { widest = (filter.name, needed) }
        }
        print(String(format: "CAPTION_FIT widest %@ %.1fpt of %.0fpt", widest.0, widest.1, width))
    }
}
