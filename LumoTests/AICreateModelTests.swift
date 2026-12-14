import XCTest
@testable import Lumo

final class AICreateModelTests: XCTestCase {
    // MARK: Fixtures

    private func look(
        _ id: String,
        _ type: LookType,
        _ genders: [LookGender],
        _ categories: [String],
        featured: Bool = false
    ) -> Look {
        let samples = Dictionary(uniqueKeysWithValues: genders.map {
            ($0.rawValue, LookSamples(before: "\(id)_\($0.rawValue)_before", after: "\(id)_\($0.rawValue)_after"))
        })
        return Look(
            id: id, title: id, type: type, genders: genders, categories: categories,
            isNew: false, isFeatured: featured, samples: samples
        )
    }

    private lazy var looks: [Look] = [
        look("t-women-glam", .template, [.women], ["Glam", "Trending"], featured: true),
        look("t-men-party", .template, [.men], ["Party"], featured: true),
        look("t-both-film", .template, [.women, .men], ["Film"]),
        look("t-women-travel", .template, [.women], ["Travel"]),
        look("e-women-y2k", .effect, [.women], ["Y2K"], featured: true),
        look("e-men-glam", .effect, [.men], ["Glam"]),
        look("e-both-party", .effect, [.women, .men], ["Party", "Trending"], featured: true),
    ]

    private func ids(_ looks: [Look]) -> Set<String> { Set(looks.map(\.id)) }

    // MARK: Type

    func testDefaultsAreTemplateWomenAll() {
        let model = AICreateModel(looks: looks)
        XCTAssertEqual(model.selectedType, .template)
        XCTAssertEqual(model.selectedGender, .women)
        XCTAssertNil(model.selectedCategory)
    }

    func testTypeFilter() {
        let model = AICreateModel(looks: looks)
        XCTAssertTrue(model.visibleLooks.allSatisfy { $0.type == .template })
        model.selectedType = .effect
        XCTAssertEqual(ids(model.visibleLooks), ["e-women-y2k", "e-both-party"])
    }

    func testFeaturedLooksFollowTypeAndGender() {
        let model = AICreateModel(looks: looks)
        XCTAssertEqual(ids(model.featuredLooks), ["t-women-glam"])
        model.selectedGender = .men
        XCTAssertEqual(ids(model.featuredLooks), ["t-men-party"])
        model.selectedType = .effect
        XCTAssertEqual(ids(model.featuredLooks), ["e-both-party"])
    }

    // MARK: Gender

    func testLooksHiddenWhenNotAvailableForGender() {
        let model = AICreateModel(looks: looks)
        XCTAssertEqual(ids(model.visibleLooks), ["t-women-glam", "t-both-film", "t-women-travel"])
        model.selectedGender = .men
        XCTAssertEqual(ids(model.visibleLooks), ["t-men-party", "t-both-film"])
        model.selectedType = .effect
        XCTAssertEqual(ids(model.visibleLooks), ["e-men-glam", "e-both-party"])
    }

    func testSamplesFollowGender() {
        let both = looks.first { $0.id == "t-both-film" }!
        XCTAssertEqual(both.samples(for: .women)?.after, "t-both-film_women_after")
        XCTAssertEqual(both.samples(for: .men)?.before, "t-both-film_men_before")
        // A look with a single pair falls back to it for the other gender.
        let womenOnly = looks.first { $0.id == "t-women-glam" }!
        XCTAssertEqual(womenOnly.samples(for: .men)?.after, "t-women-glam_women_after")
    }

    // MARK: Category

    func testCategoryFilter() {
        let model = AICreateModel(looks: looks)
        model.selectedCategory = "Glam"
        XCTAssertEqual(ids(model.visibleLooks), ["t-women-glam"])
        model.selectedCategory = "Film"
        XCTAssertEqual(ids(model.visibleLooks), ["t-both-film"])
        model.selectedCategory = nil
        XCTAssertEqual(model.visibleLooks.count, 3)
    }

    func testAllChipCountAndOrder() {
        let model = AICreateModel(looks: looks)
        let chips = model.categoryChips
        XCTAssertEqual(chips.first?.title, "All · 3")
        XCTAssertEqual(chips.first?.count, 3)
        XCTAssertNil(chips.first?.category)
        // Only categories with looks for template + women, in display order.
        XCTAssertEqual(chips.dropFirst().compactMap(\.category), ["Trending", "Glam", "Film", "Travel"])

        model.selectedGender = .men
        XCTAssertEqual(model.categoryChips.first?.title, "All · 2")
        XCTAssertEqual(model.categoryChips.dropFirst().compactMap(\.category), ["Party", "Film"])
    }

    func testAllCountIgnoresSelectedCategory() {
        let model = AICreateModel(looks: looks)
        model.selectedCategory = "Glam"
        XCTAssertEqual(model.categoryChips.first?.title, "All · 3")
    }

    // MARK: Category reset

    func testCategoryKeptWhenStillAvailable() {
        let model = AICreateModel(looks: looks)
        model.selectedCategory = "Film"           // template available to both genders
        model.selectedGender = .men
        XCTAssertEqual(model.selectedCategory, "Film")
    }

    func testCategoryResetWhenGenderHasNone() {
        let model = AICreateModel(looks: looks)
        model.selectedCategory = "Travel"         // women-only template
        model.selectedGender = .men
        XCTAssertNil(model.selectedCategory)
    }

    func testCategoryResetWhenTypeHasNone() {
        let model = AICreateModel(looks: looks)
        model.selectedCategory = "Film"           // no effects in Film
        model.selectedType = .effect
        XCTAssertNil(model.selectedCategory)
    }

    func testCategoryKeptAcrossTypeWhenAvailable() {
        let model = AICreateModel(looks: looks)
        model.selectedCategory = "Trending"       // women template + effect for both genders
        model.selectedType = .effect
        XCTAssertEqual(model.selectedCategory, "Trending")
        XCTAssertEqual(ids(model.visibleLooks), ["e-both-party"])
    }

    // MARK: Bundled catalog

    func testBundledCatalog() {
        let bundle = Bundle(for: AICreateModel.self)
        let catalog = CatalogStore(bundle: bundle)
        XCTAssertEqual(catalog.looks.count, 40)
        XCTAssertEqual(catalog.looks.filter { $0.type == .effect }.count, 21)
        XCTAssertEqual(catalog.looks.filter { $0.type == .template }.count, 19)
        XCTAssertEqual(Set(catalog.looks.map(\.id)).count, catalog.looks.count, "ids must be unique")
        for type in LookType.allCases {
            XCTAssertEqual(catalog.looks.filter { $0.type == type && $0.isFeatured }.count, 2, "\(type) featured")
        }
        for look in catalog.looks {
            XCTAssertTrue(look.categories.allSatisfy(AICreateModel.categoryOrder.contains), look.id)
            XCTAssertFalse(look.genders.isEmpty, look.id)
            for gender in look.genders {
                let samples = look.samples(for: gender)
                XCTAssertNotNil(samples, "\(look.id) \(gender)")
                for name in [samples?.before, samples?.after].compactMap({ $0 }) {
                    XCTAssertNotNil(bundle.url(forResource: name, withExtension: "jpg"), "missing \(name).jpg")
                }
            }
        }
    }

    func testBundleContainsNoPrompts() throws {
        let bundle = Bundle(for: AICreateModel.self)
        XCTAssertNil(bundle.url(forResource: "looks", withExtension: "json"))
        XCTAssertNil(bundle.url(forResource: "prompt", withExtension: "txt"))
        XCTAssertNil(bundle.url(forResource: "prompt_man", withExtension: "txt"))
        XCTAssertNil(bundle.url(forResource: "model", withExtension: "txt"))
        let url = try XCTUnwrap(bundle.url(forResource: "catalog", withExtension: "json"))
        let text = try String(contentsOf: url, encoding: .utf8)
        XCTAssertFalse(text.localizedCaseInsensitiveContains("prompt"))
        XCTAssertFalse(text.localizedCaseInsensitiveContains("nano banana"))
    }

    func testIdsContainNoBrandNames() {
        let catalog = CatalogStore(bundle: Bundle(for: AICreateModel.self))
        let brands = ["canon", "nikon", "kodak", "powershot", "cybershot", "lumicam"]
        for look in catalog.looks {
            for brand in brands {
                XCTAssertFalse(look.id.contains(brand), "\(look.id) contains \(brand)")
                for samples in look.samples.values {
                    XCTAssertFalse(samples.before.contains(brand) || samples.after.contains(brand), "\(look.id) sample")
                }
            }
        }
        XCTAssertNotNil(catalog.look(id: "digicam-g7"))
        XCTAssertNotNil(catalog.look(id: "light-and-colour"))
    }

    // MARK: Sweep timing

    func testSweepTimingRestsOnAfter() {
        let timing = SweepTiming.standard
        XCTAssertEqual(timing.cycle, 5.5, accuracy: 0.0001)
        XCTAssertEqual(timing.progress(at: -1), 1)            // waiting for its wave offset: AFTER
        XCTAssertEqual(timing.progress(at: 0), 1)             // first appearance: AFTER
        XCTAssertEqual(timing.progress(at: 2.0), 1)           // holding AFTER (2.6s)
        XCTAssertEqual(timing.progress(at: 3.1), 0.5, accuracy: 0.0001)   // halfway through the 1.0s sweep to BEFORE
        XCTAssertEqual(timing.progress(at: 3.8), 0)           // holding BEFORE (0.7s)
        XCTAssertEqual(timing.progress(at: 4.9), 0.5, accuracy: 0.0001)   // halfway through the 1.2s sweep back
        XCTAssertEqual(timing.progress(at: 5.5 + 1.0), 1)     // loops, back on AFTER
    }

    func testWaveKeepsAtMostTwoCardsAway() {
        let wave = SweepWave()
        for count in 1...14 {
            var maxAway = 0
            var sawAway = Set<Int>()
            for step in 0..<1200 {   // 60s in 50ms steps
                let time = Double(step) * 0.05
                let away = (0..<count).filter { wave.progress(rank: $0, count: count, time: time) < 0.999 }
                maxAway = max(maxAway, away.count)
                sawAway.formUnion(away)
            }
            XCTAssertLessThanOrEqual(maxAway, 2, "\(count) visible cards")
            XCTAssertEqual(sawAway.count, count, "every visible card gets a turn (\(count) cards)")
        }
    }

    func testWaveRunsInReadingOrder() {
        let wave = SweepWave()
        // At the start everything is on AFTER; card 0 leaves first, card 1 one interval later.
        XCTAssertEqual(wave.progress(rank: 0, count: 6, time: 0), 1)
        let firstAway = wave.startDelay + 0.5
        XCTAssertLessThan(wave.progress(rank: 0, count: 6, time: firstAway), 1)
        XCTAssertEqual(wave.progress(rank: 1, count: 6, time: firstAway), 1)
        XCTAssertLessThan(wave.progress(rank: 1, count: 6, time: firstAway + wave.interval), 1)
        // After the last card it loops back to the first.
        XCTAssertLessThan(wave.progress(rank: 0, count: 6, time: firstAway + 6 * wave.interval), 1)
    }
}
