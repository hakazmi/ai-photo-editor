import XCTest
@testable import Lumo

/// `-failNextJob`, idempotency keys and resuming after a relaunch (the mock keeps the original start time).
final class MockGenerationServiceTests: XCTestCase {
    private func job(_ key: String = UUID().uuidString) -> JobSubmission {
        JobSubmission(lookId: "night-flash", gender: .women, image: Data(), idempotencyKey: key)
    }

    func testFailNextJobFailsOnlyTheFirst() async throws {
        let service = MockGenerationService(queuedDuration: 0, runningDuration: 0, failNextJob: true)
        let first = try await service.submit(job()), second = try await service.submit(job())
        let a = try await service.status(jobId: first), b = try await service.status(jobId: second)
        XCTAssertEqual(a, .failed(reason: .system))
        guard case .done = b else { return XCTFail("second job should finish, got \(b)") }
    }

    func testSameIdempotencyKeyReturnsTheSameJob() async throws {
        let service = MockGenerationService()
        let a = try await service.submit(job("key-1")), b = try await service.submit(job("key-1"))
        let c = try await service.submit(job("key-2"))
        XCTAssertEqual(a, b)
        XCTAssertNotEqual(a, c)
    }

    func testResumeKeepsTheOriginalStartTime() async throws {
        let service = MockGenerationService(queuedDuration: 1, runningDuration: 6)
        let job = UUID().uuidString
        await service.resume(jobId: job, lookId: "night-flash", gender: .women, startedAt: Date().addingTimeInterval(-60))
        guard case .done = try await service.status(jobId: job) else { return XCTFail("a job started a minute ago is done") }
        let fresh = UUID().uuidString
        await service.resume(jobId: fresh, lookId: "night-flash", gender: .women, startedAt: Date())
        let status = try await service.status(jobId: fresh)
        XCTAssertTrue(status.isActive)
    }
}
