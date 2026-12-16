import XCTest
@testable import Lumo

/// B5: gender availability from `GET /v1/looks` hides a gender whose prompt the server doesn't have.
@MainActor
final class LookAvailabilityTests: XCTestCase {
    override func tearDown() {
        LookAvailability.shared.reset()
        super.tearDown()
    }

    func testBundledCatalogDecidesUntilTheServerListLoads() throws {
        let look = try XCTUnwrap(CatalogStore.shared.looks.first { $0.genders.contains(.men) })
        XCTAssertFalse(LookAvailability.shared.isLoaded)
        XCTAssertTrue(look.isAvailable(for: .men))
    }

    func testServerListHidesAMissingGenderAndUnknownLooks() throws {
        let looks = CatalogStore.shared.looks
        let womenOnly = try XCTUnwrap(looks.first { $0.genders.contains(.men) })
        let other = try XCTUnwrap(looks.first { $0.id != womenOnly.id })
        LookAvailability.shared.apply([
            CatalogLookInfo(id: womenOnly.id, kind: "effect", genders: ["women"], cost: 1),
            CatalogLookInfo(id: other.id, kind: other.type == .effect ? "effect" : "template", genders: ["women", "men"], cost: 1),
        ])
        XCTAssertTrue(womenOnly.isAvailable(for: .women))
        XCTAssertFalse(womenOnly.isAvailable(for: .men), "no men's prompt on the server: hidden")
        XCTAssertTrue(other.isAvailable(for: .men))
        let unknown = try XCTUnwrap(looks.first { $0.id != womenOnly.id && $0.id != other.id })
        XCTAssertFalse(unknown.isAvailable(for: .women), "a look the server doesn't list isn't offered")

        let model = AICreateModel(looks: looks)
        model.selectedType = womenOnly.type
        model.selectedGender = .men
        XCTAssertFalse(model.looksForTypeAndGender.contains { $0.id == womenOnly.id }, "Home hides it for men")
    }

    func testRefreshFromTheBackend() async throws {
        let backend = FakeBackend()
        let id = try XCTUnwrap(CatalogStore.shared.looks.first?.id)
        await backend.setCatalogLooks([CatalogLookInfo(id: id, kind: "effect", genders: ["women"], cost: 1)])
        await LookAvailability.shared.refresh(from: backend)
        XCTAssertEqual(LookAvailability.shared.serverGenders[id], [.women])
        await LookAvailability.shared.refresh(from: nil)   // mock world / offline: keeps the last list
        XCTAssertTrue(LookAvailability.shared.isLoaded)
    }

    func testLooksResponseDecodes() throws {
        let data = Data(#"{"looks":[{"id":"night-flash","kind":"effect","genders":["women","men"],"cost":1}]}"#.utf8)
        struct List: Decodable { let looks: [CatalogLookInfo] }
        let list = try APIClient.decoder.decode(List.self, from: data)
        XCTAssertEqual(list.looks, [CatalogLookInfo(id: "night-flash", kind: "effect", genders: ["women", "men"], cost: 1)])
    }
}
