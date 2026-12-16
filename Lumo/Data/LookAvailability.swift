import Foundation
import Observation

/// Which genders the server can make each look for (`GET /v1/looks`: ids, kinds, genders, cost; no prompts, models
/// or references). A look whose prompt for a gender is missing on the server is hidden for that gender on Home and
/// refused on Look Detail. Until the list has loaded (offline, mock world) the bundled catalog decides.
@Observable
final class LookAvailability {
    static let shared = LookAvailability()

    /// Empty until loaded.
    private(set) var serverGenders: [String: Set<LookGender>] = [:]

    var isLoaded: Bool { !serverGenders.isEmpty }

    func allows(_ lookId: String, _ gender: LookGender) -> Bool {
        guard isLoaded else { return true }
        return serverGenders[lookId]?.contains(gender) ?? false   // unknown to the server: not offered
    }

    func apply(_ looks: [CatalogLookInfo]) {
        guard !looks.isEmpty else { return }
        serverGenders = Dictionary(looks.map { ($0.id, Set($0.genders.compactMap(LookGender.init(rawValue:)))) },
                                   uniquingKeysWith: { first, _ in first })
    }

    /// Live world: refresh from the server (best effort; keeps the last list on failure).
    func refresh(from backend: BackendService?) async {
        guard let backend, let looks = try? await backend.looks() else { return }
        await MainActor.run { apply(looks) }
    }

    #if DEBUG
    func reset() { serverGenders = [:] }
    #endif
}
