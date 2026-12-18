import XCTest
@testable import Lumo

/// Home's All | Women | Men filter: the interleaved cards and the saved choice.
final class HomeGenderTests: XCTestCase {
    private var defaults: UserDefaults!
    private let suite = "HomeGenderTests"

    override func setUp() {
        super.setUp()
        UserDefaults().removePersistentDomain(forName: suite)
        defaults = UserDefaults(suiteName: suite)
        LookAvailability.shared.reset()
    }

    override func tearDown() {
        UserDefaults().removePersistentDomain(forName: suite)
        super.tearDown()
    }

    private func look(_ id: String, _ genders: [LookGender], _ categories: [String], featured: Bool = false,
                      titleMen: String? = nil) -> Look {
        let samples = Dictionary(uniqueKeysWithValues: genders.map {
            ($0.rawValue, LookSamples(before: "\(id)_\($0.rawValue)_before", after: "\(id)_\($0.rawValue)_after"))
        })
        return Look(id: id, title: id, titleMen: titleMen, type: .template, genders: genders, categories: categories,
                    isNew: false, isFeatured: featured, samples: samples)
    }

    private lazy var looks: [Look] = [
        look("city", [.women, .men], ["Travel"], featured: true, titleMen: "City Boy"),
        look("glam", [.women], ["Glam"], featured: true),
        look("film", [.women, .men], ["Film", "Travel"], featured: true),
        look("party", [.men], ["Party"]),
    ]

    private func labels(_ cards: [LookCard]) -> [String] { cards.map { "\($0.look.id).\($0.gender == .women ? "W" : "M")" } }

    // MARK: Interleaving

    func testAllInterleavesWomenAndMen() {
        let model = AICreateModel(looks: looks)
        model.selectedGender = .all
        // Women lane: city, glam, film. Men lane: city, film, party. Merged W, M, W, M…
        XCTAssertEqual(labels(model.visibleCards), ["city.W", "city.M", "glam.W", "film.M", "film.W", "party.M"])
        XCTAssertEqual(model.visibleCards.map(\.gender), [.women, .men, .women, .men, .women, .men])
    }

    func testAllUsesGenderTitlesAndTaggedIdentifiers() {
        let model = AICreateModel(looks: looks)
        model.selectedGender = .all
        let city = model.visibleCards.prefix(2)
        XCTAssertEqual(city.map(\.title), ["city", "City Boy"])
        XCTAssertEqual(city.map(\.accessibilityID), ["lookCard.city.women", "lookCard.city.men"])
        XCTAssertEqual(Set(model.visibleCards.map(\.id)).count, model.visibleCards.count, "card ids are unique")
    }

    func testAllCountsLooksNotCards() {
        let model = AICreateModel(looks: looks)
        model.selectedGender = .all
        XCTAssertEqual(model.categoryChips.first?.title, "All · 4")
        XCTAssertEqual(model.categoryChips.first { $0.category == "Travel" }?.count, 2)
        model.selectedCategory = "Travel"
        XCTAssertEqual(labels(model.visibleCards), ["city.W", "city.M", "film.W", "film.M"])
    }

    func testAllFeaturedAlternates() {
        let model = AICreateModel(looks: looks)
        model.selectedGender = .all
        XCTAssertEqual(labels(model.featuredCards), ["city.W", "city.M", "glam.W", "film.M", "film.W"])
    }

    func testSingleGenderUnchanged() {
        let model = AICreateModel(looks: looks)
        model.selectedGender = .men
        XCTAssertEqual(labels(model.visibleCards), ["city.M", "film.M", "party.M"])
        XCTAssertEqual(model.visibleCards.map(\.accessibilityID), ["lookCard.city", "lookCard.film", "lookCard.party"])
        XCTAssertEqual(model.categoryChips.first?.title, "All · 3")
    }

    func testAllRespectsServerAvailability() {
        LookAvailability.shared.apply([CatalogLookInfo(id: "city", kind: "template", genders: ["women"], cost: 1)])
        defer { LookAvailability.shared.reset() }
        let model = AICreateModel(looks: looks)
        model.selectedGender = .all
        XCTAssertEqual(labels(model.visibleCards), ["city.W"])
    }

    // MARK: Saved choice

    func testNoSavedChoiceDefaultsToAll() {
        let model = AICreateModel(looks: looks, preference: HomeGenderPreference(defaults: defaults))
        XCTAssertEqual(model.selectedGender, .all)
    }

    func testChoiceIsSavedAndRestored() {
        let preference = HomeGenderPreference(defaults: defaults)
        AICreateModel(looks: looks, preference: preference).selectedGender = .men
        XCTAssertEqual(AICreateModel(looks: looks, preference: preference).selectedGender, .men)
        preference.save(.women)   // onboarding's answer
        XCTAssertEqual(AICreateModel(looks: looks, preference: preference).selectedGender, .women)
    }

    /// DEBUG `-screen` launches and previews use a model without a preference: changes aren't saved.
    func testWithoutPreferenceNothingIsSaved() {
        let saved = UserDefaults.standard.string(forKey: HomeGenderPreference.key)
        let model = AICreateModel(looks: looks)
        model.selectedGender = model.selectedGender == .men ? .women : .men
        XCTAssertEqual(UserDefaults.standard.string(forKey: HomeGenderPreference.key), saved)
    }
}
