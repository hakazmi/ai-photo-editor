import ImageIO
import UIKit
import XCTest
@testable import Lumo

/// filters.json integrity, brand/reference hygiene and the "nothing from local-filters/ is bundled" guard.
final class FilterCatalogTests: XCTestCase {
    private let catalog = FilterCatalog.shared
    private let banned = ["kodak", "fuji", "portra", "velvia", "ektachrome", "neopan", "polaroid", "cinestill",
                          "ilford", "agfa", "kodachrome", "provia",
                          "brownie", "premiere", "gold 200", "gold200", "porta"]
    private let allowedCategories = ["Popular", "Film", "Instant", "Bright", "Dark", "B&W", "Warm", "Vintage", "Cool",
                                     "Autumn", "Retro", "Cinematic", "Pop", "Travel", "Imported"]

    /// Repo root, found from this source file (the simulator can read the host file system).
    private var repoRoot: URL {
        URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
    }

    func testEveryFilterHasAValidLUT() throws {
        XCTAssertFalse(catalog.filters.isEmpty)
        XCTAssertEqual(Set(catalog.filters.map(\.id)).count, catalog.filters.count, "unique ids")
        for filter in catalog.filters {
            XCTAssertTrue((0...1).contains(filter.defaultIntensity), filter.id)
            let name = (filter.lut as NSString).deletingPathExtension
            let url = try XCTUnwrap(Bundle.main.url(forResource: name, withExtension: "png"), "missing \(filter.lut)")
            let source = try XCTUnwrap(CGImageSourceCreateWithURL(url as CFURL, nil))
            let image = try XCTUnwrap(CGImageSourceCreateImageAtIndex(source, 0, nil))
            XCTAssertEqual(image.width, 512, filter.id)
            XCTAssertEqual(image.height, 512, filter.id)
        }
    }

    func testCategoriesAndOrder() {
        XCTAssertEqual(catalog.categories.first, "Popular")
        for category in catalog.categories {
            XCTAssertTrue(allowedCategories.contains(category), category)
            XCTAssertFalse(catalog.filters(in: category).isEmpty, "\(category) is empty")
        }
        for filter in catalog.filters {
            XCTAssertTrue((1...2).contains(filter.categories.count), filter.id)
            if filter.categories.count == 2 { XCTAssertTrue(filter.categories.contains("Popular"), filter.id) }
        }
        // Fitted filters lead Popular, in the reference app's order.
        XCTAssertEqual(catalog.filters(in: "Popular").prefix(4).map(\.id), ["coast", "reel", "lilac", "bask"])
        XCTAssertEqual(catalog.filter(id: "reel")?.defaultIntensity ?? 0, 0.35, accuracy: 0.001)
    }

    /// Ids (= LUT file names) never contain a brand word. Display names may, only for the reference/fallback pairs in
    /// fit_config.json while "useReferenceBrandNames" is true, and then only as that filter's referenceName.
    func testNoBrandWordsInNamesOrIds() {
        let config = brandConfig()
        for filter in catalog.filters {
            for word in banned {
                XCTAssertFalse(filter.id.lowercased().contains(word), "id \(filter.id) contains \(word)")
                guard filter.name.lowercased().contains(word) else { continue }
                XCTAssertTrue(config.useBrandNames && config.pairs[filter.id]?.reference == filter.name,
                              "\(filter.name) contains \(word) but isn't an enabled reference name")
            }
        }
    }

    /// The catalog built with the switch OFF (every pair shows its fallback) has no brand word in any display name,
    /// no duplicate names, the same ids, and every name fits the thumbnail caption.
    func testBrandFreeCatalogHasNoBrandWords() throws {
        let config = brandConfig()
        guard !config.pairs.isEmpty else { throw XCTSkip("no local-filters/fit_config.json") }
        let url = try XCTUnwrap(Bundle.main.url(forResource: "filters", withExtension: "json"))
        var json = try XCTUnwrap(JSONSerialization.jsonObject(with: Data(contentsOf: url)) as? [String: Any])
        let entries = try XCTUnwrap(json["filters"] as? [[String: Any]])
        json["filters"] = entries.map { entry -> [String: Any] in
            var entry = entry
            if let id = entry["id"] as? String, let pair = config.pairs[id] { entry["name"] = pair.fallback }
            return entry
        }
        let brandFree = FilterCatalog(data: try JSONSerialization.data(withJSONObject: json))
        XCTAssertEqual(brandFree.filters.map(\.id), catalog.filters.map(\.id))
        for filter in brandFree.filters {
            for word in banned { XCTAssertFalse(filter.name.lowercased().contains(word), "\(filter.name) contains \(word)") }
        }
        assertUniqueNames(brandFree)
        assertNamesFitCaption(brandFree)
    }

    func testDisplayNamesAreUnique() {
        assertUniqueNames(catalog)
    }

    private func assertUniqueNames(_ catalog: FilterCatalog, file: StaticString = #filePath, line: UInt = #line) {
        let names = catalog.filters.map { $0.name.lowercased() }
        XCTAssertEqual(Set(names).count, names.count, "duplicate names: \(names.filter { n in names.filter { $0 == n }.count > 1 })",
                       file: file, line: line)
    }

    /// Same measure as EditorTests.testNamesFitThumbnailCaption (selected name = semibold, at the minimum scale,
    /// on the plate inside the thumbnail).
    private func assertNamesFitCaption(_ catalog: FilterCatalog) {
        guard let font = UIFont(name: "Geist-SemiBold", size: 12 * FilterStrip.captionMinScale) else {
            return XCTFail("Geist not registered")
        }
        for filter in catalog.filters {
            let needed = (filter.name as NSString).size(withAttributes: [.font: font]).width
            XCTAssertLessThanOrEqual(needed, FilterStrip.captionWidth, "\(filter.name) needs \(needed)pt")
        }
    }

    private struct BrandConfig {
        var useBrandNames = false
        var pairs: [String: (reference: String, fallback: String)] = [:]   // filter id -> names
    }

    /// local-filters/fit_config.json: the "useReferenceBrandNames" switch and the reference/fallback name pairs.
    private func brandConfig() -> BrandConfig {
        var result = BrandConfig()
        let url = repoRoot.appendingPathComponent("local-filters/fit_config.json")
        guard let data = try? Data(contentsOf: url),
              let config = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else { return result }
        result.useBrandNames = config["useReferenceBrandNames"] as? Bool ?? false
        for case let entry as [String: Any] in config.values {
            if let id = entry["id"] as? String, let reference = entry["referenceName"] as? String,
               let fallback = entry["fallbackName"] as? String {
                result.pairs[id] = (reference, fallback)
            }
        }
        return result
    }

    /// Reference filter names (from local-filters/work/reference.json, when present) never reach the app.
    func testNoReferenceNamesInFilters() throws {
        let url = repoRoot.appendingPathComponent("local-filters/work/reference.json")
        guard let data = try? Data(contentsOf: url) else { throw XCTSkip("no extracted reference data") }
        let json = try XCTUnwrap(JSONSerialization.jsonObject(with: data) as? [String: Any])
        let references = (json["references"] as? [[String: Any]]) ?? []
        let names = references.flatMap { [$0["name"], $0["ocrName"]].compactMap { $0 as? String } }
        let strip = (json["stripOrder"] as? [String]) ?? []
        XCTAssertFalse(names.isEmpty)
        try assertNotInApp(Set((names + strip).map(Self.normalised)), source: "reference.json")
    }

    /// The reference screenshots' FILE NAMES (the reference filter names) never appear as filter ids, LUT files or
    /// bundled file names. They may appear as display names only where the owner approved that name
    /// (`"approvedDisplayName": true` in local-filters/fit_config.json). Category names are the reference strip's.
    func testNoReferenceFileNamesInFiltersOrBundle() throws {
        let folder = repoRoot.appendingPathComponent("local-filters/reference/screenshots")
        guard let files = try? FileManager.default.contentsOfDirectory(atPath: folder.path) else {
            throw XCTSkip("no reference screenshots")
        }
        let stems = files.filter { !$0.hasPrefix(".") }
            .map { ($0 as NSString).deletingPathExtension }
            .map { $0.replacingOccurrences(of: #"\s+\d+$"#, with: "", options: .regularExpression) }
        XCTAssertGreaterThan(stems.count, 10)
        try assertNotInApp(Set(stems.map(Self.normalised)), source: "screenshot file names")
    }

    private static func normalised(_ s: String) -> String {
        s.folding(options: [.diacriticInsensitive, .caseInsensitive], locale: nil)
            .lowercased()
            .components(separatedBy: CharacterSet.alphanumerics.inverted).filter { !$0.isEmpty }
            .joined(separator: " ")
    }

    /// Display names the owner approved even though they match a reference name (normalised): "approvedDisplayName"
    /// entries, every fallbackName, and the referenceNames while "useReferenceBrandNames" is true.
    private func approvedDisplayNames() -> Set<String> {
        let url = repoRoot.appendingPathComponent("local-filters/fit_config.json")
        guard let data = try? Data(contentsOf: url),
              let config = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else { return [] }
        let useBrandNames = config["useReferenceBrandNames"] as? Bool ?? false
        var names: [String] = []
        for case let entry as [String: Any] in config.values {
            if entry["approvedDisplayName"] as? Bool == true, let name = entry["name"] as? String { names.append(name) }
            if let fallback = entry["fallbackName"] as? String { names.append(fallback) }
            if useBrandNames, let reference = entry["referenceName"] as? String { names.append(reference) }
        }
        return Set(names.map(Self.normalised))
    }

    private func assertNotInApp(_ references: Set<String>, source: String) throws {
        let references = references.filter { !$0.isEmpty }
        let approved = approvedDisplayNames()
        // filters.json: every filter's id, name and LUT file.
        let url = try XCTUnwrap(Bundle.main.url(forResource: "filters", withExtension: "json"))
        let json = try XCTUnwrap(JSONSerialization.jsonObject(with: Data(contentsOf: url)) as? [String: Any])
        let entries = try XCTUnwrap(json["filters"] as? [[String: Any]])
        XCTAssertEqual(entries.count, catalog.filters.count)
        for entry in entries {
            for key in ["id", "name", "lut"] {
                let value = Self.normalised(((entry[key] as? String) ?? "") .replacingOccurrences(of: ".png", with: ""))
                if key == "name", approved.contains(value) { continue }
                XCTAssertFalse(references.contains(value), "\(source): '\(value)' is the \(key) of a filter in filters.json")
            }
        }
        // Catalog (UI + accessibility labels "Filter <name>").
        for filter in catalog.filters {
            let name = Self.normalised(filter.name)
            if !approved.contains(name) {
                XCTAssertFalse(references.contains(name), "\(source): filter name \(filter.name) (not approved)")
            }
            let referenceWords = Set(references.flatMap { $0.split(separator: " ").map(String.init) })
            XCTAssertFalse(referenceWords.contains(Self.normalised(filter.id)), "\(source): filter id \(filter.id) is a reference word")
            XCTAssertFalse(references.contains(Self.normalised(filter.id)), "\(source): filter id \(filter.id)")
        }
        // Every file name in Lumo.app.
        let enumerator = try XCTUnwrap(FileManager.default.enumerator(at: Bundle.main.bundleURL, includingPropertiesForKeys: nil))
        for case let file as URL in enumerator {
            let stem = Self.normalised(file.deletingPathExtension().lastPathComponent)
            XCTAssertFalse(references.contains(stem), "\(source): bundled file \(file.lastPathComponent)")
        }
    }

    /// Nothing from local-filters/ (reference screenshots, original.jpg, crops, mapping, .cube files) is in Lumo.app.
    func testBundleContainsNothingFromLocalFilters() throws {
        let bundleURL = Bundle.main.bundleURL
        let enumerator = try XCTUnwrap(FileManager.default.enumerator(at: bundleURL, includingPropertiesForKeys: nil))
        let forbiddenNames: Set = ["original.jpg", "reference.json", "mapping.json", "fit_config.json", "README.md"]
        let local = repoRoot.appendingPathComponent("local-filters")
        let localNames = Set((FileManager.default.enumerator(atPath: local.path)?.allObjects as? [String] ?? [])
            .map { ($0 as NSString).lastPathComponent }
            .filter { !$0.hasPrefix(".") && $0.contains(".") })
        var files = 0
        for case let url as URL in enumerator {
            files += 1
            let name = url.lastPathComponent
            XCTAssertFalse(forbiddenNames.contains(name), "bundled \(name)")
            XCTAssertFalse(localNames.contains(name), "bundled \(name) from local-filters/")
            XCTAssertNotEqual(url.pathExtension.lowercased(), "cube", "bundled \(name)")
            XCTAssertFalse(url.path.contains("local-filters"), url.path)
        }
        XCTAssertGreaterThan(files, 40)
    }

    func testSearchByName() {
        XCTAssertEqual(catalog.search("AMALFI").map(\.id), ["coast"])
        XCTAssertEqual(catalog.search("neo").map(\.name), ["Neopan", "Neon"])
        XCTAssertEqual(catalog.search("night col").map(\.name), ["Night Colors"])
        XCTAssertEqual(catalog.search("35").map(\.name), ["35mm"])
        // "Cinematic" is both a filter (id scope, Travel) and a category: search finds only the filter.
        XCTAssertEqual(catalog.search("cinematic").map(\.id), ["scope"])
        XCTAssertFalse(catalog.filters(in: "Cinematic").map(\.id).contains("scope"))
        XCTAssertEqual(catalog.search("  ").count, catalog.filters.count)
        XCTAssertTrue(catalog.search("zzz").isEmpty)
        XCTAssertEqual(catalog.search("portra").map(\.id), ["linen", "toast"])
    }
}
