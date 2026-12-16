import Foundation
import Observation

/// The AI consent (Apple guideline 5.1.2(i)): asked once, before the first photo is ever sent for an AI look.
/// Stored on the phone with the text version and time, and on the server (`PUT /v1/me/consent`), which refuses jobs
/// without it. Bump `currentVersion` when the consent text changes: everyone is asked again.
/// AI entry points call `whenGiven { … }`: it runs the action now, or shows the consent sheet (RootView) and runs it
/// after "Agree". "Not now" drops the action; the next AI attempt asks again. Filters and Adjust never ask.
@MainActor
@Observable
final class AIConsent {
    static let currentVersion = 1
    static let versionKey = "aiConsent.version"
    static let atKey = "aiConsent.at"

    /// An AI action waiting for the answer; the consent sheet shows while it's set.
    struct Request: Identifiable {
        let id = UUID()
        let action: @MainActor () -> Void
    }

    private(set) var version: Int?
    private(set) var agreedAt: Date?
    var request: Request?

    @ObservationIgnored var backend: BackendService?
    @ObservationIgnored private let defaults: UserDefaults?
    @ObservationIgnored private let now: () -> Date

    init(defaults: UserDefaults? = .standard, now: @escaping () -> Date = Date.init) {
        self.defaults = defaults
        self.now = now
        version = defaults?.object(forKey: Self.versionKey) as? Int
        agreedAt = (defaults?.object(forKey: Self.atKey) as? Double).map(Date.init(timeIntervalSince1970:))
    }

    /// The current text was agreed to.
    var isGiven: Bool { version == Self.currentVersion }

    func whenGiven(_ action: @escaping @MainActor () -> Void) {
        if isGiven { action() } else { request = Request(action: action) }
    }

    /// "Agree": saved here and sent to the server; the waiting action runs.
    func agree() {
        let when = now()
        version = Self.currentVersion
        agreedAt = when
        defaults?.set(Self.currentVersion, forKey: Self.versionKey)
        defaults?.set(when.timeIntervalSince1970, forKey: Self.atKey)
        let action = request?.action
        request = nil
        Task { _ = await push() }
        action?()
    }

    /// "Not now": the AI action doesn't run.
    func notNow() {
        request = nil
    }

    /// Profile → Privacy → Withdraw consent: cleared here and on the server; AI features ask again next time.
    func withdraw() {
        version = nil
        agreedAt = nil
        defaults?.removeObject(forKey: Self.versionKey)
        defaults?.removeObject(forKey: Self.atKey)
        let backend = backend
        Task { _ = try? await backend?.withdrawConsent() }
    }

    /// Sends the stored consent to the server. True when the server has it now.
    func push() async -> Bool {
        guard isGiven else { return false }
        guard let backend else { return true }   // mock world: nothing to send
        return (try? await backend.setConsent(version: Self.currentVersion)) != nil
    }

    /// After `/v1/me`: the server should have what this phone agreed to (a new guest after sign-out, a merged
    /// account, a failed send). Returns true when it sent it.
    @discardableResult
    func sync(with me: MeResponse) async -> Bool {
        guard isGiven, me.aiConsentVersion != Self.currentVersion else { return false }
        return await push()
    }
}
