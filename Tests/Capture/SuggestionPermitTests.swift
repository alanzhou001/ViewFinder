import XCTest
@testable import ViewFinder

final class SuggestionPermitTests: XCTestCase {
    func testRejectsFutureNonfiniteAndExpiredSamples() {
        for time in [Double.nan, .infinity, -.infinity, -1, 0.79, 1.01] {
            let permit = SuggestionPermit(sampledAt: time)
            XCTAssertFalse(permit.claim(at: 1))
            XCTAssertFalse(permit.commit(now: { 1 }) { XCTFail("Unexpected write") })
        }
        let exact = SuggestionPermit(sampledAt: 0)
        XCTAssertTrue(exact.claim(at: 0.2))
        XCTAssertTrue(exact.commit(now: { 0.2 }) {})
    }

    func testExpiresAfterQueueCheckButBeforeSetter() {
        let permit = SuggestionPermit(sampledAt: 1)
        XCTAssertTrue(permit.claim(at: 1.01))
        XCTAssertTrue(permit.isCurrent(at: 1.1))
        XCTAssertFalse(permit.commit(now: { 1.201 }) { XCTFail("Stale write") })
        XCTAssertFalse(permit.claim(at: 1.01))
        XCTAssertFalse(permit.commit(now: { 1.01 }) { XCTFail("Reused permit") })
    }

    func testRevocationDuringPreparationCancelsWrite() {
        let permit = SuggestionPermit(sampledAt: 1)
        XCTAssertTrue(permit.claim(at: 1.01))
        let ready = DispatchSemaphore(value: 0)
        let proceed = DispatchSemaphore(value: 0)
        let finished = expectation(description: "Queued mutation returned")
        DispatchQueue.global().async {
            XCTAssertTrue(permit.isCurrent(at: 1.05))
            ready.signal()
            guard proceed.wait(timeout: .now() + 2) == .success else { return }
            XCTAssertFalse(permit.commit(now: { 1.15 }) { XCTFail("Revoked write") })
            finished.fulfill()
        }
        XCTAssertEqual(ready.wait(timeout: .now() + 2), .success)
        permit.revoke()
        proceed.signal()
        wait(for: [finished], timeout: 3)
        XCTAssertFalse(permit.claim(at: 1.16))
    }

    func testConcurrentCommitOnlyWritesOnce() {
        let permit = SuggestionPermit(sampledAt: 1)
        XCTAssertTrue(permit.claim(at: 1))
        XCTAssertFalse(permit.claim(at: 1))
        let written = expectation(description: "One mutation")
        written.assertForOverFulfill = true
        DispatchQueue.concurrentPerform(iterations: 32) { _ in
            _ = permit.commit(now: { 1.1 }) { written.fulfill() }
        }
        wait(for: [written], timeout: 1)
        XCTAssertFalse(permit.isCurrent(at: 1.11))
    }

    func testFailedRequestCannotReusePermit() {
        let engine = CameraEngine()
        let permit = SuggestionPermit(sampledAt: FrameSample.now)
        XCTAssertTrue(permit.claim())
        XCTAssertThrowsError(try engine.adjust(.bias(1), version: 999, permit: permit))
        XCTAssertFalse(permit.isCurrent())
        XCTAssertFalse(permit.claim())
    }
}
