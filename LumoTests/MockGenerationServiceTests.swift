import XCTest
@testable import Lumo

/// `-failNextJob` and resuming after a relaunch (the mock keeps the original start time).
final class MockGenerationServiceTests: XCTestCase {
    func testFailNextJobFailsOnlyTheFirst() async throws {
        let service = MockGenerationService(queuedDuration: 0, runningDuration: 0, failNextJob: true)
        let first = UUID(), second = UUID()
        try await service.start(jobId: first, lookId: "night-flash", gender: .women, image: Data())
        try await service.start(jobId: second, lookId: "night-flash", gender: .women, image: Data())
        let a = try await service.status(jobId: first), b = try await service.status(jobId: second)
        XCTAssertEqual(a, .failed(reason: .system))
        guard case .done = b else { return XCTFail("second job should finish, got \(b)") }
    }

    func testResumeKeepsTheOriginalStartTime() async throws {
        let service = MockGenerationService(queuedDuration: 1, runningDuration: 6)
        let job = UUID()
        await service.resume(jobId: job, lookId: "night-flash", gender: .women, startedAt: Date().addingTimeInterval(-60))
        guard case .done = try await service.status(jobId: job) else { return XCTFail("a job started a minute ago is done") }
        let fresh = UUID()
        await service.resume(jobId: fresh, lookId: "night-flash", gender: .women, startedAt: Date())
        let status = try await service.status(jobId: fresh)
        XCTAssertTrue(status.isActive)
    }
}
