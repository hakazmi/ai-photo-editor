import XCTest
@testable import Lumo

/// Gendered display titles: `titleMen` replaces the title only when Men is selected; ids never change.
final class LookTitleTests: XCTestCase {
    private func look(_ id: String) throws -> Look { try XCTUnwrap(CatalogStore.shared.look(id: id)) }

    func testMenTitleOnlyForMen() throws {
        let expected = ["city-girl": ("City Girl", "City Boy"),
                        "country-girl": ("Country Girl", "Country Boy"),
                        "island-girl": ("Island Girl", "Island Boy")]
        for (id, titles) in expected {
            let look = try look(id)
            XCTAssertEqual(look.id, id, "ids stay unchanged")
            XCTAssertEqual(look.title(for: .women), titles.0)
            XCTAssertEqual(look.title(for: .men), titles.1)
            XCTAssertEqual(look.accessibilityText(for: .men), "\(titles.1), \(look.type.singularTitle)")
        }
    }

    func testLooksWithoutMenTitleKeepTheirTitle() throws {
        let look = try look("night-flash")
        XCTAssertNil(look.titleMen)
        XCTAssertEqual(look.title(for: .men), look.title)
        XCTAssertEqual(look.title(for: .women), look.title)
    }

    func testDecodesWithAndWithoutTitleMen() throws {
        let json = #"{"id":"a","title":"A Girl","type":"template","genders":["women","men"],"categories":[],"isNew":false,"isFeatured":false,"samples":{}}"#
        let plain = try JSONDecoder().decode(Look.self, from: Data(json.utf8))
        XCTAssertEqual(plain.title(for: .men), "A Girl")
        let withMen = try JSONDecoder().decode(Look.self, from: Data(json.replacingOccurrences(of: #""title":"A Girl","#, with: #""title":"A Girl","titleMen":"A Boy","#).utf8))
        XCTAssertEqual(withMen.title(for: .men), "A Boy")
        XCTAssertEqual(withMen.title(for: .women), "A Girl")
    }

    func testCreationUsesItsSavedGender() {
        let now = Date()
        let men = Creation(jobId: "m", lookId: "city-girl", lookName: "City Girl", lookKind: .template, gender: .men, createdAt: now)
        let women = Creation(jobId: "w", lookId: "city-girl", lookName: "City Girl", lookKind: .template, gender: .women, createdAt: now)
        let gone = Creation(jobId: "g", lookId: "removed-look", lookName: "Old Name", lookKind: .template, gender: .men, createdAt: now)
        XCTAssertEqual(men.displayName, "City Boy", "an older Men creation shows the men's title")
        XCTAssertEqual(women.displayName, "City Girl", "Women creations keep the women's title")
        XCTAssertEqual(gone.displayName, "Old Name", "a look no longer in the catalog keeps the stored name")
    }
}
