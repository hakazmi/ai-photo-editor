import Foundation

/// Loads `catalog.json` once and serves the looks.
final class CatalogStore {
    static let shared = CatalogStore()

    let looks: [Look]
    private let byID: [String: Look]

    init(looks: [Look]) {
        self.looks = looks
        self.byID = Dictionary(looks.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
    }

    convenience init(bundle: Bundle = .main) {
        self.init(looks: Self.loadCatalog(from: bundle))
    }

    func look(id: String) -> Look? {
        byID[id]
    }

    private struct CatalogFile: Decodable {
        let looks: [Look]
    }

    static func loadCatalog(from bundle: Bundle) -> [Look] {
        guard let url = bundle.url(forResource: "catalog", withExtension: "json") else {
            assertionFailure("catalog.json missing from bundle")
            return []
        }
        do {
            return try JSONDecoder().decode(CatalogFile.self, from: Data(contentsOf: url)).looks
        } catch {
            assertionFailure("catalog.json failed to decode: \(error)")
            return []
        }
    }
}
